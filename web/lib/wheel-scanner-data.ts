/**
 * Wheel-scanner data layer — assembles the scan universe, fans out option-chain
 * fetches (concurrency-capped, and narrowed to the scan window so the whole
 * universe fits under the provider's per-minute limit),
 * gathers next-earnings dates and IV rank, and runs the pure scanner
 * (lib/wheel-scanner.ts) over each ticker. Returns one serializable payload for
 * the /investments/options/scanner page.
 */

import { loadOptionChain, loadUnderlyingPrices, type ChainIssue } from "@/lib/option-chain";
import { marketDate } from "@/lib/quant/gamma-desk";
import { getEarningsCalendar } from "@/lib/finnhub";
import { getHoldings } from "@/lib/queries";
import { parseOccSymbol } from "@/lib/options";
import { getIvRank } from "@/lib/iv-rank";
import { captureIvSnapshots } from "@/lib/fixed-strike-vol";
import {
  scanPutsForTicker,
  DEFAULT_CRITERIA,
  type ScanCriteria,
  type PutCandidate,
} from "@/lib/wheel-scanner";

/**
 * A curated set of liquid, optionable large-caps and ETFs — names that reliably
 * have tight, deep option markets to run the wheel on. Union'd with whatever you
 * already hold so the scan always covers your book plus a broad hunting ground.
 */
export const CURATED_UNIVERSE: string[] = [
  // Index / sector ETFs
  "SPY", "QQQ", "IWM", "DIA", "XLF", "XLE", "XLK", "SMH", "GLD", "SLV", "TLT", "ARKK",
  // Mega-cap tech
  "AAPL", "MSFT", "NVDA", "AMD", "GOOGL", "AMZN", "META", "NFLX", "AVGO", "TSLA", "INTC", "MU", "CRM", "ORCL", "ADBE",
  // Financials / consumer / health
  "JPM", "BAC", "WFC", "GS", "V", "MA", "KO", "PEP", "PG", "JNJ", "UNH", "HD", "WMT", "COST", "DIS", "MCD",
  // Energy / industrials
  "XOM", "CVX", "CAT", "BA", "GE",
  // High-IV / retail favorites
  "PLTR", "SOFI", "COIN", "UBER", "ABNB", "SHOP", "F", "T",
];

export type ScanResult = {
  candidates: PutCandidate[];
  /** Tickers that returned a usable chain. */
  scanned: number;
  /** The full universe attempted. */
  universe: string[];
  criteria: ScanCriteria;
  /** Whether a Finnhub key was available for earnings flags. */
  earningsAvailable: boolean;
  asOf: string;
  /** Why chains are missing, when no ticker returned one. */
  issue: ChainIssue | null;
};

/** Held equity tickers + underlyings of held option contracts. */
function heldUnderlyings(): string[] {
  const out = new Set<string>();
  for (const h of getHoldings()) {
    const t = h.ticker?.trim().toUpperCase();
    if (!t) continue;
    const parsed = parseOccSymbol(t);
    if (parsed) out.add(parsed.underlying);
    else if (/^[A-Z.]{1,6}$/.test(t)) out.add(t); // plausible equity ticker
  }
  return [...out];
}

/** Curated names ∪ your holdings, de-duped and upper-cased. */
export function buildUniverse(extra: string[] = []): string[] {
  return [
    ...new Set(
      [...CURATED_UNIVERSE, ...heldUnderlyings(), ...extra].map((s) => s.trim().toUpperCase()).filter(Boolean),
    ),
  ].sort();
}

/** Run async `fn` over `items` with at most `limit` in flight at once. */
async function mapLimit<T, R>(items: T[], limit: number, fn: (item: T) => Promise<R>): Promise<R[]> {
  const out: R[] = new Array(items.length);
  let next = 0;
  const workers = Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (true) {
      const i = next++;
      if (i >= items.length) return;
      out[i] = await fn(items[i]);
    }
  });
  await Promise.all(workers);
  return out;
}

export type ScanOptions = {
  criteria?: ScanCriteria;
  universe?: string[];
  /** Max candidates returned (after ranking). */
  limit?: number;
  /**
   * Persist a near-ATM slice of today's IV for each scanned ticker so IV rank
   * accrues from scans (not only option-page visits). Idempotent per day and
   * strike-banded to stay cheap. Defaults on.
   */
  capture?: boolean;
};

/**
 * Scan the universe for cash-secured-put candidates. Chains are fetched
 * concurrently (capped) and cached 30m, so repeat scans within the window are
 * cheap. IV rank is read from the snapshot tape where history exists.
 */
export async function scanWheelPuts(opts: ScanOptions = {}): Promise<ScanResult> {
  const criteria = opts.criteria ?? DEFAULT_CRITERIA;
  const universe = opts.universe ?? buildUniverse();
  const limit = opts.limit ?? 60;

  // One earnings call for the whole window covers every ticker.
  const earnings = await getEarningsCalendar();
  const earningsAvailable = Object.keys(earnings).length > 0;

  const now = new Date();
  const day = (offset: number) => marketDate(new Date(now.getTime() + offset * 86_400_000));
  const spots = await loadUnderlyingPrices(universe);
  const chains = await mapLimit(universe, 8, async (ticker) => {
    const spot = spots[ticker];
    const { chain, issue } = await loadOptionChain(ticker, {
      spot,
      // A day's slack each side; scanPutsForTicker applies the exact window.
      expiryFrom: day(criteria.dteMin - 1),
      expiryTo: day(criteria.dteMax + 1),
      // Covers every put in the delta band and the IV capture band below.
      // Whole numbers keep the cache key steady while the price moves.
      ...(spot != null ? { strikeFrom: Math.floor(spot * 0.6), strikeTo: Math.ceil(spot * 1.15) } : {}),
    });
    return { ticker, chain, issue };
  });

  const capture = opts.capture ?? true;
  const all: PutCandidate[] = [];
  let scanned = 0;

  for (const { ticker, chain } of chains) {
    if (!chain) continue;
    scanned += 1;
    const spot = chain.underlyingPrice;
    if (capture && spot != null) {
      try {
        // Near-ATM band keeps the write small while covering the strikes IV rank reads.
        captureIvSnapshots(ticker, chain, spot, { lo: 0.85, hi: 1.15 });
      } catch {
        /* capture is best-effort */
      }
    }
    const ivRank = getIvRank(ticker);
    const candidates = scanPutsForTicker(
      { ticker, chain, spot, ivRank, earningsDate: earnings[ticker] ?? null },
      criteria,
      now,
    );
    all.push(...candidates);
  }

  all.sort((a, b) => b.score - a.score);

  return {
    candidates: all.slice(0, limit),
    scanned,
    universe,
    criteria,
    earningsAvailable,
    asOf: now.toISOString(),
    issue: scanned === 0 ? (chains[0]?.issue ?? null) : null,
  };
}
