import { describe, expect, it } from "vitest";
import {
  changeBetween,
  clampWindow,
  crossedMilestone,
  listRecapPeriods,
  mergeVendors,
  monthExtremes,
  monthsBetween,
  movers,
  parseRecapKey,
  pickPersona,
  shareRows,
  thin,
} from "./recap-math";

describe("parseRecapKey", () => {
  it("resolves a year and its prior year", () => {
    expect(parseRecapKey("2026")).toMatchObject({
      key: "2026",
      kind: "year",
      start: "2026-01-01",
      end: "2026-12-31",
      prevStart: "2025-01-01",
      prevEnd: "2025-12-31",
    });
  });

  it("resolves a quarter, and Q1 compares against the previous year's Q4", () => {
    expect(parseRecapKey("2026-q4")).toMatchObject({
      key: "2026-Q4",
      label: "Q4 2026",
      start: "2026-10-01",
      end: "2026-12-31",
      prevKey: "2026-Q3",
      prevLabel: "Q3",
      prevStart: "2026-07-01",
      prevEnd: "2026-09-30",
    });
    expect(parseRecapKey("2026-Q1")).toMatchObject({
      end: "2026-03-31",
      prevKey: "2025-Q4",
      prevLabel: "Q4 2025",
      prevStart: "2025-10-01",
    });
  });

  it("rejects anything that isn't a year or quarter", () => {
    for (const bad of ["", "this-year", "2026-Q5", "26", "2026-13", null, undefined]) {
      expect(parseRecapKey(bad)).toBeNull();
    }
  });
});

describe("listRecapPeriods", () => {
  it("lists each year ahead of the quarters the ledger overlaps, newest first", () => {
    const keys = listRecapPeriods("2026-03-26", "2026-12-06").map((p) => p.key);
    expect(keys).toEqual(["2026", "2026-Q4", "2026-Q3", "2026-Q2", "2026-Q1"]);
  });

  it("skips quarters that end before the first transaction or start after today", () => {
    const keys = listRecapPeriods("2025-11-10", "2026-02-01").map((p) => p.key);
    expect(keys).toEqual(["2026", "2026-Q1", "2025", "2025-Q4"]);
  });

  it("is empty with no transactions", () => {
    expect(listRecapPeriods(null, "2026-12-06")).toEqual([]);
  });
});

describe("clampWindow", () => {
  const year = parseRecapKey("2026")!;

  it("clamps to the first transaction and to today", () => {
    expect(clampWindow(year, "2026-03-26", "2026-12-06")).toEqual({
      from: "2026-03-26",
      to: "2026-12-06",
      days: 256,
      startsLate: true,
      inProgress: true,
    });
  });

  it("covers the whole period when the ledger does", () => {
    expect(clampWindow(year, "2024-01-01", "2027-02-01")).toMatchObject({
      from: "2026-01-01",
      to: "2026-12-31",
      days: 365,
      startsLate: false,
      inProgress: false,
    });
  });

  it("is null when the period and the ledger don't overlap", () => {
    expect(clampWindow(parseRecapKey("2025")!, "2026-03-26", "2026-12-06")).toBeNull();
    expect(clampWindow(year, null, "2026-12-06")).toBeNull();
  });
});

describe("monthsBetween", () => {
  it("spans a year boundary", () => {
    expect(monthsBetween("2025-11-20", "2026-02-03")).toEqual(["2025-11", "2025-12", "2026-01", "2026-02"]);
  });
});

describe("changeBetween", () => {
  const series = [
    { date: "2026-01-01", value: 100 },
    { date: "2026-06-01", value: 120 },
    { date: "2026-12-01", value: 150 },
  ];

  it("measures from the last point on or before the start", () => {
    expect(changeBetween(series, "2026-03-01", "2026-12-31")).toEqual({
      from: "2026-03-01",
      to: "2026-12-01",
      start: 100,
      end: 150,
      delta: 50,
      pct: 50,
    });
  });

  it("starts at the first point inside the window when the series begins late", () => {
    const c = changeBetween(series.slice(1), "2026-01-01", "2026-12-31");
    expect(c).toMatchObject({ from: "2026-06-01", start: 120, end: 150, pct: 25 });
  });

  it("is null without two points to compare, or outside the series", () => {
    expect(changeBetween(series.slice(2), "2026-01-01", "2026-12-31")).toBeNull();
    expect(changeBetween(series, "2025-01-01", "2025-12-31")).toBeNull();
    expect(changeBetween([], "2026-01-01", "2026-12-31")).toBeNull();
  });

  it("reports no percentage off a non-positive start", () => {
    const c = changeBetween(
      [
        { date: "2026-01-01", value: -50 },
        { date: "2026-02-01", value: 25 },
      ],
      "2026-01-01",
      "2026-12-31",
    );
    expect(c).toMatchObject({ delta: 75, pct: null });
  });
});

describe("crossedMilestone", () => {
  it("finds the largest round figure crossed and when", () => {
    expect(
      crossedMilestone([
        { date: "2026-01-01", value: 268_900 },
        { date: "2026-08-14", value: 301_200 },
        { date: "2026-12-01", value: 341_200 },
      ]),
    ).toEqual({ amount: 300_000, date: "2026-08-14" });
  });

  it("is null when nothing round was crossed or the series fell", () => {
    expect(
      crossedMilestone([
        { date: "2026-01-01", value: 310_000 },
        { date: "2026-12-01", value: 341_000 },
      ]),
    ).toBeNull();
    expect(
      crossedMilestone([
        { date: "2026-01-01", value: 341_000 },
        { date: "2026-12-01", value: 290_000 },
      ]),
    ).toBeNull();
  });
});

describe("shareRows", () => {
  it("folds the tail into one line and sums to 100%", () => {
    const rows = shareRows(
      [
        { name: "Housing", total: 600 },
        { name: "Food", total: 200 },
        { name: "Travel", total: 100 },
        { name: "Misc", total: 60 },
        { name: "Fees", total: 40 },
        { name: "Refunded", total: 0 },
      ],
      3,
    );
    expect(rows.map((r) => r.name)).toEqual(["Housing", "Food", "Travel", "Everything else"]);
    expect(rows[3].total).toBe(100);
    expect(rows.reduce((s, r) => s + r.pct, 0)).toBeCloseTo(100);
  });

  it("is empty with no spend", () => {
    expect(shareRows([{ name: "Housing", total: 0 }])).toEqual([]);
  });
});

describe("monthExtremes", () => {
  it("ignores empty months and never repeats the same month twice", () => {
    expect(
      monthExtremes([
        { month: "2026-01", spent: 0 },
        { month: "2026-02", spent: 300 },
        { month: "2026-03", spent: 900 },
      ]),
    ).toEqual({ biggest: { month: "2026-03", spent: 900 }, lightest: { month: "2026-02", spent: 300 } });
    expect(monthExtremes([{ month: "2026-02", spent: 300 }]).lightest).toBeNull();
    expect(monthExtremes([])).toEqual({ biggest: null, lightest: null });
  });
});

describe("movers", () => {
  it("ranks swings in either direction, including categories that vanished", () => {
    const out = movers(
      [
        { key: "travel", name: "Travel", total: 200 },
        { key: "shop", name: "Shopping", total: 900 },
        { key: "same", name: "Rent", total: 1000 },
      ],
      [
        { key: "travel", name: "Travel", total: 2040 },
        { key: "shop", name: "Shopping", total: 280 },
        { key: "same", name: "Rent", total: 1000 },
        { key: "gone", name: "Gifts", total: 150 },
      ],
    );
    expect(out.map((m) => [m.name, m.delta])).toEqual([
      ["Travel", -1840],
      ["Shopping", 620],
      ["Gifts", -150],
    ]);
  });
});

describe("thin", () => {
  it("keeps both ends", () => {
    const out = thin(
      Array.from({ length: 100 }, (_, i) => i),
      10,
    );
    expect(out).toHaveLength(10);
    expect(out[0]).toBe(0);
    expect(out[9]).toBe(99);
  });
});

describe("pickPersona", () => {
  const base = { savingsRate: null, beatBenchmarkBy: null, optionsClosed: 0, buys: 0 };

  it("picks the most distinctive trait first", () => {
    expect(pickPersona({ ...base, optionsClosed: 38, savingsRate: 0.4, buys: 3 }).title).toBe("Desk Trader");
    expect(pickPersona({ ...base, beatBenchmarkBy: 3.3, savingsRate: 0.4, buys: 3 }).title).toBe("Index Beater");
    expect(pickPersona({ ...base, savingsRate: 0.39, buys: 12 }).title).toBe("Steady Compounder");
    expect(pickPersona({ ...base, savingsRate: 0.39 }).title).toBe("Quiet Saver");
    expect(pickPersona({ ...base, savingsRate: -0.1 }).title).toBe("Experience Collector");
    expect(pickPersona(base).title).toBe("Even Keel");
  });
});

describe("mergeVendors", () => {
  it("combines rows that clean to the same name and re-ranks by total", () => {
    expect(
      mergeVendors([
        { vendor: "Whole Foods", total: 900, count: 20 },
        { vendor: "Zelle → Landlord", total: 800, count: 1 },
        { vendor: "zelle → landlord ", total: 800, count: 1 },
        { vendor: "Shell", total: 100, count: 4 },
      ]),
    ).toEqual([
      { vendor: "Zelle → Landlord", total: 1600, count: 2 },
      { vendor: "Whole Foods", total: 900, count: 20 },
      { vendor: "Shell", total: 100, count: 4 },
    ]);
  });
});
