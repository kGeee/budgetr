// The phone's share of the Gamma desk: the nearest-expiry snapshot for the
// symbols most recently opened on the desktop, in @budgetr/core's GammaSummary.
// The phone lays these out and computes nothing. Only market-wide figures
// travel; the legs you hold are not part of it.

import { desc, eq, sql } from "drizzle-orm";
import { MAX_GAMMA, type GammaSummary } from "@budgetr/core";
import { db } from "@/db";
import { gammaSnapshots } from "@/db/schema";
import {
  bucketOf,
  captureGammaSnapshot,
  isRecordingWindow,
  latestGammaSnapshot,
  loadGammaChain,
  loadGammaSession,
  type GammaSnapshot,
} from "@/lib/gamma-desk";

const SCOPE = "0dte" as const;
const cents = (price: number): number => Math.round(price * 100);
const unix = (ms: number): number => Math.floor(ms / 1000);

/** One snapshot and its session in wire shape. */
export function toGammaSummary(latest: GammaSnapshot, session: GammaSnapshot[]): GammaSummary {
  const { callWall, putWall, flip } = latest.levels;
  return {
    ticker: latest.ticker,
    asOf: unix(latest.bucket),
    expiries: latest.expiries,
    spot: cents(latest.spot),
    call: Math.round(latest.call),
    put: Math.round(latest.put),
    net: Math.round(latest.net),
    ...(callWall != null ? { callWall: cents(callWall) } : {}),
    ...(putWall != null ? { putWall: cents(putWall) } : {}),
    ...(flip != null ? { flip: cents(flip) } : {}),
    rows: latest.rows.map((r) => ({
      strike: cents(r.strike),
      call: Math.round(r.call),
      put: Math.round(r.put),
      net: Math.round(r.net),
    })),
    session: session.map((s) => ({ t: unix(s.bucket), net: Math.round(s.net), spot: cents(s.spot) })),
  };
}

/** Symbols with a nearest-expiry snapshot, most recently recorded first. */
export function recentGammaTickers(limit: number = MAX_GAMMA): string[] {
  return db
    .select({ ticker: gammaSnapshots.ticker, last: sql<number>`max(${gammaSnapshots.bucket})` })
    .from(gammaSnapshots)
    .where(eq(gammaSnapshots.scope, SCOPE))
    .groupBy(gammaSnapshots.ticker)
    .orderBy(desc(sql`max(${gammaSnapshots.bucket})`))
    .limit(limit)
    .all()
    .map((r) => r.ticker);
}

/** The stored snapshots in wire shape; no network. */
export function storedGammaSummaries(): GammaSummary[] {
  return recentGammaTickers().flatMap((ticker) => {
    const latest = latestGammaSnapshot(ticker, SCOPE);
    return latest ? [toGammaSummary(latest, loadGammaSession(ticker, SCOPE, latest.date))] : [];
  });
}

/** The bucket each symbol was last refreshed in, so a refusing feed is asked once per bucket. */
const attempted = new Map<string, number>();

/**
 * What the phone gets. While the session is printing, a symbol whose newest
 * snapshot is from an earlier bucket is refreshed first, so the phone keeps up
 * without the desk being open on the Mac. A feed failure leaves the stored
 * snapshot in place.
 */
export async function loadGammaSummaries(now: Date = new Date()): Promise<GammaSummary[]> {
  if (isRecordingWindow(now)) {
    const bucket = bucketOf(now.getTime());
    for (const ticker of recentGammaTickers()) {
      const latest = latestGammaSnapshot(ticker, SCOPE);
      if ((latest && latest.bucket >= bucket) || attempted.get(ticker) === bucket) continue;
      attempted.set(ticker, bucket);
      const chain = await loadGammaChain(ticker).catch(() => null);
      if (chain) captureGammaSnapshot(ticker, chain, now);
    }
  }
  return storedGammaSummaries();
}
