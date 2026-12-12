import { describe, it, expect } from "vitest";
import {
  expiriesForScope,
  formatGamma,
  formatSignedGamma,
  gammaLadder,
  gammaLevels,
  gammaState,
  ladderChange,
  ladderWindow,
  marketDate,
  type GammaRow,
} from "@/lib/quant/gamma-desk";
import { buildGammaShow, heaviestStrikes, showScript } from "@/lib/gamma-show";
import type { OptionQuote } from "@/lib/yahoo";

// Noon in New York on a Thursday, so "today" is unambiguous in both zones.
const NOW = new Date("2026-01-15T17:00:00Z");
const TODAY = "2026-01-15";

function q(strike: number, right: "call" | "put", gamma: number | null, oi: number | null, expiry = TODAY): OptionQuote {
  return {
    occ: `X-${expiry}-${right}-${strike}`,
    expiry,
    strike,
    right,
    bid: null,
    ask: null,
    last: null,
    iv: null,
    openInterest: oi,
    volume: null,
    inTheMoney: null,
    greeks: gamma == null ? null : { delta: null, gamma, theta: null, vega: null, rho: null },
  };
}

const row = (strike: number, call: number, put: number): GammaRow => ({ strike, call, put, net: call - put });

describe("marketDate", () => {
  it("uses the New York calendar, not UTC", () => {
    // 02:00 UTC on the 16th is still the evening of the 15th in New York.
    expect(marketDate(new Date("2026-01-16T02:00:00Z"))).toBe("2026-01-15");
  });
});

describe("expiriesForScope", () => {
  const chain = [
    q(100, "call", 0.01, 10, "2026-01-14"),
    q(100, "call", 0.01, 10, TODAY),
    q(100, "call", 0.01, 10, "2026-01-20"),
    q(100, "call", 0.01, 10, "2026-03-20"),
  ];
  it("0dte is the nearest unexpired expiry", () => {
    expect(expiriesForScope(chain, "0dte", NOW)).toEqual([TODAY]);
  });
  it("week keeps expiries inside seven days and drops expired ones", () => {
    expect(expiriesForScope(chain, "week", NOW)).toEqual([TODAY, "2026-01-20"]);
  });
  it("all keeps every unexpired expiry", () => {
    expect(expiriesForScope(chain, "all", NOW)).toEqual([TODAY, "2026-01-20", "2026-03-20"]);
  });
  it("0dte falls forward to the next listed expiry when none is today", () => {
    expect(expiriesForScope([q(100, "call", 0.01, 10, "2026-01-20")], "0dte", NOW)).toEqual(["2026-01-20"]);
  });
});

describe("gammaLadder", () => {
  it("is spot² × 1% × 100 × gamma × OI, puts as a positive magnitude", () => {
    const rows = gammaLadder([q(100, "call", 0.02, 500), q(100, "put", 0.01, 300)], [TODAY], 100);
    // factor = 100² × 0.01 × 100 = 10,000
    expect(rows).toEqual([{ strike: 100, call: 100_000, put: 30_000, net: 70_000 }]);
  });
  it("skips contracts without gamma or open interest and other expiries", () => {
    const rows = gammaLadder(
      [q(100, "call", null, 500), q(105, "call", 0.02, 0), q(110, "call", 0.02, 10, "2026-02-20"), q(95, "put", 0.01, 10)],
      [TODAY],
      100,
    );
    expect(rows.map((r) => r.strike)).toEqual([95]);
  });
  it("sums a strike across the scope's expiries, ascending", () => {
    const rows = gammaLadder(
      [q(105, "call", 0.01, 100), q(100, "call", 0.01, 100), q(100, "call", 0.01, 100, "2026-01-20")],
      [TODAY, "2026-01-20"],
      100,
    );
    expect(rows.map((r) => [r.strike, r.call])).toEqual([[100, 20_000], [105, 10_000]]);
  });
});

describe("gammaLevels", () => {
  it("walls are the heaviest call and put strikes", () => {
    const l = gammaLevels([row(95, 1, 90), row(100, 20, 30), row(105, 80, 2)], 100);
    expect(l.callWall).toBe(105);
    expect(l.putWall).toBe(95);
  });
  it("interpolates the flip where the running net changes sign", () => {
    // running net: −60, then +60 → crosses halfway between 95 and 105.
    const l = gammaLevels([row(95, 0, 60), row(105, 120, 0)], 100);
    expect(l.flip).toBeCloseTo(100, 6);
  });
  it("takes the crossing nearest spot when there are several", () => {
    const rows = [row(90, 0, 10), row(100, 20, 0), row(110, 0, 20), row(120, 20, 0)];
    expect(gammaLevels(rows, 118).flip).toBeGreaterThan(110);
    expect(gammaLevels(rows, 92).flip).toBeLessThan(100);
  });
  it("has no flip when net gamma never changes sign", () => {
    expect(gammaLevels([row(95, 10, 0), row(105, 10, 0)], 100).flip).toBeNull();
  });
});

describe("gammaState", () => {
  it("totals every strike but bands the ladder around spot", () => {
    const s = gammaState([q(100, "call", 0.02, 500), q(100, "put", 0.01, 300), q(150, "call", 0.01, 100)], "0dte", 100, NOW)!;
    // 100,000 at the 100 strike plus 10,000 at 150, which is outside the band.
    expect(s.call).toBe(110_000);
    expect(s.put).toBe(30_000);
    expect(s.net).toBe(80_000);
    expect(s.rows.map((r) => r.strike)).toEqual([100]);
    expect(s.expiries).toEqual([TODAY]);
  });
  it("is null without a spot or without any usable contract", () => {
    expect(gammaState([q(100, "call", 0.02, 500)], "0dte", null, NOW)).toBeNull();
    expect(gammaState([q(100, "call", null, 500)], "0dte", 100, NOW)).toBeNull();
  });
});

describe("ladder helpers", () => {
  it("ladderChange is now minus then, only for strikes in both", () => {
    const c = ladderChange([row(100, 50, 10), row(105, 5, 0)], [row(100, 30, 10)]);
    expect([...c.entries()]).toEqual([[100, 20]]);
    expect(ladderChange([row(100, 1, 0)], null).size).toBe(0);
  });
  it("ladderWindow keeps `count` either side of spot, highest strike first", () => {
    const rows = [90, 95, 100, 105, 110, 115].map((k) => row(k, 1, 1));
    expect(ladderWindow(rows, 102, 2).map((r) => r.strike)).toEqual([110, 105, 100, 95]);
  });
  it("formats magnitudes with a true minus sign", () => {
    expect(formatGamma(604_000_000)).toBe("$604M");
    expect(formatGamma(1_250_000_000)).toBe("$1.3B");
    expect(formatGamma(42_300_000)).toBe("$42.3M");
    expect(formatSignedGamma(-3_040_000_000)).toBe("−$3.0B");
    expect(formatSignedGamma(0)).toBe("+$0");
  });
});

describe("buildGammaShow", () => {
  const at = gammaState(
    [q(7540, "put", 0.004, 9000), q(7550, "call", 0.003, 2000), q(7550, "put", 0.003, 1000), q(7575, "call", 0.004, 8000)],
    "0dte",
    7549.01,
    NOW,
  )!;
  const input = { ticker: "SPX", date: TODAY, timeLabel: "1:15 PM PST", at, windowMinutes: 15 };

  it("names the regime and carries the snapshot's own figures", () => {
    const show = buildGammaShow(input);
    expect(show.id).toBe("gamma-spx-2026-01-15");
    expect(show.slides[0].html).toContain(at.net < 0 ? "short gamma" : "long gamma");
    expect(show.slides[1].html).toContain(formatSignedGamma(at.net));
    expect(show.caption).toContain("call wall 7,575");
    expect(show.caption).toContain("put wall 7,540");
  });
  it("leaves the change slide out when there is nothing to compare against", () => {
    const without = buildGammaShow(input);
    const withBefore = buildGammaShow({ ...input, before: { state: { ...at, net: at.net - 5e8 }, timeLabel: "1:00 PM PST" } });
    expect(withBefore.slides.length).toBe(without.slides.length + 1);
    expect(withBefore.slides.some((s) => s.html.includes("In 15 minutes"))).toBe(true);
    expect(without.slides.some((s) => s.html.includes("In 15 minutes"))).toBe(false);
  });
  it("heaviestStrikes ranks by the larger side and reads top-down", () => {
    expect(heaviestStrikes(at.rows, 2).map((r) => r.strike)).toEqual([7575, 7540]);
  });
  it("showScript appends to window.EXTRA_SHOWS", () => {
    const js = showScript([buildGammaShow(input)]);
    expect(js).toContain("window.EXTRA_SHOWS = (window.EXTRA_SHOWS || []).concat(");
    expect(js).toContain('"id": "gamma-spx-2026-01-15"');
  });
});
