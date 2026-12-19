import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  buildAlpacaChain,
  chainQueries,
  getAlpacaOptionChain,
  getAlpacaPrices,
  type AlpacaIssue,
} from "./alpaca";

const TODAY = "2026-12-18";
const PAPER = { keyId: "PKTEST", secret: "s" };
const CALL = "SPY261218C00600000";
const PUT = "SPY261218P00600000";

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status });

/** Route fake responses by URL and record what was asked. */
function mockApi(handler: (url: URL) => Response) {
  const calls: URL[] = [];
  vi.stubGlobal("fetch", async (input: string) => {
    const url = new URL(input);
    calls.push(url);
    return handler(url);
  });
  return calls;
}

beforeEach(() => {
  (globalThis as { __alpacaRequests?: unknown }).__alpacaRequests = undefined;
});
afterEach(() => vi.unstubAllGlobals());

describe("chainQueries", () => {
  it("always sends an upper expiry, since the contracts endpoint otherwise stops at the weekend", () => {
    const qs = chainQueries({}, TODAY);
    expect(qs.map((q) => q.type)).toEqual(["call", "put"]);
    for (const q of qs) {
      expect(q.expiration_date_gte).toBe(TODAY);
      expect(q.expiration_date_lte).toBe("2036-12-31");
    }
  });
  it("asks for each distinct expiry exactly", () => {
    expect(chainQueries({ expiries: ["2027-01-15", "2027-01-15", "2028-01-21"] }, TODAY)).toEqual([
      { expiration_date: "2027-01-15" },
      { expiration_date: "2028-01-21" },
    ]);
  });
  it("uses one query for a narrow window", () => {
    expect(
      chainQueries({ expiryFrom: "2027-01-10", expiryTo: "2027-02-02", strikeFrom: 60, strikeTo: 115 }, TODAY),
    ).toHaveLength(1);
  });
});

describe("buildAlpacaChain", () => {
  it("joins quotes, Greeks and open interest by contract", () => {
    const chain = buildAlpacaChain(
      [
        [
          CALL,
          {
            impliedVolatility: 0.2,
            greeks: { delta: 0.5, gamma: 0.03, theta: -0.4, vega: 0.1, rho: 0.01 },
            latestQuote: { bp: 1.1, ap: 1.2 },
            latestTrade: { p: 1.15 },
            dailyBar: { t: "2026-12-18T05:00:00Z", v: 900 },
          },
        ],
        [PUT, { dailyBar: { t: "2026-12-01T05:00:00Z", v: 70 } }],
      ],
      [{ symbol: CALL, open_interest: "237" }, { symbol: PUT }],
      605,
    );
    const [call, put] = chain.contracts;
    expect(call).toMatchObject({
      occ: CALL, expiry: TODAY, strike: 600, right: "call",
      bid: 1.1, ask: 1.2, last: 1.15, iv: 0.2, openInterest: 237, volume: 900, inTheMoney: true,
    });
    expect(call.greeks?.gamma).toBe(0.03);
    // Missing Greeks, IV and open interest stay null; an old bar is not today's volume.
    expect(put).toMatchObject({ iv: null, greeks: null, openInterest: null, volume: 0, inTheMoney: false });
    expect(chain.ivByOcc).toEqual({ [CALL]: 0.2 });
    expect(chain.expirations).toHaveLength(1);
  });
});

describe("getAlpacaOptionChain", () => {
  const filter = { expiries: [TODAY] };

  it("follows page tokens and uses the paper host for a paper key", async () => {
    const calls = mockApi((url) => {
      if (url.pathname.includes("/options/snapshots/")) {
        return url.searchParams.get("page_token")
          ? json({ snapshots: { [PUT]: {} }, next_page_token: null })
          : json({ snapshots: { [CALL]: {} }, next_page_token: "next" });
      }
      if (url.pathname === "/v2/options/contracts") {
        return json({ option_contracts: [{ symbol: CALL, open_interest: "5" }], next_page_token: null });
      }
      return json({ SPY: { latestTrade: { p: 601 } } });
    });
    const { chain, openInterestMissing } = await getAlpacaOptionChain(PAPER, "SPY", { filter, today: TODAY });
    expect(chain.contracts.map((c) => c.occ)).toEqual([CALL, PUT]);
    expect(chain.contracts[0].openInterest).toBe(5);
    expect(chain.underlyingPrice).toBe(601);
    expect(openInterestMissing).toBe(false);
    expect(calls.find((u) => u.pathname === "/v2/options/contracts")?.host).toBe("paper-api.alpaca.markets");
  });

  it("keeps the chain when only open interest fails, and says so", async () => {
    mockApi((url) =>
      url.pathname.includes("/options/snapshots/")
        ? json({ snapshots: { [CALL]: {} }, next_page_token: null })
        : json({}, 500),
    );
    const r = await getAlpacaOptionChain(PAPER, "SPY", { filter, today: TODAY });
    expect(r.openInterestMissing).toBe(true);
    expect(r.chain.contracts[0].openInterest).toBeNull();
    expect(r.chain.underlyingPrice).toBeNull();
  });

  it.each<[number, AlpacaIssue]>([
    [401, "unauthorized"],
    [403, "unauthorized"],
    [429, "rate-limited"],
    [422, "not-listed"],
    [500, "unreachable"],
  ])("turns a %i into %s", async (status, issue) => {
    mockApi(() => json({}, status));
    await expect(getAlpacaOptionChain(PAPER, "SPY", { filter, today: TODAY })).rejects.toMatchObject({ issue });
  });

  it("reports an empty chain as not listed", async () => {
    mockApi(() => json({ snapshots: {}, option_contracts: [], next_page_token: null }));
    await expect(getAlpacaOptionChain(PAPER, "SPX", { filter, today: TODAY })).rejects.toMatchObject({
      issue: "not-listed",
    });
  });
});

describe("getAlpacaPrices", () => {
  it("falls back to one request per symbol when the batch has an unknown one", async () => {
    mockApi((url) => {
      const symbols = url.searchParams.get("symbols");
      return symbols === "SPY" ? json({ SPY: { dailyBar: { c: 600 } } }) : json({}, 400);
    });
    expect(await getAlpacaPrices(PAPER, ["SPY", "NOPE"])).toEqual({ SPY: 600 });
  });
});
