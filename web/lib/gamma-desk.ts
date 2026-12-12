/**
 * Gamma desk — the server half: fetch a chain fresh enough to be worth
 * recording, persist one snapshot per five-minute bucket, and read them back.
 *
 * The pure math lives in lib/quant/gamma-desk.ts. Nothing here assumes which
 * feed supplied the chain; a snapshot is written from any `OptionChain` whose
 * contracts carry gamma and open interest.
 */

import { db } from "@/db";
import { gammaSnapshots } from "@/db/schema";
import { and, asc, desc, eq, lt, lte, sql } from "drizzle-orm";
import { getCboeOptionChain } from "@/lib/cboe";
import type { OptionChain } from "@/lib/yahoo";
import {
  GAMMA_SCOPES,
  gammaState,
  marketDate,
  type GammaRow,
  type GammaScope,
  type GammaState,
} from "@/lib/quant/gamma-desk";

export * from "@/lib/quant/gamma-desk";

/** Snapshot cadence. Matches the 5-minute candles the desk draws. */
export const BUCKET_MS = 5 * 60_000;
/** Sessions of snapshots kept on disk. */
const RETENTION_DAYS = 10;

/**
 * Index roots are listed under a leading underscore on Cboe and a caret on
 * Yahoo. Everything else passes through.
 */
const INDEX_ROOTS = new Set(["SPX", "NDX", "RUT", "VIX", "XSP", "DJX", "OEX"]);

export function cboeSymbol(ticker: string): string {
  const t = ticker.trim().toUpperCase();
  return INDEX_ROOTS.has(t) ? `_${t}` : t;
}

export function yahooSymbol(ticker: string): string {
  const t = ticker.trim().toUpperCase();
  return INDEX_ROOTS.has(t) ? `^${t}` : t;
}

/** The whole chain, cached for one bucket rather than the usual 30 minutes. */
export function loadGammaChain(ticker: string): Promise<OptionChain | null> {
  return getCboeOptionChain(cboeSymbol(ticker), [], BUCKET_MS / 1000);
}

// ── snapshots ────────────────────────────────────────────────────────

export type GammaSnapshot = GammaState & {
  ticker: string;
  date: string;
  /** Epoch ms of the five-minute bucket. */
  bucket: number;
};

type Row = typeof gammaSnapshots.$inferSelect;

function parseJson<T>(text: string, fallback: T): T {
  try {
    return JSON.parse(text) as T;
  } catch {
    return fallback;
  }
}

function toSnapshot(r: Row): GammaSnapshot {
  return {
    ticker: r.ticker,
    scope: r.scope as GammaScope,
    date: r.date,
    bucket: r.bucket,
    spot: r.spot,
    expiries: parseJson<string[]>(r.expiries, []),
    rows: parseJson<GammaRow[]>(r.ladder, []),
    call: r.callGex,
    put: r.putGex,
    net: r.netGex,
    levels: { callWall: r.callWall, putWall: r.putWall, flip: r.flip },
  };
}

export const bucketOf = (t: number): number => Math.floor(t / BUCKET_MS) * BUCKET_MS;

let lastPruneDay: string | null = null;

/**
 * Record every scope's state for `ticker` into the current five-minute bucket.
 * Idempotent within a bucket (a repeat updates in place), so it is safe to call
 * from a page render and from the watcher at once. Returns the states written.
 */
export function captureGammaSnapshot(
  ticker: string,
  chain: OptionChain,
  now: Date = new Date(),
): GammaState[] {
  const t = ticker.trim().toUpperCase();
  const date = marketDate(now);
  const bucket = bucketOf(now.getTime());
  const states: GammaState[] = [];

  for (const scope of GAMMA_SCOPES) {
    const s = gammaState(chain.contracts, scope, chain.underlyingPrice, now);
    if (!s) continue;
    states.push(s);
    const values = {
      ticker: t,
      scope,
      date,
      bucket,
      spot: s.spot,
      callGex: s.call,
      putGex: s.put,
      netGex: s.net,
      callWall: s.levels.callWall,
      putWall: s.levels.putWall,
      flip: s.levels.flip,
      expiries: JSON.stringify(s.expiries),
      ladder: JSON.stringify(
        s.rows.map((r) => ({
          strike: r.strike,
          call: Math.round(r.call),
          put: Math.round(r.put),
          net: Math.round(r.net),
        })),
      ),
      capturedAt: now,
    };
    db.insert(gammaSnapshots)
      .values(values)
      .onConflictDoUpdate({
        target: [gammaSnapshots.ticker, gammaSnapshots.scope, gammaSnapshots.bucket],
        set: {
          spot: sql`excluded.spot`,
          callGex: sql`excluded.call_gex`,
          putGex: sql`excluded.put_gex`,
          netGex: sql`excluded.net_gex`,
          callWall: sql`excluded.call_wall`,
          putWall: sql`excluded.put_wall`,
          flip: sql`excluded.flip`,
          expiries: sql`excluded.expiries`,
          ladder: sql`excluded.ladder`,
          capturedAt: sql`excluded.captured_at`,
        },
      })
      .run();
  }

  if (lastPruneDay !== date) {
    const cutoff = marketDate(new Date(now.getTime() - RETENTION_DAYS * 86_400_000));
    db.delete(gammaSnapshots).where(lt(gammaSnapshots.date, cutoff)).run();
    lastPruneDay = date;
  }
  return states;
}

/** One session's snapshots for a ticker and scope, oldest first. */
export function loadGammaSession(ticker: string, scope: GammaScope, date: string): GammaSnapshot[] {
  return db
    .select()
    .from(gammaSnapshots)
    .where(
      and(
        eq(gammaSnapshots.ticker, ticker.trim().toUpperCase()),
        eq(gammaSnapshots.scope, scope),
        eq(gammaSnapshots.date, date),
      ),
    )
    .orderBy(asc(gammaSnapshots.bucket))
    .all()
    .map(toSnapshot);
}

/** The most recent snapshot at or before `at` (default: ever). */
export function latestGammaSnapshot(
  ticker: string,
  scope: GammaScope,
  at?: number,
): GammaSnapshot | null {
  const where = [
    eq(gammaSnapshots.ticker, ticker.trim().toUpperCase()),
    eq(gammaSnapshots.scope, scope),
  ];
  if (at != null) where.push(lte(gammaSnapshots.bucket, at));
  const row = db
    .select()
    .from(gammaSnapshots)
    .where(and(...where))
    .orderBy(desc(gammaSnapshots.bucket))
    .limit(1)
    .get();
  return row ? toSnapshot(row) : null;
}

/**
 * The snapshot nearest to `target` among `session`, no further than
 * `toleranceMs` away. Used for the "15 minutes ago" and "1 hour ago" ladders.
 */
export function snapshotNear(
  session: GammaSnapshot[],
  target: number,
  toleranceMs: number = BUCKET_MS,
): GammaSnapshot | null {
  let best: GammaSnapshot | null = null;
  for (const s of session) {
    const d = Math.abs(s.bucket - target);
    if (d <= toleranceMs && (!best || d < Math.abs(best.bucket - target))) best = s;
  }
  return best;
}

// ── watcher ──────────────────────────────────────────────────────────

/** Minutes past midnight in New York, and whether it is a weekday. */
function newYorkClock(now: Date): { minutes: number; weekday: boolean } {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: "America/New_York",
    weekday: "short",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }).formatToParts(now);
  const get = (type: string) => parts.find((p) => p.type === type)?.value ?? "";
  return {
    minutes: Number(get("hour")) * 60 + Number(get("minute")),
    weekday: !["Sat", "Sun"].includes(get("weekday")),
  };
}

const OPEN = 9 * 60 + 30;
/** The feed runs 15 minutes behind, so the close lands at 4:15 PM. */
const LAST_PRINT = 16 * 60 + 20;

/** True while a delayed feed can still be printing this session's data. */
export function isRecordingWindow(now: Date = new Date()): boolean {
  const { minutes, weekday } = newYorkClock(now);
  return weekday && minutes >= OPEN && minutes <= LAST_PRINT;
}

type Watchers = Map<string, ReturnType<typeof setInterval>>;
const globalForGamma = globalThis as unknown as { __gammaWatchers?: Watchers };

/**
 * Keep recording `ticker` every five minutes for the rest of the session, so
 * the intraday line and the change columns keep filling after the desk is
 * closed. Started by a desk visit, never at boot: a ticker nobody looked at
 * today is not polled. One timer per ticker per process; it stops itself once
 * the session's last delayed print has passed.
 */
export function watchGamma(ticker: string): void {
  const t = ticker.trim().toUpperCase();
  const watchers = (globalForGamma.__gammaWatchers ??= new Map());
  if (watchers.has(t) || !isRecordingWindow()) return;

  const timer = setInterval(async () => {
    if (!isRecordingWindow()) {
      clearInterval(timer);
      watchers.delete(t);
      return;
    }
    try {
      const chain = await loadGammaChain(t);
      if (chain) captureGammaSnapshot(t, chain);
    } catch {
      // A failed poll is a gap in the line, not a reason to stop recording.
    }
  }, BUCKET_MS);
  timer.unref?.();
  watchers.set(t, timer);
}
