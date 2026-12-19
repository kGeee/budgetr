import { describe, expect, it } from "vitest";
import {
  DAY_SECONDS,
  MAX_WINDOW_DAYS,
  MIN_FETCH_INTERVAL_SECONDS,
  OVERLAP_DAYS,
  SimplefinError,
  claimAccessUrl,
  connectionLabel,
  currencyCode,
  decodeSetupToken,
  errorMessages,
  fetchAccountSet,
  fetchDue,
  inferAccountType,
  mapTransaction,
  parseAccessUrl,
  simplefinItemId,
  storedBalance,
  syncWindow,
} from "@/lib/integrations/simplefin";

// The protocol half is pure (or takes an injected fetch), so every rule the
// SimpleFIN server imposes is pinned here without a network or a database.

const b64 = (s: string) => Buffer.from(s, "utf8").toString("base64");
const CLAIM = "https://beta-bridge.simplefin.org/simplefin/claim/ABC123";
const ACCESS = "https://user1:p%40ss@beta-bridge.simplefin.org/simplefin";
const NOW = 1_765_000_000; // 2025-12-06T05:46:40Z

describe("decodeSetupToken", () => {
  it("decodes a base64 setup token to its claim URL", () => {
    expect(decodeSetupToken(b64(CLAIM)).toString()).toBe(CLAIM);
  });

  it("tolerates whitespace, URL-safe base64 and missing padding", () => {
    const token = b64(CLAIM).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
    const spaced = `  ${token.slice(0, 10)}\n${token.slice(10)}  `;
    expect(decodeSetupToken(spaced).toString()).toBe(CLAIM);
  });

  it("accepts the claim URL itself", () => {
    expect(decodeSetupToken(CLAIM).toString()).toBe(CLAIM);
  });

  it("rejects empty, garbage, http and non-claim tokens", () => {
    expect(() => decodeSetupToken("   ")).toThrow(/Paste/);
    expect(() => decodeSetupToken("not a token!")).toThrow(/doesn't look like/);
    expect(() => decodeSetupToken(b64("http://bridge.example.com/simplefin/claim/x"))).toThrow(/non-HTTPS/);
    expect(() => decodeSetupToken(b64("https://example.com/hello"))).toThrow(/doesn't look like/);
  });

  it("refuses to point the app at the local network", () => {
    for (const host of ["localhost", "127.0.0.1", "192.168.1.5", "10.0.0.2", "172.20.1.1", "[::1]"]) {
      expect(() => decodeSetupToken(b64(`https://${host}/simplefin/claim/x`))).toThrow(/local network/);
    }
  });

  it("explains when an access URL is pasted instead of a setup token", () => {
    expect(() => decodeSetupToken(b64("https://u:p@bridge.example.com/simplefin/claim/x"))).toThrow(
      /access URL/,
    );
  });
});

describe("parseAccessUrl", () => {
  it("splits Basic credentials out of the URL (Node fetch refuses them inline)", () => {
    const { baseUrl, authorization } = parseAccessUrl(ACCESS);
    expect(baseUrl).toBe("https://beta-bridge.simplefin.org/simplefin");
    expect(authorization).toBe(`Basic ${b64("user1:p@ss")}`);
  });

  it("rejects URLs without credentials or without https", () => {
    expect(() => parseAccessUrl("https://bridge.example.com/simplefin")).toThrow(SimplefinError);
    expect(() => parseAccessUrl("http://u:p@bridge.example.com/simplefin")).toThrow(SimplefinError);
  });
});

describe("simplefinItemId", () => {
  it("is stable and never contains the credentials", () => {
    const id = simplefinItemId(ACCESS);
    expect(id).toBe(simplefinItemId(` ${ACCESS} `));
    expect(id).toMatch(/^sfin_[0-9a-f]{16}$/);
    expect(id).not.toContain("user1");
  });
});

describe("claimAccessUrl", () => {
  it("POSTs an empty body to the claim URL and returns the Access URL", async () => {
    const calls: { url: string; init?: RequestInit }[] = [];
    const url = await claimAccessUrl(b64(CLAIM), async (u, init) => {
      calls.push({ url: u, init });
      return new Response(`${ACCESS}\n`, { status: 200 });
    });
    expect(url).toBe(ACCESS);
    expect(calls).toHaveLength(1);
    expect(calls[0].url).toBe(CLAIM);
    expect(calls[0].init?.method).toBe("POST");
  });

  it("explains a 403 as an already-used token", async () => {
    await expect(
      claimAccessUrl(b64(CLAIM), async () => new Response("", { status: 403 })),
    ).rejects.toMatchObject({ code: "SIMPLEFIN_TOKEN_USED" });
  });

  it("refuses an unusable Access URL in the response", async () => {
    await expect(
      claimAccessUrl(b64(CLAIM), async () => new Response("https://no-creds.example.com/x")),
    ).rejects.toMatchObject({ code: "SIMPLEFIN_BAD_ACCESS_URL" });
  });

  it("never sends anything for a malformed token", async () => {
    let called = false;
    await expect(
      claimAccessUrl("garbage!", async () => {
        called = true;
        return new Response("");
      }),
    ).rejects.toThrow();
    expect(called).toBe(false);
  });
});

describe("fetchAccountSet", () => {
  const ok = (body: unknown) => async () => new Response(JSON.stringify(body), { status: 200 });

  it("asks for version 2, the window and pending, with Basic auth", async () => {
    let seen: { url: string; init?: RequestInit } | null = null;
    await fetchAccountSet(ACCESS, { start: 100, end: 200 }, async (url, init) => {
      seen = { url, init };
      return new Response(JSON.stringify({ accounts: [] }));
    });
    const u = new URL(seen!.url);
    expect(u.origin + u.pathname).toBe("https://beta-bridge.simplefin.org/simplefin/accounts");
    expect(u.username).toBe("");
    expect(u.searchParams.get("version")).toBe("2");
    expect(u.searchParams.get("start-date")).toBe("100");
    expect(u.searchParams.get("end-date")).toBe("200");
    expect(u.searchParams.get("pending")).toBe("1");
    expect((seen!.init?.headers as Record<string, string>).Authorization).toMatch(/^Basic /);
  });

  it("maps 403 and 402 to codes the connection health can explain", async () => {
    await expect(
      fetchAccountSet(ACCESS, { start: 0, end: 1 }, async () => new Response("", { status: 403 })),
    ).rejects.toMatchObject({ code: "SIMPLEFIN_ACCESS_REVOKED" });
    await expect(
      fetchAccountSet(ACCESS, { start: 0, end: 1 }, async () => new Response("", { status: 402 })),
    ).rejects.toMatchObject({ code: "SIMPLEFIN_PAYMENT_REQUIRED" });
  });

  it("rejects a body without an accounts array", async () => {
    await expect(fetchAccountSet(ACCESS, { start: 0, end: 1 }, ok({ nope: 1 }))).rejects.toMatchObject({
      code: "SIMPLEFIN_BAD_RESPONSE",
    });
  });
});

describe("syncWindow", () => {
  it("first sync takes the full 90 days one request allows", () => {
    const w = syncWindow(null, NOW);
    expect(w.end - w.start).toBe(MAX_WINDOW_DAYS * DAY_SECONDS);
    expect(w.end).toBeGreaterThan(NOW);
  });

  it("later syncs overlap the last fetch by 5 days", () => {
    const last = NOW - 2 * DAY_SECONDS;
    expect(syncWindow(last, NOW).start).toBe(last - OVERLAP_DAYS * DAY_SECONDS);
  });

  it("never spans more than 90 days, however long the gap", () => {
    const w = syncWindow(NOW - 400 * DAY_SECONDS, NOW);
    expect(w.end - w.start).toBe(MAX_WINDOW_DAYS * DAY_SECONDS);
  });

  it("treats a future last-fetch (clock moved back) as a first sync", () => {
    expect(syncWindow(NOW + 1000, NOW)).toEqual(syncWindow(null, NOW));
  });
});

describe("fetchDue", () => {
  it("throttles to one fetch an hour per connection", () => {
    expect(fetchDue(null, NOW)).toBe(true);
    expect(fetchDue(NOW - MIN_FETCH_INTERVAL_SECONDS + 1, NOW)).toBe(false);
    expect(fetchDue(NOW - MIN_FETCH_INTERVAL_SECONDS, NOW)).toBe(true);
    expect(fetchDue(NOW + 60, NOW)).toBe(true);
  });
});

describe("errorMessages", () => {
  it("names the bank for errlist entries tied to a connection", () => {
    expect(
      errorMessages({
        connections: [{ conn_id: "c1", name: "Chase", org_id: "o1" }],
        errlist: [
          { code: "con.auth", msg: "Please re-authenticate.", conn_id: "c1" },
          { code: "gen", msg: "Quota warning." },
          { code: "gen", msg: "Quota warning." },
        ],
      }),
    ).toEqual(["Chase: Please re-authenticate.", "Quota warning."]);
  });

  it("falls back to the deprecated v1 errors strings", () => {
    expect(errorMessages({ errors: ["Connection to Chase may need attention"] })).toEqual([
      "Connection to Chase may need attention",
    ]);
  });
});

describe("connectionLabel", () => {
  it("lists the banks briefly", () => {
    const conn = (name: string) => ({ conn_id: name, name, org_id: name });
    expect(connectionLabel({ connections: [conn("Chase")], accounts: [] })).toBe("Chase");
    expect(
      connectionLabel({ connections: ["A", "B", "C", "D", "E"].map(conn), accounts: [] }),
    ).toBe("A, B +3 more");
    expect(connectionLabel({ connections: [], accounts: [] })).toBe("SimpleFIN");
  });
});

describe("account typing and balances", () => {
  it("infers the Plaid account type from the name", () => {
    expect(inferAccountType("Total Checking", 100).type).toBe("depository");
    expect(inferAccountType("High Yield Savings", 100).subtype).toBe("savings");
    expect(inferAccountType("Sapphire Preferred Visa", -500).type).toBe("credit");
    expect(inferAccountType("Debit Card Checking", 10).type).toBe("depository");
    expect(inferAccountType("Roth IRA", 1000).type).toBe("investment");
    expect(inferAccountType("401(k)", 1000).subtype).toBe("401k");
    expect(inferAccountType("Home Mortgage", -200_000).type).toBe("loan");
    expect(inferAccountType("Account 1234", -50).type).toBe("credit");
    expect(inferAccountType("Account 1234", 50).type).toBe("depository");
    expect(inferAccountType("Account 1234", 50, true).type).toBe("investment");
  });

  it("stores owed money as a positive balance, like Plaid", () => {
    expect(storedBalance("credit", -512.3)).toBe(512.3);
    expect(storedBalance("loan", -1000)).toBe(1000);
    expect(storedBalance("depository", 250)).toBe(250);
    expect(Object.is(storedBalance("credit", 0), 0)).toBe(true);
    expect(storedBalance("credit", null)).toBeNull();
  });

  it("keeps ISO currencies and drops custom ones", () => {
    expect(currencyCode("usd")).toBe("USD");
    expect(currencyCode("https://example.com/points")).toBeNull();
  });
});

describe("mapTransaction", () => {
  const acct = { id: "ACT-1", currency: "USD" };

  it("flips the sign to budgetr's spending-is-positive convention", () => {
    const t = mapTransaction(acct, { id: "T1", posted: NOW, amount: "-12.50", description: "COFFEE" }, NOW)!;
    expect(t.amount).toBe(12.5);
    expect(t.id).toBe("sfin:ACT-1:T1");
    expect(t.accountId).toBe("sfin:ACT-1");
    expect(t.date).toBe("2025-12-06");
    expect(t.pending).toBe(false);
    const pay = mapTransaction(acct, { id: "T2", posted: NOW, amount: "2000.00", description: "PAYROLL" }, NOW)!;
    expect(pay.amount).toBe(-2000);
  });

  it("treats posted 0 as pending and dates it by transacted_at", () => {
    const t = mapTransaction(
      acct,
      { id: "P1", posted: 0, transacted_at: NOW - DAY_SECONDS, amount: "-5", description: "GAS" },
      NOW,
    )!;
    expect(t.pending).toBe(true);
    expect(t.date).toBe("2025-12-05");
  });

  it("skips transactions without a usable amount", () => {
    expect(mapTransaction(acct, { id: "X", posted: NOW, amount: "abc", description: "?" }, NOW)).toBeNull();
  });
});
