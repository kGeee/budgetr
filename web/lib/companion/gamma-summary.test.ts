import { describe, expect, it } from "vitest";
import {
  assertValidSummary,
  buildSummary,
  MAX_GAMMA_POINTS,
  MAX_GAMMA_ROWS,
  type DesktopReadModel,
} from "@budgetr/core";
import type { GammaSnapshot } from "@/lib/gamma-desk";
import { toGammaSummary } from "./gamma-summary";

const base: DesktopReadModel = {
  now: 1_796_000_000,
  appliedOpIds: [],
  netWorthCents: 0,
  netWorthSpark: [],
  accounts: [],
  budgets: [],
  transactions: [],
  positions: [],
  alerts: [],
};

const T0 = Date.UTC(2026, 11, 11, 14, 30);
const BUCKET = 5 * 60_000;

/** 86 five-point strikes around 6,850 — the size of a real SPX band. */
function snapshot(i: number): GammaSnapshot {
  const spot = 6850.37 + i * 0.5;
  const rows = Array.from({ length: 86 }, (_, k) => {
    const strike = 6640 + k * 5;
    const call = strike >= spot ? 1.25e9 - Math.abs(strike - 6900) * 1e7 + 0.4 : 2e7;
    const put = strike < spot ? -(1.1e9 - Math.abs(strike - 6800) * 1e7) - 0.4 : -2e7;
    return { strike, call, put, net: call + put };
  });
  const call = rows.reduce((s, r) => s + r.call, 0);
  const put = rows.reduce((s, r) => s + r.put, 0);
  return {
    ticker: "SPX",
    date: "2026-12-11",
    bucket: T0 + i * BUCKET,
    scope: "0dte",
    spot,
    expiries: ["2026-12-11"],
    rows,
    call,
    put,
    net: call + put,
    levels: { callWall: 6900, putWall: 6800, flip: 6842.5 },
  };
}

describe("gamma on the phone", () => {
  const session = Array.from({ length: 90 }, (_, i) => snapshot(i));
  const latest = session[session.length - 1]!;
  const wire = toGammaSummary(latest, session);

  it("carries prices as cents and gamma as whole dollars", () => {
    expect(wire.ticker).toBe("SPX");
    expect(wire.asOf).toBe(Math.floor(latest.bucket / 1000));
    expect(wire.spot).toBe(Math.round(latest.spot * 100));
    expect(wire.callWall).toBe(690_000);
    expect(wire.putWall).toBe(680_000);
    expect(wire.flip).toBe(684_250);
    expect(wire.net).toBe(Math.round(latest.net));
    expect(Number.isInteger(wire.rows[0]!.call)).toBe(true);
  });

  it("leaves a missing level out rather than sending a zero", () => {
    const flat = toGammaSummary({ ...latest, levels: { callWall: 6900, putWall: null, flip: null } }, [latest]);
    expect(flat.callWall).toBe(690_000);
    expect("putWall" in flat).toBe(false);
    expect("flip" in flat).toBe(false);
  });

  it("builds a valid summary, with the ladder centred on spot and the line thinned", () => {
    const summary = buildSummary({ ...base, gamma: [wire] });
    assertValidSummary(summary);
    const g = summary.gamma![0]!;

    expect(g.rows).toHaveLength(MAX_GAMMA_ROWS);
    const strikes = g.rows.map((r) => r.strike);
    expect(strikes).toEqual([...strikes].sort((a, b) => a - b));
    // The kept strikes straddle spot: as many below as above, give or take one.
    const below = strikes.filter((s) => s < g.spot).length;
    expect(Math.abs(below - (MAX_GAMMA_ROWS - below))).toBeLessThanOrEqual(1);

    expect(g.session).toHaveLength(MAX_GAMMA_POINTS);
    expect(g.session[0]!.t).toBe(Math.floor(T0 / 1000));
    expect(g.session[g.session.length - 1]!.t).toBe(g.asOf);
    // Totals still cover every strike, not just the ones kept on the ladder.
    expect(g.net).toBe(Math.round(latest.net));
  });

  it("is absent when the desk was never opened", () => {
    const summary = buildSummary({ ...base, gamma: [] });
    expect("gamma" in summary).toBe(false);
    assertValidSummary(summary);
  });

  it("rejects a ladder that is out of order or carries a float", () => {
    const summary = buildSummary({ ...base, gamma: [wire] });
    const g = summary.gamma![0]!;
    const swapped = { ...summary, gamma: [{ ...g, rows: [g.rows[1]!, g.rows[0]!, ...g.rows.slice(2)] }] };
    expect(() => assertValidSummary(swapped)).toThrow(/strikes must ascend/);
    const floaty = { ...summary, gamma: [{ ...g, net: g.net + 0.5 }] };
    expect(() => assertValidSummary(floaty)).toThrow(/safe integer/);
  });
});
