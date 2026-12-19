/**
 * Alpaca option chains — the options desk's data source, on the user's own free
 * API key (Settings → Connections & API keys).
 *
 * A chain is assembled from three endpoints, because no single one has it all:
 *
 *   data host     /v1beta1/options/snapshots/{underlying}  quotes, IV, Greeks, volume
 *   trading host  /v2/options/contracts                    open interest (daily)
 *   data host     /v2/stocks/snapshots                     the underlying's price
 *
 * On the free plan options come from Alpaca's "indicative" feed: trades are
 * delayed and quotes are modified, so prices are close to, not equal to, the
 * real market. Open interest is the previous session's figure, as it is
 * everywhere.
 *
 * Only GET requests are made. Nothing here can place an order.
 */

import { parseOccSymbol } from "@/lib/options";
import type { OptionChain, OptionQuote } from "./yahoo";

const DATA_HOST = "https://data.alpaca.markets";
const PAPER_HOST = "https://paper-api.alpaca.markets";
const LIVE_HOST = "https://api.alpaca.markets";

/** Snapshot page size (the API's maximum) and contracts page size. */
const SNAPSHOT_LIMIT = 1000;
const CONTRACT_LIMIT = 10_000;
/** Stops a repeating page token from looping; SPY is around a dozen pages. */
const MAX_PAGES = 60;
/** The free plan allows 200 requests a minute; stay a little under it. */
const REQUESTS_PER_MINUTE = 180;
const TIMEOUT_MS = 20_000;

export type AlpacaKeys = { keyId: string; secret: string };

/** Why a chain could not be loaded. */
export type AlpacaIssue = "unauthorized" | "rate-limited" | "not-listed" | "unreachable";

export class AlpacaError extends Error {
  constructor(
    readonly issue: AlpacaIssue,
    message: string,
  ) {
    super(message);
    this.name = "AlpacaError";
  }
}

/** Narrows a chain to the contracts a caller will read. Omitted means all. */
export type ChainFilter = {
  /** Exact expiries, YYYY-MM-DD. */
  expiries?: string[];
  expiryFrom?: string;
  expiryTo?: string;
  strikeFrom?: number;
  strikeTo?: number;
};

// ── wire shapes ──────────────────────────────────────────────────────

type Bar = { t?: string; v?: number; c?: number };

export type AlpacaOptionSnapshot = {
  greeks?: { delta?: number; gamma?: number; theta?: number; vega?: number; rho?: number };
  impliedVolatility?: number;
  latestQuote?: { bp?: number; ap?: number };
  latestTrade?: { p?: number };
  dailyBar?: Bar;
};

export type AlpacaContract = { symbol?: string; open_interest?: string | number | null };

type SnapshotPage = {
  snapshots?: Record<string, AlpacaOptionSnapshot> | null;
  next_page_token?: string | null;
};

type ContractPage = {
  option_contracts?: AlpacaContract[] | null;
  next_page_token?: string | null;
  /** The guide's example uses this name where the API schema uses the other. */
  page_token?: string | null;
};

type StockSnapshot = { latestTrade?: { p?: number }; dailyBar?: Bar; prevDailyBar?: Bar };

// ── requests ─────────────────────────────────────────────────────────

/** Recent request times per host. Global: Next bundles this module per route. */
const globalForAlpaca = globalThis as unknown as { __alpacaRequests?: Map<string, number[]> };

/** Wait until `host` has room under the per-minute limit, then claim a slot. */
async function takeSlot(host: string): Promise<void> {
  const byHost = (globalForAlpaca.__alpacaRequests ??= new Map<string, number[]>());
  for (;;) {
    const now = Date.now();
    const recent = (byHost.get(host) ?? []).filter((t) => now - t < 60_000);
    if (recent.length < REQUESTS_PER_MINUTE) {
      recent.push(now);
      byHost.set(host, recent);
      return;
    }
    byHost.set(host, recent);
    await new Promise((resolve) => setTimeout(resolve, recent[0] + 60_000 - now + 10));
  }
}

async function get<T>(
  keys: AlpacaKeys,
  host: string,
  path: string,
  params: Record<string, string>,
): Promise<T> {
  await takeSlot(host);
  let res: Response;
  try {
    res = await fetch(`${host}${path}?${new URLSearchParams(params)}`, {
      headers: { "APCA-API-KEY-ID": keys.keyId, "APCA-API-SECRET-KEY": keys.secret },
      // Chains are cached whole by lib/option-chain.ts. Caching page by page
      // would stitch together pages of different ages.
      cache: "no-store",
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
  } catch {
    throw new AlpacaError("unreachable", "Alpaca could not be reached.");
  }
  if (res.status === 401 || res.status === 403) {
    throw new AlpacaError("unauthorized", "Alpaca did not accept the API key.");
  }
  if (res.status === 429) throw new AlpacaError("rate-limited", "Alpaca's request limit was reached.");
  if (res.status === 400 || res.status === 404 || res.status === 422) {
    throw new AlpacaError("not-listed", "Alpaca does not recognise the symbol.");
  }
  if (!res.ok) throw new AlpacaError("unreachable", `Alpaca answered ${res.status}.`);
  try {
    return (await res.json()) as T;
  } catch {
    throw new AlpacaError("unreachable", "Alpaca sent an unreadable answer.");
  }
}

/**
 * GET from the trading host. Paper and live keys each work on one host only;
 * paper key IDs start with "PK", so that decides which is tried first.
 */
async function getTrading<T>(keys: AlpacaKeys, path: string, params: Record<string, string>): Promise<T> {
  const hosts = keys.keyId.startsWith("PK") ? [PAPER_HOST, LIVE_HOST] : [LIVE_HOST, PAPER_HOST];
  try {
    return await get<T>(keys, hosts[0], path, params);
  } catch (err) {
    if (err instanceof AlpacaError && err.issue === "unauthorized") {
      return get<T>(keys, hosts[1], path, params);
    }
    throw err;
  }
}

/** Query sets that together cover `filter`; each is paged on its own. */
export function chainQueries(filter: ChainFilter, today: string): Record<string, string>[] {
  const strikes: Record<string, string> = {};
  if (filter.strikeFrom != null) strikes.strike_price_gte = filter.strikeFrom.toFixed(2);
  if (filter.strikeTo != null) strikes.strike_price_lte = filter.strikeTo.toFixed(2);

  if (filter.expiries?.length) {
    return [...new Set(filter.expiries)].map((expiration_date) => ({ ...strikes, expiration_date }));
  }
  // The contracts endpoint stops at the coming weekend unless told otherwise,
  // so an upper bound is always sent.
  const range = {
    ...strikes,
    expiration_date_gte: filter.expiryFrom ?? today,
    expiration_date_lte: filter.expiryTo ?? `${Number(today.slice(0, 4)) + 10}-12-31`,
  };
  const narrow = filter.expiryTo != null && filter.strikeTo != null;
  // Pages of one query are sequential, so a whole chain goes as two queries.
  return narrow ? [range] : [{ ...range, type: "call" }, { ...range, type: "put" }];
}

async function fetchSnapshots(
  keys: AlpacaKeys,
  underlying: string,
  query: Record<string, string>,
): Promise<[string, AlpacaOptionSnapshot][]> {
  const out: [string, AlpacaOptionSnapshot][] = [];
  let token: string | null | undefined;
  for (let page = 0; page < MAX_PAGES; page++) {
    const j = await get<SnapshotPage>(
      keys,
      DATA_HOST,
      `/v1beta1/options/snapshots/${encodeURIComponent(underlying)}`,
      { ...query, limit: String(SNAPSHOT_LIMIT), ...(token ? { page_token: token } : {}) },
    );
    out.push(...Object.entries(j.snapshots ?? {}));
    token = j.next_page_token;
    if (!token) break;
  }
  return out;
}

async function fetchContracts(
  keys: AlpacaKeys,
  underlying: string,
  query: Record<string, string>,
): Promise<AlpacaContract[]> {
  const out: AlpacaContract[] = [];
  let token: string | null | undefined;
  for (let page = 0; page < MAX_PAGES; page++) {
    const j = await getTrading<ContractPage>(keys, "/v2/options/contracts", {
      ...query,
      underlying_symbols: underlying,
      limit: String(CONTRACT_LIMIT),
      ...(token ? { page_token: token } : {}),
    });
    out.push(...(j.option_contracts ?? []));
    token = j.next_page_token ?? j.page_token;
    if (!token) break;
  }
  return out;
}

const finite = (x: unknown): number | null =>
  typeof x === "number" && Number.isFinite(x) ? x : null;

function stockPrice(s: StockSnapshot | undefined): number | null {
  const p = finite(s?.latestTrade?.p) ?? finite(s?.dailyBar?.c) ?? finite(s?.prevDailyBar?.c);
  return p != null && p > 0 ? p : null;
}

/** Latest prices for stocks and ETFs. Symbols Alpaca can't price are absent. */
export async function getAlpacaPrices(
  keys: AlpacaKeys,
  symbols: string[],
): Promise<Record<string, number>> {
  const out: Record<string, number> = {};
  if (!symbols.length) return out;
  const pull = async (batch: string[]) => {
    const j = await get<Record<string, StockSnapshot>>(keys, DATA_HOST, "/v2/stocks/snapshots", {
      symbols: batch.join(","),
      feed: "iex",
    });
    for (const s of batch) {
      const p = stockPrice(j[s]);
      if (p != null) out[s] = p;
    }
  };
  try {
    await pull(symbols);
  } catch (err) {
    if (!(err instanceof AlpacaError) || err.issue !== "not-listed") throw err;
    if (symbols.length === 1) return out;
    // One unknown symbol can fail the whole batch; ask for each alone.
    await Promise.all(
      symbols.map((s) =>
        pull([s]).catch((e) => {
          if (!(e instanceof AlpacaError) || e.issue !== "not-listed") throw e;
        }),
      ),
    );
  }
  return out;
}

/** Reshape Alpaca's answers into the shared `OptionChain`. Pure. */
export function buildAlpacaChain(
  snapshots: [string, AlpacaOptionSnapshot][],
  contracts: AlpacaContract[],
  underlyingPrice: number | null,
): OptionChain {
  const oi = new Map<string, number>();
  for (const c of contracts) {
    // Open interest arrives as a string, and is absent on new listings.
    if (!c.symbol || c.open_interest == null || c.open_interest === "") continue;
    const v = Number(c.open_interest);
    if (Number.isFinite(v)) oi.set(c.symbol.toUpperCase(), v);
  }

  // `dailyBar` is the last day a contract traded, which may be weeks ago. Only
  // bars from the chain's newest session count as today's volume.
  let session = "";
  for (const [, s] of snapshots) {
    const day = s.dailyBar?.t?.slice(0, 10) ?? "";
    if (day > session) session = day;
  }

  const ivByOcc: Record<string, number> = {};
  const expirations = new Set<number>();
  const quotes: OptionQuote[] = [];
  for (const [symbol, s] of snapshots) {
    const p = parseOccSymbol(symbol);
    if (!p) continue;
    const rawIv = finite(s.impliedVolatility);
    const iv = rawIv != null && rawIv > 0 ? rawIv : null;
    if (iv != null) ivByOcc[p.occ] = iv;
    expirations.add(Date.parse(`${p.expiry}T00:00:00Z`) / 1000);
    const g = s.greeks;
    quotes.push({
      occ: p.occ,
      expiry: p.expiry,
      strike: p.strike,
      right: p.right,
      bid: finite(s.latestQuote?.bp),
      ask: finite(s.latestQuote?.ap),
      last: finite(s.latestTrade?.p),
      iv,
      openInterest: oi.get(p.occ) ?? null,
      volume: session && s.dailyBar?.t?.slice(0, 10) === session ? finite(s.dailyBar.v) : 0,
      inTheMoney:
        underlyingPrice == null
          ? null
          : p.right === "call"
            ? underlyingPrice > p.strike
            : underlyingPrice < p.strike,
      greeks: g
        ? {
            delta: finite(g.delta),
            gamma: finite(g.gamma),
            theta: finite(g.theta),
            vega: finite(g.vega),
            rho: finite(g.rho),
          }
        : null,
    });
  }
  return {
    underlyingPrice,
    expirations: [...expirations].sort((a, b) => a - b),
    ivByOcc,
    contracts: quotes,
  };
}

/**
 * Fetch a chain. Throws `AlpacaError` when there is none to show. Open interest
 * failing on its own does not: the chain still comes back, with
 * `openInterestMissing` set so the caller can avoid caching it for long.
 */
export async function getAlpacaOptionChain(
  keys: AlpacaKeys,
  underlying: string,
  opts: { filter?: ChainFilter; spot?: number | null; today: string },
): Promise<{ chain: OptionChain; openInterestMissing: boolean }> {
  const queries = chainQueries(opts.filter ?? {}, opts.today);
  const [snapshots, contracts, spot] = await Promise.all([
    Promise.all(queries.map((q) => fetchSnapshots(keys, underlying, q))),
    Promise.all(queries.map((q) => fetchContracts(keys, underlying, q))).catch(() => null),
    opts.spot != null
      ? opts.spot
      : getAlpacaPrices(keys, [underlying]).then(
          (p) => p[underlying] ?? null,
          () => null,
        ),
  ]);
  const chain = buildAlpacaChain(snapshots.flat(), contracts?.flat() ?? [], spot);
  if (!chain.contracts.length) {
    throw new AlpacaError("not-listed", `Alpaca lists no options for ${underlying}.`);
  }
  return { chain, openInterestMissing: contracts == null };
}

/** Check a key pair against both hosts the desk needs. Throws `AlpacaError`. */
export async function verifyAlpacaKeys(keys: AlpacaKeys): Promise<void> {
  await Promise.all([
    get(keys, DATA_HOST, "/v1beta1/options/snapshots/SPY", { limit: "1" }),
    getTrading(keys, "/v2/options/contracts", { underlying_symbols: "SPY", limit: "1" }),
  ]);
}
