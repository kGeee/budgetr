import { describe, expect, it } from "vitest";
import { assertValidSummary, buildSummary, type DesktopReadModel } from "@budgetr/core";
import type { RecapData } from "@/lib/recap";
import { toRecapSummary } from "./recap-summary";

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

const data = {
  period: { key: "2026-Q4", kind: "quarter", label: "Q4 2026", year: 2026, quarter: 4, prevLabel: "Q3" },
  periods: [],
  window: { from: "2026-10-01", to: "2026-12-06", days: 67, startsLate: false, inProgress: true },
  empty: false,
  totals: { income: 14_210.4, expenses: 9_842.37, net: 4_368.03, txCount: 301, perDay: 146.9, savingsRate: 0.3074 },
  accountsCount: 13,
  cashflow: [
    { month: "2026-10", spent: 4_100.1, income: 6_000 },
    { month: "2026-11", spent: 3_900.27, income: 6_000 },
    { month: "2026-12", spent: 1_842, income: 2_210.4 },
  ],
  biggestDay: { date: "2026-11-02", spent: 2_450 },
  categories: [
    { name: "Rent & Utilities", total: 5_000, pct: 50.8 },
    { name: "Food & Drink", total: 2_000.5, pct: 20.3 },
  ],
  merchants: [{ vendor: "Whole Foods", total: 912.44, count: 21 }],
  comparison: {
    prevLabel: "Q3",
    prevExpenses: 11_000,
    delta: -1_157.63,
    movers: [{ name: "Travel", current: 200, prev: 2_040, delta: -1_840 }],
  },
  portfolio: {
    pct: 5.04,
    from: "2026-10-01",
    to: "2026-12-06",
    spyPct: 12.91,
    best: { ticker: "NVDA", pct: 31.2 },
    worst: null,
    dividends: { total: 88.12, count: 4 },
    options: { closed: 38, wins: 24 },
    trades: { buys: 12, sells: 5 },
    series: Array.from({ length: 120 }, (_, i) => ({
      date: new Date(Date.UTC(2026, 8, 1 + i)).toISOString().slice(0, 10),
      you: i * 0.041,
      spy: i % 7 === 0 ? null : i * 0.1,
    })),
    holdings: [],
  },
  netWorth: {
    from: "2026-10-01",
    to: "2026-12-06",
    start: 170_000.4,
    end: 183_721.9,
    delta: 13_721.5,
    pct: 8.07,
    series: [
      { date: "2026-10-01", value: 170_000.4 },
      { date: "2026-12-06", value: 183_721.9 },
    ],
    milestone: { amount: 175_000, date: "2026-11-01" },
    high: { date: "2026-12-06", value: 183_721.9 },
    low: { date: "2026-10-01", value: 170_000.4 },
  },
  persona: { title: "Desk Trader", reason: "38 option positions opened and closed." },
} as unknown as RecapData;

describe("toRecapSummary", () => {
  it("carries a period as integer cents and basis points the contract accepts", () => {
    const recap = toRecapSummary(data)!;
    expect(recap).toMatchObject({
      key: "2026-Q4",
      spentCents: 984_237,
      earnedCents: 1_421_040,
      savingsBp: 3074,
      change: { deltaCents: -115_763, movers: [{ name: "Travel", cents: -184_000 }] },
      portfolio: { bp: 504, spyBp: 1291, best: { symbol: "NVDA", bp: 3120 }, optionsClosed: 38 },
      netWorth: { startCents: 17_000_040, milestone: { cents: 17_500_000 } },
      persona: { title: "Desk Trader" },
    });
    expect(recap.portfolio).not.toHaveProperty("worst");

    const summary = buildSummary({ ...base, recaps: [recap] });
    expect(() => assertValidSummary(summary)).not.toThrow();
    // The 120-point return series is thinned to the contract bound, ends kept.
    const series = summary.recaps![0].portfolio!.series;
    expect(series).toHaveLength(48);
    expect(series[0].bp).toBe(0);
    expect(series.at(-1)!.bp).toBe(Math.round(119 * 0.041 * 100));
  });

  it("is null for a period with nothing in it", () => {
    expect(toRecapSummary({ ...data, empty: true })).toBeNull();
    expect(toRecapSummary({ ...data, window: null })).toBeNull();
  });

  it("leaves a summary without recaps untouched", () => {
    expect(buildSummary(base)).not.toHaveProperty("recaps");
  });
});
