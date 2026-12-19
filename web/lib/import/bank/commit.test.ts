/**
 * Bank import against a real (scratch) database: what lands, what's skipped as
 * a duplicate, and that undo removes exactly what the import added.
 */
import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { eq } from "drizzle-orm";
import type { ImportDataset } from "@/lib/import/bank/types";

vi.mock("next/cache", () => ({ revalidatePath: () => {} }));

type Mod = {
  db: typeof import("@/db")["db"];
  s: typeof import("@/db/schema");
  c: typeof import("@/lib/import/bank/commit");
  cfg: typeof import("@/lib/app-config");
};
let m: Mod;

beforeAll(async () => {
  // DEMO_DB routes @/db at a throwaway temp file with the full schema.
  process.env.DEMO_DB = "1";
  m = {
    db: (await import("@/db")).db,
    s: await import("@/db/schema"),
    c: await import("@/lib/import/bank/commit"),
    cfg: await import("@/lib/app-config"),
  };
});

beforeEach(() => {
  const { db, s, cfg } = m;
  cfg.setDemoMode(false);
  db.delete(s.transactionMatches).run();
  db.delete(s.transactionSplits).run();
  db.delete(s.transactions).run();
  db.delete(s.importBatches).run();
  db.delete(s.balanceSnapshots).run();
  db.delete(s.accounts).run();
  db.delete(s.items).run();
  db.delete(s.categories).run();
  db.insert(s.categories)
    .values([
      { id: "cat_food", name: "Food & Drink", group: "spending", plaidPrimary: "FOOD_AND_DRINK", sortOrder: 1 },
      { id: "cat_income", name: "Income", group: "income", plaidPrimary: "INCOME", sortOrder: 2 },
      { id: "cat_tin", name: "Transfer in", group: "transfer", plaidPrimary: "TRANSFER_IN", sortOrder: 3 },
      { id: "cat_tout", name: "Transfer out", group: "transfer", plaidPrimary: "TRANSFER_OUT", sortOrder: 4 },
    ])
    .run();
});

function csvDataset(rows: [string, number, string, string | null][], fileHash = "file-1"): ImportDataset {
  return {
    source: "bank_csv",
    label: "Chase checking",
    fileHash,
    accounts: [
      { key: "__file__", name: "Chase checking", type: "depository", subtype: null, balance: null, closed: false, isoCurrencyCode: null, mask: null },
    ],
    transactions: rows.map(([date, amount, name, category]) => ({
      externalId: null,
      accountKey: "__file__",
      date,
      amount,
      name,
      memo: null,
      category,
      transferAccountKey: null,
      transferExternalId: null,
      pending: false,
      splits: [],
    })),
    categories: [...new Set(rows.map((r) => r[3]).filter((c): c is string => !!c))].sort(),
    warnings: [],
  };
}

const ROWS: [string, number, string, string | null][] = [
  ["2026-12-01", 6.5, "BLUE BOTTLE", "Restaurants"],
  ["2026-12-01", 6.5, "BLUE BOTTLE", "Restaurants"], // a real second coffee, same day
  ["2026-12-02", -2500, "ACME PAYROLL", null],
  ["2026-12-03", 84.12, "SAFEWAY", "Groceries"],
];

const txCount = () => m.db.select().from(m.s.transactions).all().length;

describe("commitBankImport", () => {
  it("creates the account, the transactions and a batch; same-day twins both land", () => {
    const ds = csvDataset(ROWS);
    const plan = m.c.suggestPlan(ds);
    expect(plan.accounts.__file__).toMatchObject({ action: "create", type: "depository" });
    const preview = m.c.previewBankImport(ds, plan);
    expect(preview).toMatchObject({ total: 4, newRows: 4, duplicates: 0, alreadyImported: 0 });

    const res = m.c.commitBankImport(ds, plan);
    expect(res).toMatchObject({ imported: 4, accountsCreated: 1 });
    const rows = m.db.select().from(m.s.transactions).all();
    expect(rows.every((r) => r.importBatchId === res.batchId)).toBe(true);
    const acct = m.db.select().from(m.s.accounts).get()!;
    expect(acct).toMatchObject({ itemId: "manual", source: "manual", name: "Chase checking", type: "depository" });
    expect(m.db.select().from(m.s.importBatches).get()).toMatchObject({ source: "bank_csv", rowsImported: 4, status: "committed" });
  });

  it("imports nothing the second time the same file comes in", () => {
    const ds = csvDataset(ROWS);
    m.c.commitBankImport(ds, m.c.suggestPlan(ds));
    const again = m.c.suggestPlan(ds);
    expect(again.accounts.__file__.action).toBe("existing"); // same file → same account
    expect(m.c.previewBankImport(ds, again)).toMatchObject({ newRows: 0, alreadyImported: 4 });
    expect(m.c.commitBankImport(ds, again).imported).toBe(0);
    expect(txCount()).toBe(4);
  });

  it("skips rows already in the destination account from Plaid", () => {
    const { db, s } = m;
    const now = new Date();
    db.insert(s.items).values({ id: "item1", accessToken: "x", status: "active", source: "plaid", createdAt: now, updatedAt: now }).run();
    db.insert(s.accounts).values({ id: "plaid_acc", itemId: "item1", name: "Checking", type: "depository", updatedAt: now }).run();
    db.insert(s.transactions)
      .values({ id: "plaid_tx", accountId: "plaid_acc", amount: 84.12, date: "2026-12-04", name: "SAFEWAY #1234" })
      .run();
    const ds = csvDataset(ROWS);
    const plan = { ...m.c.suggestPlan(ds), accounts: { __file__: { action: "existing" as const, accountId: "plaid_acc" } } };
    const preview = m.c.previewBankImport(ds, plan);
    expect(preview).toMatchObject({ newRows: 3, duplicates: 1 });
    expect(preview.duplicateExamples[0]).toMatchObject({ name: "SAFEWAY", matched: "SAFEWAY #1234" });
    expect(m.c.commitBankImport(ds, plan).imported).toBe(3);
    expect(txCount()).toBe(4);
  });

  it("files categories: existing ones by id (with the Plaid primary), new ones created", () => {
    const ds = csvDataset(ROWS);
    const plan = m.c.suggestPlan(ds);
    plan.categories.Restaurants = { kind: "existing", categoryId: "cat_food" };
    plan.categories.Groceries = { kind: "create", name: "Groceries", group: "spending" };
    const res = m.c.commitBankImport(ds, plan);
    expect(res.categoriesCreated).toBe(1);
    const coffee = m.db.select().from(m.s.transactions).where(eq(m.s.transactions.name, "BLUE BOTTLE")).all();
    expect(coffee.map((t) => [t.userCategoryId, t.category])).toEqual([
      ["cat_food", "FOOD_AND_DRINK"],
      ["cat_food", "FOOD_AND_DRINK"],
    ]);
    const groceries = m.db.select().from(m.s.categories).where(eq(m.s.categories.name, "Groceries")).get()!;
    expect(m.db.select().from(m.s.transactions).where(eq(m.s.transactions.name, "SAFEWAY")).get()!.userCategoryId).toBe(
      groceries.id,
    );
  });

  it("refuses a plan that points at an account that doesn't exist", () => {
    const ds = csvDataset(ROWS);
    const plan = { ...m.c.suggestPlan(ds), accounts: { __file__: { action: "existing" as const, accountId: "nope" } } };
    expect(() => m.c.commitBankImport(ds, plan)).toThrow(/no longer exists/);
    expect(txCount()).toBe(0);
  });

  it("writes splits and links both sides of a transfer", () => {
    const ds: ImportDataset = {
      source: "ynab_api",
      label: "Household",
      fileHash: null,
      accounts: [
        { key: "a1", name: "Checking", type: "depository", subtype: "checking", balance: 1000, closed: false, isoCurrencyCode: null, mask: null },
        { key: "a2", name: "Visa", type: "credit", subtype: "credit card", balance: 250, closed: false, isoCurrencyCode: null, mask: null },
      ],
      transactions: [
        {
          externalId: "t1", accountKey: "a2", date: "2026-12-02", amount: 60, name: "Costco", memo: null, category: null,
          transferAccountKey: null, transferExternalId: null, pending: false,
          splits: [
            { amount: 45, category: "Food: Groceries", memo: null },
            { amount: 15, category: "Food: Dining", memo: "lunch" },
          ],
        },
        {
          externalId: "t3", accountKey: "a1", date: "2026-12-03", amount: 100, name: "Transfer : Visa", memo: null,
          category: null, transferAccountKey: "a2", transferExternalId: "t4", pending: false, splits: [],
        },
        {
          externalId: "t4", accountKey: "a2", date: "2026-12-03", amount: -100, name: "Transfer : Checking", memo: null,
          category: null, transferAccountKey: "a1", transferExternalId: "t3", pending: false, splits: [],
        },
      ],
      categories: ["Food: Dining", "Food: Groceries"],
      warnings: [],
    };
    const plan = m.c.suggestPlan(ds);
    const res = m.c.commitBankImport(ds, plan);
    expect(res).toMatchObject({ imported: 3, accountsCreated: 2 });
    expect(m.db.select().from(m.s.transactionSplits).all().map((x) => x.amount).sort()).toEqual([15, 45]);
    const matches = m.db.select().from(m.s.transactionMatches).all();
    expect(matches).toHaveLength(1);
    expect(matches[0]).toMatchObject({ kind: "transfer", status: "confirmed" });
    const out = m.db.select().from(m.s.transactions).where(eq(m.s.transactions.name, "Transfer : Visa")).get()!;
    expect(out.userCategoryId).toBe("cat_tout");
    // Balances: the card's debt is stored negative, like Plaid credit accounts.
    const snaps = m.db.select().from(m.s.balanceSnapshots).all();
    expect(snaps.map((x) => x.balance).sort((a, b) => a - b)).toEqual([-250, 1000]);

    // Importing the same plan again maps to the same two accounts.
    const again = m.c.suggestPlan(ds);
    expect(Object.values(again.accounts).every((a) => a.action === "existing")).toBe(true);
  });

  it("clears the sample data first when the app is in demo mode", () => {
    const { db, s } = m;
    const now = new Date();
    db.insert(s.items).values({ id: "demo_item", accessToken: "x", status: "active", source: "plaid", createdAt: now, updatedAt: now }).run();
    db.insert(s.accounts).values({ id: "demo_acc", itemId: "demo_item", name: "Demo", type: "depository", updatedAt: now }).run();
    db.insert(s.transactions).values({ id: "demo_tx", accountId: "demo_acc", amount: 1, date: "2026-01-01", name: "Demo" }).run();
    m.cfg.setDemoMode(true);

    const ds = csvDataset(ROWS);
    // Even a plan aimed at a sample account becomes a new account.
    const plan = { ...m.c.suggestPlan(ds), accounts: { __file__: { action: "existing" as const, accountId: "demo_acc" } } };
    expect(m.c.previewBankImport(ds, m.c.suggestPlan(ds)).demoMode).toBe(true);
    const res = m.c.commitBankImport(ds, plan);
    expect(res.imported).toBe(4);
    expect(m.cfg.isDemoMode()).toBe(false);
    expect(db.select().from(s.transactions).where(eq(s.transactions.id, "demo_tx")).get()).toBeUndefined();
    expect(db.select().from(s.accounts).all().map((a) => a.id)).not.toContain("demo_acc");
  });
});

describe("revertBankBatch", () => {
  it("removes exactly that import's transactions and the account it created", () => {
    const { db, s } = m;
    const now = new Date();
    db.insert(s.items).values({ id: "item1", accessToken: "x", status: "active", source: "plaid", createdAt: now, updatedAt: now }).run();
    db.insert(s.accounts).values({ id: "plaid_acc", itemId: "item1", name: "Checking", type: "depository", updatedAt: now }).run();
    db.insert(s.transactions).values({ id: "keep_me", accountId: "plaid_acc", amount: 9, date: "2026-11-01", name: "Older" }).run();

    const first = csvDataset(ROWS, "file-a");
    const a = m.c.commitBankImport(first, m.c.suggestPlan(first));
    const second = csvDataset([["2026-12-10", 12, "CINEMA", null]], "file-b");
    const b = m.c.commitBankImport(second, {
      ...m.c.suggestPlan(second),
      accounts: { __file__: { action: "existing", accountId: "plaid_acc" } },
    });
    expect(txCount()).toBe(6);

    const r = m.c.revertBankBatch(a.batchId);
    expect(r).toEqual({ deleted: 4, accountsRemoved: 1 });
    expect(txCount()).toBe(2);
    expect(db.select().from(s.importBatches).where(eq(s.importBatches.id, a.batchId)).get()!.status).toBe("reverted");

    // Undoing an import into a Plaid account leaves the account and its own rows.
    expect(m.c.revertBankBatch(b.batchId)).toEqual({ deleted: 1, accountsRemoved: 0 });
    expect(db.select().from(s.transactions).all().map((t) => t.id)).toEqual(["keep_me"]);
    expect(m.c.listBankBatches().map((x) => x.status)).toEqual(["reverted", "reverted"]);
  });
});
