/**
 * The one way the app loads an option chain. Every options view goes through
 * here, so the source, the caching and the reason a chain is missing are
 * decided in one place.
 *
 * Alpaca is the source (the user's own free key). Yahoo is tried after it, but
 * usually refuses requests without a browser session, and has no Greeks.
 * Server-only: reads the stored key.
 */

import { getAlpacaKeys } from "@/lib/app-config";
import {
  AlpacaError,
  getAlpacaOptionChain,
  getAlpacaPrices,
  type AlpacaIssue,
  type ChainFilter,
} from "@/lib/integrations/alpaca";
import { getBars, getOptionChain, type OptionChain } from "@/lib/yahoo";
import { marketDate } from "@/lib/quant/gamma-desk";

export type ChainIssue = "no-key" | AlpacaIssue;

export type ChainResult =
  | { chain: OptionChain; issue: null }
  | { chain: null; issue: ChainIssue };

export type ChainOptions = ChainFilter & {
  /** How long a loaded chain is reused. */
  ttlMs?: number;
  /** The underlying's price, when the caller already has it. */
  spot?: number | null;
  /** Skip Yahoo, for callers that can't use a chain without Greeks. */
  needsGreeks?: boolean;
};

const DEFAULT_TTL_MS = 30 * 60_000;
/** A chain that came back without open interest is retried soon. */
const PARTIAL_TTL_MS = 60_000;
const MAX_CACHED = 120;

/** Indexes trade under a caret on Yahoo. Everything else passes through. */
const INDEX_ROOTS = new Set(["SPX", "NDX", "RUT", "VIX", "XSP", "DJX", "OEX"]);

export function yahooSymbol(ticker: string): string {
  const t = ticker.trim().toUpperCase();
  return INDEX_ROOTS.has(t) ? `^${t}` : t;
}

type Entry = { expires: number; result: Promise<ChainResult> };
/** Global: Next bundles this module separately for each route. */
const globalForChains = globalThis as unknown as { __optionChains?: Map<string, Entry> };

export async function loadOptionChain(ticker: string, opts: ChainOptions = {}): Promise<ChainResult> {
  const symbol = ticker.trim().toUpperCase();
  if (!symbol) return { chain: null, issue: "not-listed" };
  const keys = getAlpacaKeys();
  const { ttlMs = DEFAULT_TTL_MS, spot, needsGreeks = false, ...filter } = opts;

  const cache = (globalForChains.__optionChains ??= new Map());
  const id = JSON.stringify([
    symbol,
    keys?.keyId ?? null,
    needsGreeks,
    ttlMs,
    [...(filter.expiries ?? [])].sort(),
    filter.expiryFrom,
    filter.expiryTo,
    filter.strikeFrom,
    filter.strikeTo,
  ]);
  const now = Date.now();
  const hit = cache.get(id);
  if (hit && hit.expires > now) return hit.result;

  // Cached while in flight, so two views opening at once share one fetch.
  const entry: Entry = { expires: now + ttlMs, result: Promise.resolve({ chain: null, issue: "no-key" }) };
  entry.result = (async (): Promise<ChainResult> => {
    let issue: ChainIssue = "no-key";
    if (keys) {
      try {
        const { chain, openInterestMissing } = await getAlpacaOptionChain(keys, symbol, {
          filter,
          spot,
          today: marketDate(new Date()),
        });
        // Indexes have no stock price on Alpaca; Yahoo's chart has their level.
        if (chain.underlyingPrice == null) {
          const { bars } = await getBars(yahooSymbol(symbol), "5d", "5m");
          const level = bars[bars.length - 1]?.close ?? null;
          chain.underlyingPrice = level;
          if (level != null) {
            for (const c of chain.contracts) {
              c.inTheMoney = c.right === "call" ? level > c.strike : level < c.strike;
            }
          }
        }
        if (openInterestMissing) entry.expires = Math.min(entry.expires, Date.now() + PARTIAL_TTL_MS);
        return { chain, issue: null };
      } catch (err) {
        issue = err instanceof AlpacaError ? err.issue : "unreachable";
      }
    }
    // Failures are not reused: the next visit asks again.
    entry.expires = 0;
    if (!needsGreeks) {
      const chain = await getOptionChain(yahooSymbol(symbol), filter.expiries ?? []);
      if (chain?.contracts.length) {
        entry.expires = Date.now() + ttlMs;
        return { chain, issue: null };
      }
    }
    return { chain: null, issue };
  })();

  cache.delete(id);
  cache.set(id, entry);
  for (const [key, e] of cache) {
    if (cache.size <= MAX_CACHED && e.expires > now) continue;
    if (key !== id) cache.delete(key);
  }
  return entry.result;
}

/** Prices for many underlyings in one request; {} without a key or on failure. */
export async function loadUnderlyingPrices(tickers: string[]): Promise<Record<string, number>> {
  const keys = getAlpacaKeys();
  if (!keys) return {};
  return getAlpacaPrices(keys, tickers).catch(() => ({}));
}
