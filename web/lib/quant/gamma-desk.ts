/**
 * Gamma desk math — dealer gamma exposure aggregated the way a 0DTE desk reads
 * it: a per-strike ladder split into calls and puts, the three levels drawn on
 * the chart (call wall, put wall, gamma flip), and the change between two
 * ladders. Pure and source-agnostic: it needs per-contract gamma and open
 * interest, whoever supplied them.
 *
 * Convention matches `gammaExposureByStrike`: dollar gamma per 1% move in the
 * underlying, dealers assumed short calls and long puts, so calls add to net
 * dealer gamma and puts subtract from it. Put exposure is carried as a positive
 * magnitude here so a ladder can draw both sides as bars; `net = call − put`.
 */

import type { OptionQuote } from "@/lib/yahoo";
import { CONTRACT_MULTIPLIER } from "./option-chain-analytics";

export type GammaScope = "0dte" | "week" | "all";
export const GAMMA_SCOPES: GammaScope[] = ["0dte", "week", "all"];

export type GammaRow = { strike: number; call: number; put: number; net: number };

export type GammaLevels = {
  /** Strike carrying the most call gamma. */
  callWall: number | null;
  /** Strike carrying the most put gamma. */
  putWall: number | null;
  /** Price where cumulative net gamma changes sign, nearest to spot. */
  flip: number | null;
};

export type GammaState = {
  scope: GammaScope;
  spot: number;
  /** Expiries (YYYY-MM-DD) the scope resolved to. */
  expiries: string[];
  /** Ascending by strike, banded around spot. Totals cover every strike. */
  rows: GammaRow[];
  call: number;
  put: number;
  net: number;
  levels: GammaLevels;
};

/** Strikes kept on the ladder: within this fraction of spot either side. */
export const LADDER_BAND = 0.03;

/** YYYY-MM-DD in New York, the calendar the listed expiries are written in. */
export function marketDate(now: Date = new Date()): string {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/New_York",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(now);
}

function addDays(iso: string, days: number): string {
  const [y, m, d] = iso.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d + days)).toISOString().slice(0, 10);
}

/**
 * The expiries a scope covers. `0dte` is the nearest unexpired expiry, which is
 * today's on a symbol with dailies and the next listed one otherwise; `week` is
 * everything inside seven calendar days; `all` is the whole chain.
 */
export function expiriesForScope(
  contracts: OptionQuote[],
  scope: GammaScope,
  now: Date = new Date(),
): string[] {
  const today = marketDate(now);
  const live = [...new Set(contracts.map((c) => c.expiry))].filter((e) => e >= today).sort();
  if (live.length === 0) return [];
  if (scope === "0dte") return [live[0]];
  if (scope === "week") {
    const cutoff = addDays(today, 7);
    const week = live.filter((e) => e <= cutoff);
    return week.length ? week : [live[0]];
  }
  return live;
}

/** Every strike's call and put dollar gamma across `expiries`, ascending. */
export function gammaLadder(
  contracts: OptionQuote[],
  expiries: string[],
  spot: number,
): GammaRow[] {
  if (!(spot > 0) || expiries.length === 0) return [];
  const wanted = new Set(expiries);
  const factor = spot * spot * 0.01 * CONTRACT_MULTIPLIER;
  const byStrike = new Map<number, { call: number; put: number }>();
  for (const c of contracts) {
    if (!wanted.has(c.expiry)) continue;
    const gamma = c.greeks?.gamma;
    const oi = c.openInterest;
    if (gamma == null || !Number.isFinite(gamma) || oi == null || !(oi > 0)) continue;
    const cell = byStrike.get(c.strike) ?? { call: 0, put: 0 };
    cell[c.right] += gamma * oi * factor;
    byStrike.set(c.strike, cell);
  }
  return [...byStrike.entries()]
    .map(([strike, v]) => ({ strike, call: v.call, put: v.put, net: v.call - v.put }))
    .sort((a, b) => a.strike - b.strike);
}

/**
 * Call wall, put wall and gamma flip for a ladder.
 *
 * The flip is the strike-space approximation: walk the strikes upward summing
 * net gamma and take the price where the running total changes sign, linearly
 * interpolated between the two strikes. When it crosses more than once the
 * crossing nearest spot wins. A full flip would reprice every contract's gamma
 * across a grid of spot prices; this needs nothing but the ladder and lands
 * within a strike or two of it on an index chain.
 */
export function gammaLevels(rows: GammaRow[], spot: number): GammaLevels {
  let callWall: GammaRow | null = null;
  let putWall: GammaRow | null = null;
  for (const r of rows) {
    if (r.call > 0 && (!callWall || r.call > callWall.call)) callWall = r;
    if (r.put > 0 && (!putWall || r.put > putWall.put)) putWall = r;
  }

  let flip: number | null = null;
  let running = 0;
  for (let i = 0; i < rows.length; i++) {
    const before = running;
    running += rows[i].net;
    if (i === 0 || before === 0 || Math.sign(before) === Math.sign(running)) continue;
    const span = rows[i].strike - rows[i - 1].strike;
    const at = rows[i - 1].strike + span * (Math.abs(before) / (Math.abs(before) + Math.abs(running)));
    if (flip == null || Math.abs(at - spot) < Math.abs(flip - spot)) flip = at;
  }

  return { callWall: callWall?.strike ?? null, putWall: putWall?.strike ?? null, flip };
}

/** The whole desk state for one scope, or null when the chain can't supply it. */
export function gammaState(
  contracts: OptionQuote[],
  scope: GammaScope,
  spot: number | null,
  now: Date = new Date(),
): GammaState | null {
  if (spot == null || !(spot > 0)) return null;
  const expiries = expiriesForScope(contracts, scope, now);
  const all = gammaLadder(contracts, expiries, spot);
  if (all.length === 0) return null;
  let call = 0;
  let put = 0;
  for (const r of all) {
    call += r.call;
    put += r.put;
  }
  const lo = spot * (1 - LADDER_BAND);
  const hi = spot * (1 + LADDER_BAND);
  return {
    scope,
    spot,
    expiries,
    rows: all.filter((r) => r.strike >= lo && r.strike <= hi),
    call,
    put,
    net: call - put,
    levels: gammaLevels(all, spot),
  };
}

/** Net-gamma change per strike between two ladders (now − then). */
export function ladderChange(now: GammaRow[], then: GammaRow[] | null | undefined): Map<number, number> {
  const out = new Map<number, number>();
  if (!then) return out;
  const prev = new Map(then.map((r) => [r.strike, r.net]));
  for (const r of now) {
    const was = prev.get(r.strike);
    if (was != null) out.set(r.strike, r.net - was);
  }
  return out;
}

/**
 * The `count` rows either side of spot, descending by strike the way a ladder
 * is read (highest strike on top).
 */
export function ladderWindow(rows: GammaRow[], spot: number, count: number): GammaRow[] {
  const below = rows.filter((r) => r.strike <= spot).slice(-count);
  const above = rows.filter((r) => r.strike > spot).slice(0, count);
  return [...below, ...above].sort((a, b) => b.strike - a.strike);
}

/** "$604M", "$1.2B", "$38K" — magnitude only; the caller owns the sign. */
export function formatGamma(v: number): string {
  const a = Math.abs(v);
  if (a >= 1e9) return `$${(a / 1e9).toFixed(a >= 1e10 ? 0 : 1)}B`;
  if (a >= 1e6) return `$${(a / 1e6).toFixed(a >= 1e8 ? 0 : 1)}M`;
  if (a >= 1e3) return `$${(a / 1e3).toFixed(0)}K`;
  return `$${a.toFixed(0)}`;
}

/** Signed variant with a true minus sign. */
export function formatSignedGamma(v: number): string {
  return `${v < 0 ? "−" : "+"}${formatGamma(v)}`;
}
