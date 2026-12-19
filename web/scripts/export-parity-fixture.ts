/**
 * Writes the Swift SummaryBuilder parity pair:
 *
 *   apple/Tests/Fixtures/ledger.json   — every row of a small, known ledger
 *   apple/Tests/Fixtures/summary.json  — the Summary the REAL web pipeline
 *                                        (buildReadModel → @budgetr/core
 *                                        buildSummary) builds from exactly it
 *
 * The phone's on-device SummaryBuilder (apple/Budgetr/Bank) is tested against
 * this pair, so it must agree with what a Mac would publish for the same data.
 *
 * Run (from web/, with the node that better-sqlite3 was built for):
 *
 *   TZ=UTC npx tsx --tsconfig scripts/tsconfig.parity.json scripts/export-parity-fixture.ts
 *
 * Determinism: the clock is pinned to AS_OF everywhere the builder reads it —
 * JS `Date` / `Date.now()` AND SQLite's own `'now'` (date('now'),
 * strftime('%Y-%m','now'), …), which ignores the JS clock. Prices are passed as
 * `{}` so nothing touches the network. Re-running produces byte-identical files.
 *
 * Scratch DB: DEMO_DB=1 gives a throwaway temp-file SQLite with the full schema
 * (the same mechanism the vitest suites use, see lib/simplefin-sync.test.ts).
 *
 * The tsconfig override points `@budgetr/core` at this checkout's
 * packages/core/src, so the summary is built by the core that ships with this
 * commit rather than whatever an installed node_modules link resolves to.
 */

import fs from "node:fs";
import os from "node:os";
import path from "node:path";

// ── Fixed clock ──────────────────────────────────────────────────────────────
/** 2026-11-18T15:00:00Z — mid-month, so the budget month and "last month" both have data. */
export const AS_OF = 1_795_014_000;
const AS_OF_MS = AS_OF * 1000;
const AS_OF_SQL = "2026-11-18 15:00:00";

process.env.TZ = "UTC";
process.env.DEMO_DB = "1";

const RealDate = Date;
class FixedDate extends RealDate {
  constructor(...args: unknown[]) {
    if (args.length === 0) super(AS_OF_MS);
    else super(...(args as [string | number | Date]));
  }
  static now(): number {
    return AS_OF_MS;
  }
}
globalThis.Date = FixedDate as unknown as DateConstructor;

/**
 * SQLite evaluates 'now' from the OS clock. Override the built-in date
 * functions on the app's connection so any 'now' argument becomes AS_OF, and
 * delegate the actual computation to the real built-ins on a second, untouched
 * in-memory connection.
 */
function pinSqliteClock(sqlite: import("better-sqlite3").Database, Database: typeof import("better-sqlite3")) {
  const real = new Database(":memory:");
  const stmts = new Map<string, import("better-sqlite3").Statement>();
  for (const name of ["date", "time", "datetime", "julianday", "strftime", "unixepoch"]) {
    sqlite.function(name, { varargs: true, deterministic: false }, (...args: unknown[]) => {
      const fixed = args.map((a) => (typeof a === "string" && a.trim().toLowerCase() === "now" ? AS_OF_SQL : a));
      const key = `${name}/${fixed.length}`;
      let stmt = stmts.get(key);
      if (!stmt) {
        stmt = real.prepare(`SELECT ${name}(${fixed.map(() => "?").join(", ")}) AS v`);
        stmts.set(key, stmt);
      }
      return (stmt.get(...fixed) as { v: unknown }).v;
    });
  }
}

// ── The known ledger ────────────────────────────────────────────────────────

const ts = new Date(AS_OF_MS);
const SFIN_ITEM = "sfin_0123456789abcdef";
const PLAID_ITEM = "item_vanguard";

const ITEMS = [
  // SimpleFIN connection, stored the way lib/simplefin-sync.ts stores one.
  { id: SFIN_ITEM, accessToken: "enc:fixture", plaidEnv: null, institutionId: "simplefin", institutionName: "Northwind CU, Chase",
    transactionsCursor: String(AS_OF - 3600), status: "active", error: null, source: "simplefin", createdAt: ts, updatedAt: ts },
  { id: PLAID_ITEM, accessToken: "enc:fixture", plaidEnv: "production", institutionId: "ins_3", institutionName: "Vanguard",
    transactionsCursor: null, status: "active", error: null, source: "plaid", createdAt: ts, updatedAt: ts },
];

const CHK = "sfin:ACT-CHK";
const SAV = "sfin:ACT-SAV";
const CC = "sfin:ACT-CC";
const AUTO = "sfin:ACT-AUTO";
const BRK = "acc_brokerage";
const HIDDEN = "acc_hidden";

// Balances are stored the Plaid way: liabilities as the positive amount owed.
const ACCOUNTS = [
  { id: CHK, itemId: SFIN_ITEM, source: "simplefin", name: "Everyday Checking", type: "depository", subtype: "checking", currentBalance: 4210.55, availableBalance: 4110.55, isoCurrencyCode: "USD", excluded: false },
  { id: SAV, itemId: SFIN_ITEM, source: "simplefin", name: "High-Yield Savings", type: "depository", subtype: "savings", currentBalance: 15000, availableBalance: 15000, isoCurrencyCode: "USD", excluded: false },
  { id: CC, itemId: SFIN_ITEM, source: "simplefin", name: "Sapphire Visa", type: "credit", subtype: "credit card", currentBalance: 812.4, availableBalance: null, isoCurrencyCode: "USD", excluded: false },
  { id: AUTO, itemId: SFIN_ITEM, source: "simplefin", name: "Auto Loan", type: "loan", subtype: "auto", currentBalance: 9800, availableBalance: null, isoCurrencyCode: "USD", excluded: false },
  { id: BRK, itemId: PLAID_ITEM, source: "plaid", name: "Brokerage", type: "investment", subtype: "brokerage", currentBalance: 52340.1, availableBalance: null, isoCurrencyCode: "USD", excluded: false },
  { id: HIDDEN, itemId: PLAID_ITEM, source: "plaid", name: "Old Joint Account", type: "depository", subtype: "checking", currentBalance: 99999, availableBalance: null, isoCurrencyCode: "USD", excluded: true },
].map((a) => ({ officialName: null, mask: null, updatedAt: ts, ...a }));

const CATEGORIES = [
  { id: "cat_income", name: "Income", icon: "💰", group: "income", plaidPrimary: "INCOME", sortOrder: 0, archived: false },
  { id: "cat_food", name: "Food & Drink", icon: "🍔", group: "spending", plaidPrimary: "FOOD_AND_DRINK", sortOrder: 1, archived: false },
  { id: "cat_groceries", name: "Groceries", icon: "🛒", group: "spending", plaidPrimary: null, sortOrder: 2, archived: false },
  { id: "cat_rent", name: "Rent", icon: "🏠", group: "spending", plaidPrimary: "RENT_AND_UTILITIES", sortOrder: 3, archived: false },
  { id: "cat_shopping", name: "Shopping", icon: "🛍️", group: "spending", plaidPrimary: "GENERAL_MERCHANDISE", sortOrder: 4, archived: false },
  { id: "cat_transport", name: "Transportation", icon: "🚗", group: "spending", plaidPrimary: "TRANSPORTATION", sortOrder: 5, archived: false },
  { id: "cat_subs", name: "Subscriptions", icon: "📺", group: "spending", plaidPrimary: null, sortOrder: 6, archived: false },
  { id: "cat_transfer", name: "Transfers", icon: "🔁", group: "transfer", plaidPrimary: "TRANSFER_OUT", sortOrder: 7, archived: false },
  { id: "cat_old", name: "Old Category", icon: null, group: "spending", plaidPrimary: null, sortOrder: 8, archived: true },
].map((c) => ({ color: null, ...c }));

const BUDGETS = [
  { id: "bud_food", categoryId: "cat_food", amount: 400, rollover: false, fixed: false },
  { id: "bud_groceries", categoryId: "cat_groceries", amount: 600, rollover: false, fixed: false },
  { id: "bud_rent", categoryId: "cat_rent", amount: 2100, rollover: false, fixed: true },
  { id: "bud_shopping", categoryId: "cat_shopping", amount: 150, rollover: false, fixed: false },
  { id: "bud_subs", categoryId: "cat_subs", amount: 30, rollover: false, fixed: false },
  // Zero budgets are not budgets — the read model drops them.
  { id: "bud_transport", categoryId: "cat_transport", amount: 0, rollover: false, fixed: false },
];

type Txn = {
  id: string; accountId: string; amount: number; date: string; name: string;
  merchantName?: string | null; category?: string | null; pending?: boolean; userCategoryId?: string | null;
};
// Amounts in Plaid convention: positive = money OUT of the account.
// SimpleFIN rows carry no Plaid category (null) — they land in a category only
// through the user's override, exactly as on the web.
const sf = (acct: string, id: string) => `${acct}:${id}`;
const TXNS: Txn[] = [
  // September — outside the two-month `ledger` window, still in spend/net-worth history.
  { id: sf(CHK, "s01"), accountId: CHK, amount: -3200, date: "2026-09-15", name: "ACME CORP PAYROLL", userCategoryId: "cat_income" },
  { id: sf(CHK, "s02"), accountId: CHK, amount: 2100, date: "2026-09-01", name: "OAK APARTMENTS RENT", userCategoryId: "cat_rent" },
  { id: sf(CC, "s03"), accountId: CC, amount: 88.12, date: "2026-09-20", name: "WHOLE FOODS #123", userCategoryId: "cat_groceries" },
  // October
  { id: sf(CHK, "o01"), accountId: CHK, amount: 2100, date: "2026-10-01", name: "OAK APARTMENTS RENT", userCategoryId: "cat_rent" },
  { id: sf(CHK, "o02"), accountId: CHK, amount: -3200, date: "2026-10-01", name: "ACME CORP PAYROLL", userCategoryId: "cat_income" },
  { id: sf(CHK, "o03"), accountId: CHK, amount: -3200, date: "2026-10-15", name: "ACME CORP PAYROLL", userCategoryId: "cat_income" },
  { id: sf(CHK, "o04"), accountId: CHK, amount: 500, date: "2026-10-02", name: "TRANSFER TO SAVINGS", userCategoryId: "cat_transfer" },
  { id: sf(SAV, "o05"), accountId: SAV, amount: -500, date: "2026-10-02", name: "TRANSFER FROM CHECKING", userCategoryId: "cat_transfer" },
  { id: sf(CC, "o06"), accountId: CC, amount: 142.37, date: "2026-10-05", name: "WHOLE FOODS #123", merchantName: "Whole Foods", userCategoryId: "cat_groceries" },
  { id: sf(CC, "o07"), accountId: CC, amount: 64.2, date: "2026-10-09", name: "TRADER JOES #55", merchantName: "Trader Joe's", userCategoryId: "cat_groceries" },
  { id: sf(CC, "o08"), accountId: CC, amount: 15.49, date: "2026-10-12", name: "NETFLIX.COM", merchantName: "Netflix", userCategoryId: "cat_subs" },
  { id: sf(CC, "o09"), accountId: CC, amount: 48.5, date: "2026-10-18", name: "SUSHI ZEN", userCategoryId: "cat_food" },
  { id: sf(CC, "o10"), accountId: CC, amount: 230.0, date: "2026-10-22", name: "AMAZON MKTPLACE", merchantName: "Amazon", userCategoryId: "cat_shopping" },
  { id: sf(CC, "o11"), accountId: CC, amount: 37.8, date: "2026-10-27", name: "SHELL OIL 5741", userCategoryId: "cat_transport" },
  { id: sf(CHK, "o12"), accountId: CHK, amount: 650, date: "2026-10-25", name: "CHASE CARD AUTOPAY", userCategoryId: "cat_transfer" },
  { id: sf(CHK, "o13"), accountId: CHK, amount: 410, date: "2026-10-28", name: "AUTO LOAN PMT" },
  // A Plaid-categorised row on the brokerage (no override): category comes from plaid_primary.
  { id: "plaid_tx_div1", accountId: BRK, amount: -42.18, date: "2026-10-30", name: "VTI DIVIDEND", category: "INCOME" },
  // November (budget month — AS_OF is 2026-11-18)
  { id: sf(CHK, "n01"), accountId: CHK, amount: 2100, date: "2026-11-01", name: "OAK APARTMENTS RENT", userCategoryId: "cat_rent" },
  { id: sf(CHK, "n02"), accountId: CHK, amount: -3200, date: "2026-11-01", name: "ACME CORP PAYROLL", userCategoryId: "cat_income" },
  { id: sf(CHK, "n03"), accountId: CHK, amount: -3200, date: "2026-11-15", name: "ACME CORP PAYROLL", userCategoryId: "cat_income" },
  { id: sf(CC, "n04"), accountId: CC, amount: 156.03, date: "2026-11-03", name: "WHOLE FOODS #123", merchantName: "Whole Foods", userCategoryId: "cat_groceries" },
  { id: sf(CC, "n05"), accountId: CC, amount: 15.49, date: "2026-11-12", name: "NETFLIX.COM", merchantName: "Netflix", userCategoryId: "cat_subs" },
  { id: sf(CC, "n06"), accountId: CC, amount: 72.4, date: "2026-11-07", name: "BLUE BOTTLE COFFEE", userCategoryId: "cat_food" },
  { id: sf(CC, "n07"), accountId: CC, amount: 268.99, date: "2026-11-10", name: "AMAZON MKTPLACE", merchantName: "Amazon", userCategoryId: "cat_shopping" },
  { id: sf(CC, "n08"), accountId: CC, amount: -25.0, date: "2026-11-11", name: "AMAZON REFUND", merchantName: "Amazon", userCategoryId: "cat_shopping" },
  { id: sf(CC, "n09"), accountId: CC, amount: 54.1, date: "2026-11-16", name: "SUSHI ZEN", userCategoryId: "cat_food" },
  { id: sf(CC, "n10"), accountId: CC, amount: 33.0, date: "2026-11-14", name: "UBER TRIP" },
  { id: sf(CHK, "n11"), accountId: CHK, amount: 410, date: "2026-11-14", name: "AUTO LOAN PMT" },
  // Pending: counted in the tape, left out of settled-only spend.
  { id: sf(CC, "p01"), accountId: CC, amount: 19.99, date: "2026-11-17", name: "SPOTIFY", pending: true, userCategoryId: "cat_subs" },
  { id: sf(CHK, "p02"), accountId: CHK, amount: 61.75, date: "2026-11-18", name: "TRADER JOES #55", pending: true },
  // Excluded account: its transactions still appear in the tape (the web does not filter them).
  { id: "plaid_tx_hidden1", accountId: HIDDEN, amount: 12.0, date: "2026-11-02", name: "OLD BANK FEE" },
];

/** Signed balance snapshots (liabilities negative), one per account per day. */
const SNAPSHOT_DAYS = ["2026-09-30", "2026-10-15", "2026-10-31", "2026-11-10", "2026-11-18"];
const SNAPSHOT_BAL: Record<string, number[]> = {
  [CHK]: [3550.1, 4105.4, 3890.25, 4502.8, 4210.55],
  [SAV]: [14000, 14500, 14500, 15000, 15000],
  [CC]: [-512.3, -698.1, -540.86, -720.11, -812.4],
  [AUTO]: [-10620, -10620, -10210, -10210, -9800],
  [BRK]: [49010.0, 50120.5, 49870.25, 51990.0, 52340.1],
};
const TYPE_OF = Object.fromEntries(ACCOUNTS.map((a) => [a.id, a.type]));
const SNAPSHOTS = [
  ...Object.entries(SNAPSHOT_BAL).flatMap(([accountId, bals]) =>
    bals.map((balance, i) => ({ accountId, date: SNAPSHOT_DAYS[i]!, balance, type: TYPE_OF[accountId]!, isoCurrencyCode: "USD" })),
  ),
  // The excluded account has a snapshot too (net-worth series reads all snapshots).
  { accountId: HIDDEN, date: "2026-10-31", balance: 99999, type: "depository", isoCurrencyCode: "USD" },
];

const RECURRING = [
  { id: "rs_rent", accountId: CHK, direction: "outflow", description: "OAK APARTMENTS RENT", merchantName: "Oak Apartments", userLabel: null,
    category: "RENT_AND_UTILITIES", frequency: "MONTHLY", averageAmount: 2100, lastAmount: 2100, lastDate: "2026-11-01", predictedNextDate: "2026-12-01",
    isoCurrencyCode: "USD", isActive: true, status: "MATURE", updatedAt: ts },
  { id: "rs_netflix", accountId: CC, direction: "outflow", description: "NETFLIX.COM", merchantName: "Netflix", userLabel: null,
    category: "ENTERTAINMENT", frequency: "MONTHLY", averageAmount: 15.49, lastAmount: 15.49, lastDate: "2026-11-12", predictedNextDate: "2026-12-12",
    isoCurrencyCode: "USD", isActive: true, status: "MATURE", updatedAt: ts },
  { id: "rs_payroll", accountId: CHK, direction: "inflow", description: "ACME CORP PAYROLL", merchantName: null, userLabel: "Paycheck",
    category: "INCOME", frequency: "SEMI_MONTHLY", averageAmount: -3200, lastAmount: -3200, lastDate: "2026-11-15", predictedNextDate: "2026-12-01",
    isoCurrencyCode: "USD", isActive: true, status: "MATURE", updatedAt: ts },
];

const SECURITIES = [
  { id: "sec_vti", name: "Vanguard Total Stock Market ETF", tickerSymbol: "VTI", type: "etf", closePrice: 290.0, isoCurrencyCode: "USD" },
  { id: "sec_aapl", name: "Apple Inc.", tickerSymbol: "AAPL", type: "equity", closePrice: 230.0, isoCurrencyCode: "USD" },
];
const HOLDINGS = [
  // institutionPrice ≠ closePrice so the day move (dayBp) is non-zero.
  { id: `${BRK}:sec_vti`, accountId: BRK, securityId: "sec_vti", quantity: 120, costBasis: 28000, institutionPrice: 292.5, institutionValue: 35100, isoCurrencyCode: "USD", updatedAt: ts },
  { id: `${BRK}:sec_aapl`, accountId: BRK, securityId: "sec_aapl", quantity: 75, costBasis: null, institutionPrice: 229.87, institutionValue: 17240.25, isoCurrencyCode: "USD", updatedAt: ts },
];

// ── Run ───────────────────────────────────────────────────────────────────────

async function main() {
  const outDir = path.resolve(process.argv[2] ?? "../apple/Tests/Fixtures") // relative to web/;
  const Database = (await import("better-sqlite3")).default;
  const { db, sqlite } = await import("@/db");
  pinSqliteClock(sqlite, Database);
  const s = await import("@/db/schema");
  const { buildReadModel } = await import("@/lib/companion/read-model");
  const core: typeof import("@budgetr/core") = await import("@budgetr/core");

  db.insert(s.items).values(ITEMS).run();
  db.insert(s.accounts).values(ACCOUNTS).run();
  db.insert(s.categories).values(CATEGORIES).run();
  db.insert(s.budgets).values(BUDGETS).run();
  db.insert(s.transactions)
    .values(TXNS.map((t) => ({ merchantName: null, category: null, pending: false, userCategoryId: null, isoCurrencyCode: "USD", ...t })))
    .run();
  db.insert(s.balanceSnapshots).values(SNAPSHOTS).run();
  db.insert(s.recurringStreams).values(RECURRING).run();
  db.insert(s.securities).values(SECURITIES).run();
  db.insert(s.holdings).values(HOLDINGS).run();

  const summary = core.buildSummary(buildReadModel(AS_OF, {}));
  core.assertValidSummary(summary);

  // Dump what is actually in the DB (defaults filled in), in a stable order.
  const dump = <T>(rows: T[], key: (r: T) => string) => [...rows].sort((a, b) => (key(a) < key(b) ? -1 : key(a) > key(b) ? 1 : 0));
  const ledger = {
    _about:
      "Rows of the scratch SQLite ledger that web/scripts/export-parity-fixture.ts seeded; summary.json is what the web " +
      "pipeline (buildReadModel -> @budgetr/core buildSummary) built from exactly these rows at asOf. Column names are " +
      "the drizzle (camelCase) names from web/db/schema.ts. Amounts are dollars, Plaid-signed (positive = money out); " +
      "account balances store liabilities as positive amounts owed; snapshot balances are signed (liabilities negative). " +
      "Timestamps (createdAt/updatedAt) are ISO strings. Regenerate, never hand-edit.",
    generatedBy: "web/scripts/export-parity-fixture.ts",
    asOf: AS_OF,
    asOfISO: new Date(AS_OF_MS).toISOString(),
    prices: {},
    items: dump(db.select().from(s.items).all(), (r) => r.id),
    accounts: dump(db.select().from(s.accounts).all(), (r) => r.id),
    categories: dump(db.select().from(s.categories).all(), (r) => r.id),
    budgets: dump(db.select().from(s.budgets).all(), (r) => r.id),
    transactions: dump(db.select().from(s.transactions).all(), (r) => r.id),
    balanceSnapshots: dump(
      db.select().from(s.balanceSnapshots).all().map(({ id: _id, ...r }) => r),
      (r) => `${r.accountId}|${r.date}`,
    ),
    recurringStreams: dump(db.select().from(s.recurringStreams).all(), (r) => r.id),
    securities: dump(db.select().from(s.securities).all(), (r) => r.id),
    holdings: dump(db.select().from(s.holdings).all(), (r) => r.id),
  };

  fs.mkdirSync(outDir, { recursive: true });
  fs.writeFileSync(path.join(outDir, "ledger.json"), JSON.stringify(ledger, null, 2) + "\n");
  fs.writeFileSync(path.join(outDir, "summary.json"), JSON.stringify(summary, null, 2) + "\n");
  writeSimplefinExpected(outDir, await import("@/lib/integrations/simplefin"), (await import("@/lib/utils")).signedBalance);

  // The scratch DB is a temp file named for this pid (db/index.ts); drop it.
  sqlite.close();
  for (const ext of ["", "-wal", "-shm"]) fs.rmSync(path.join(os.tmpdir(), `budgetr-demo-${process.pid}.db${ext}`), { force: true });
  console.log(
    `wrote ${outDir}/ledger.json (${ledger.transactions.length} txns) and summary.json ` +
      `(${summary.accounts.length} accounts, ${summary.budgets.length} budgets, ${summary.alerts.length} alerts)`,
  );
}

/**
 * simplefin-expected.json: what the web's SimpleFIN mapping makes of the
 * hand-written simplefin-accounts.json (lifted from the vitest cases), so the
 * Swift client and ledger sync can assert the same ids, signs, dates, types and
 * messages. `now` is the clock the web tests use.
 */
function writeSimplefinExpected(
  outDir: string,
  sf: typeof import("@/lib/integrations/simplefin"),
  signedBalance: (type: string, balance: number | null) => number,
) {
  const now = 1_765_000_000;
  const set = JSON.parse(fs.readFileSync(path.join(outDir, "simplefin-accounts.json"), "utf8")) as import("@/lib/integrations/simplefin").SimplefinAccountSet;
  const accounts = set.accounts.map((a) => {
    const balance = sf.toNumber(a.balance);
    const { type, subtype } = sf.inferAccountType(a.name ?? "", balance, (a.holdings?.length ?? 0) > 0);
    const currentBalance = sf.storedBalance(type, balance);
    return {
      id: sf.accountRowId(a.id),
      name: (a.name ?? "").trim() || "Account",
      type,
      subtype,
      currentBalance,
      availableBalance: sf.storedBalance(type, sf.toNumber(a["available-balance"])),
      isoCurrencyCode: sf.currencyCode(a.currency),
      snapshot: { date: sf.epochToDate(now), balance: signedBalance(type, currentBalance) },
      transactions: (a.transactions ?? []).map((t) => sf.mapTransaction(a, t, now)).filter((t) => t !== null),
    };
  });
  const expected = {
    _about:
      "Generated by web/scripts/export-parity-fixture.ts from simplefin-accounts.json using web/lib/integrations/simplefin.ts " +
      "(inferAccountType, storedBalance, mapTransaction, errorMessages, connectionLabel) at `now`. Transaction amounts are " +
      "Plaid-signed (positive = money out); currentBalance stores liabilities as positive amounts owed; snapshot.balance is signed.",
    now,
    institution: sf.connectionLabel(set),
    warnings: sf.errorMessages(set),
    firstSyncWindow: sf.syncWindow(null, now),
    accounts,
  };
  fs.writeFileSync(path.join(outDir, "simplefin-expected.json"), JSON.stringify(expected, null, 2) + "\n");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
