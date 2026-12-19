/**
 * SimpleFIN sync against a scratch DB (DEMO_DB gives an isolated temp file with
 * the full schema) and a fake SimpleFIN server: connect, re-sync with an
 * overlapping window, pending → posted, user edits surviving, the hourly
 * throttle, errlist surfacing, and reconnecting with a fresh token.
 */
import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { eq } from "drizzle-orm";
import type { SimplefinAccountSet } from "@/lib/integrations/simplefin";

vi.mock("next/cache", () => ({ revalidatePath: () => {} }));

const b64 = (s: string) => Buffer.from(s, "utf8").toString("base64");
const NOW = 1_765_000_000; // 2025-12-06
const DAY = 86_400;

/** A fake SimpleFIN server: one claim URL → one access URL, and a mutable
 * account set served from /accounts. Records every request. */
function fakeServer(accessUrl: string) {
  const state = {
    set: { connections: [], accounts: [], errlist: [] } as SimplefinAccountSet,
    requests: [] as string[],
    claimed: false,
  };
  const fetchImpl = async (url: string, init?: RequestInit) => {
    state.requests.push(`${init?.method ?? "GET"} ${url}`);
    if (url.includes("/claim/")) {
      if (state.claimed) return new Response("", { status: 403 });
      state.claimed = true;
      return new Response(accessUrl);
    }
    return new Response(JSON.stringify(state.set));
  };
  return { state, fetchImpl };
}

const CHASE = { conn_id: "c1", name: "Chase", org_id: "chase" };

function chaseSet(over: Partial<SimplefinAccountSet> = {}): SimplefinAccountSet {
  return {
    errlist: [],
    connections: [CHASE],
    accounts: [
      {
        id: "ACT-CHK",
        name: "Total Checking",
        conn_id: "c1",
        currency: "USD",
        balance: "1500.25",
        "available-balance": "1400.00",
        "balance-date": NOW,
        transactions: [
          { id: "t1", posted: NOW - 3 * DAY, amount: "-42.10", description: "GROCERY STORE" },
          { id: "t2", posted: NOW - 2 * DAY, amount: "2500.00", description: "PAYROLL" },
          { id: "p1", posted: 0, transacted_at: NOW - DAY, amount: "-9.99", description: "STREAMING", pending: true },
        ],
      },
      {
        id: "ACT-CC",
        name: "Sapphire Visa",
        conn_id: "c1",
        currency: "USD",
        balance: "-812.40",
        "balance-date": NOW,
        transactions: [{ id: "c1t", posted: NOW - DAY, amount: "-60.00", description: "RESTAURANT" }],
      },
    ],
    ...over,
  };
}

type Mod = {
  db: typeof import("@/db")["db"];
  schema: typeof import("@/db/schema");
  sf: typeof import("@/lib/simplefin-sync");
  crypto: typeof import("@/lib/crypto");
};
let m: Mod;

beforeAll(async () => {
  process.env.DEMO_DB = "1";
  process.env.APP_ENCRYPTION_KEY = "11".repeat(32);
  m = {
    db: (await import("@/db")).db,
    schema: await import("@/db/schema"),
    sf: await import("@/lib/simplefin-sync"),
    crypto: await import("@/lib/crypto"),
  };
});

beforeEach(() => {
  const { db, schema } = m;
  db.delete(schema.transactions).run();
  db.delete(schema.balanceSnapshots).run();
  db.delete(schema.accounts).run();
  db.delete(schema.items).run();
});

const ACCESS_A = "https://userA:secretA@bridge.example.org/simplefin";
const ACCESS_B = "https://userB:secretB@bridge.example.org/simplefin";
const token = (n: string) => b64(`https://bridge.example.org/simplefin/claim/${n}`);

const tx = (id: string) =>
  m.db.select().from(m.schema.transactions).where(eq(m.schema.transactions.id, id)).get();
const acct = (id: string) => m.db.select().from(m.schema.accounts).where(eq(m.schema.accounts.id, id)).get();
const allTxIds = () =>
  m.db.select({ id: m.schema.transactions.id }).from(m.schema.transactions).all().map((r) => r.id).sort();

describe("connectSimplefin", () => {
  it("claims once, stores the Access URL encrypted, and pulls 90 days", async () => {
    const srv = fakeServer(ACCESS_A);
    srv.state.set = chaseSet();
    const r = await m.sf.connectSimplefin(token("one"), { now: NOW, fetchImpl: srv.fetchImpl });

    expect(r).toMatchObject({ institution: "Chase", accounts: 2, added: 4, warnings: [] });
    expect(srv.state.requests).toHaveLength(2); // one claim, one /accounts

    const item = m.db.select().from(m.schema.items).where(eq(m.schema.items.id, r.itemId)).get()!;
    expect(item.source).toBe("simplefin");
    expect(item.status).toBe("active");
    expect(item.accessToken).not.toContain("secretA");
    expect(m.crypto.decrypt(item.accessToken)).toBe(ACCESS_A);
    expect(item.transactionsCursor).toBe(String(NOW));

    const chk = acct("sfin:ACT-CHK")!;
    expect(chk).toMatchObject({ type: "depository", currentBalance: 1500.25, source: "simplefin" });
    const cc = acct("sfin:ACT-CC")!;
    expect(cc).toMatchObject({ type: "credit", currentBalance: 812.4 }); // owed, Plaid-style

    expect(tx("sfin:ACT-CHK:t1")!.amount).toBe(42.1); // spending positive
    expect(tx("sfin:ACT-CHK:t2")!.amount).toBe(-2500); // income negative
    expect(tx("sfin:ACT-CHK:p1")!.pending).toBe(true);
  });

  it("keeps the connection when the first fetch fails (the token is spent)", async () => {
    const srv = fakeServer(ACCESS_A);
    const failing = async (url: string, init?: RequestInit) =>
      url.includes("/claim/") ? srv.fetchImpl(url, init) : new Response("", { status: 500 });
    const r = await m.sf.connectSimplefin(token("two"), { now: NOW, fetchImpl: failing });
    expect(r.syncError).toBeTruthy();
    const item = m.db.select().from(m.schema.items).where(eq(m.schema.items.id, r.itemId)).get()!;
    expect(item.status).toBe("error");
    expect(item.error).toBe("SIMPLEFIN_HTTP_500");
  });

  it("surfaces a used token without storing anything", async () => {
    const srv = fakeServer(ACCESS_A);
    srv.state.claimed = true;
    await expect(m.sf.connectSimplefin(token("used"), { now: NOW, fetchImpl: srv.fetchImpl })).rejects.toMatchObject({
      code: "SIMPLEFIN_TOKEN_USED",
    });
    expect(m.db.select().from(m.schema.items).all()).toHaveLength(0);
  });
});

describe("syncSimplefinItem", () => {
  async function connected() {
    const srv = fakeServer(ACCESS_A);
    srv.state.set = chaseSet();
    const r = await m.sf.connectSimplefin(token("x"), { now: NOW, fetchImpl: srv.fetchImpl });
    const item = () => m.db.select().from(m.schema.items).where(eq(m.schema.items.id, r.itemId)).get()!;
    return { srv, item };
  }

  it("does nothing within an hour of the last fetch", async () => {
    const { srv, item } = await connected();
    const before = srv.state.requests.length;
    const r = await m.sf.syncSimplefinItem(item(), { now: NOW + 30 * 60, fetchImpl: srv.fetchImpl });
    expect(r.skipped).toBe(true);
    expect(srv.state.requests.length).toBe(before);
  });

  it("re-reads the overlap without duplicating, and keeps the user's edits", async () => {
    const { srv, item } = await connected();
    m.db
      .update(m.schema.transactions)
      .set({ reviewed: true, notes: "weekly shop" })
      .where(eq(m.schema.transactions.id, "sfin:ACT-CHK:t1"))
      .run();
    m.db.update(m.schema.accounts).set({ excluded: true }).where(eq(m.schema.accounts.id, "sfin:ACT-CC")).run();

    const later = NOW + DAY;
    const r = await m.sf.syncSimplefinItem(item(), { now: later, fetchImpl: srv.fetchImpl });
    expect(r).toMatchObject({ added: 0, modified: 4, removed: 0 });
    expect(allTxIds()).toHaveLength(4);
    expect(tx("sfin:ACT-CHK:t1")).toMatchObject({ reviewed: true, notes: "weekly shop" });
    expect(acct("sfin:ACT-CC")!.excluded).toBe(true);

    // The window starts 5 days before the last fetch.
    const lastReq = srv.state.requests.at(-1)!;
    const start = Number(new URL(lastReq.split(" ")[1]).searchParams.get("start-date"));
    expect(start).toBe(NOW - 5 * DAY);
  });

  it("replaces a pending charge with its posted version", async () => {
    const { srv, item } = await connected();
    const set = chaseSet();
    set.accounts[0].transactions = [
      ...set.accounts[0].transactions!.filter((t) => t.id !== "p1"),
      { id: "t3", posted: NOW, amount: "-9.99", description: "STREAMING" },
    ];
    srv.state.set = set;
    const r = await m.sf.syncSimplefinItem(item(), { now: NOW + 2 * 3600, fetchImpl: srv.fetchImpl });
    expect(r.removed).toBe(1);
    expect(tx("sfin:ACT-CHK:p1")).toBeUndefined();
    expect(tx("sfin:ACT-CHK:t3")!.pending).toBe(false);
  });

  it("keeps the data but flags the connection with SimpleFIN's errors", async () => {
    const { srv, item } = await connected();
    srv.state.set = chaseSet({ errlist: [{ code: "con.auth", msg: "Re-authenticate at your bank.", conn_id: "c1" }] });
    const r = await m.sf.syncSimplefinItem(item(), { now: NOW + 2 * 3600, fetchImpl: srv.fetchImpl });
    expect(r.warnings).toEqual(["Chase: Re-authenticate at your bank."]);
    expect(item()).toMatchObject({ status: "error", error: "simplefin:Chase: Re-authenticate at your bank." });
    expect(allTxIds()).toHaveLength(4);

    // And a clean sync clears it again.
    srv.state.set = chaseSet();
    await m.sf.syncSimplefinItem(item(), { now: NOW + 4 * 3600, fetchImpl: srv.fetchImpl });
    expect(item()).toMatchObject({ status: "active", error: null });
  });

  it("keeps an account's type once set, even if its name changes", async () => {
    const { srv, item } = await connected();
    m.db.update(m.schema.accounts).set({ type: "investment" }).where(eq(m.schema.accounts.id, "sfin:ACT-CHK")).run();
    srv.state.set = chaseSet();
    await m.sf.syncSimplefinItem(item(), { now: NOW + 2 * 3600, fetchImpl: srv.fetchImpl });
    expect(acct("sfin:ACT-CHK")!.type).toBe("investment");
  });
});

describe("reconnecting with a fresh setup token", () => {
  it("moves the accounts to the new connection and drops the dead one", async () => {
    const a = fakeServer(ACCESS_A);
    a.state.set = chaseSet();
    const first = await m.sf.connectSimplefin(token("a"), { now: NOW, fetchImpl: a.fetchImpl });

    const b = fakeServer(ACCESS_B);
    b.state.set = chaseSet();
    const second = await m.sf.connectSimplefin(token("b"), { now: NOW + DAY, fetchImpl: b.fetchImpl });

    expect(second.itemId).not.toBe(first.itemId);
    const ids = m.db.select({ id: m.schema.items.id }).from(m.schema.items).all().map((r) => r.id);
    expect(ids).toEqual([second.itemId]);
    expect(acct("sfin:ACT-CHK")!.itemId).toBe(second.itemId);
    expect(allTxIds()).toHaveLength(4); // history kept, nothing doubled
  });
});
