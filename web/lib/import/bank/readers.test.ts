/**
 * Bank / budget-app readers: every sample in ./fixtures goes from file bytes to
 * the neutral dataset, with Plaid's sign convention (+ = money out).
 */
import { describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { deflateRawSync } from "node:zlib";
import Database from "better-sqlite3";
import { parseAmount, parseDateValue, detectDateOrder, detectDecimal } from "@/lib/import/bank/values";
import { bankCsvToDataset, guessBankMapping, readBankCsv, rowAmount } from "@/lib/import/bank/bank-csv";
import { isBankOfx, parseBankOfx } from "@/lib/import/bank/bank-ofx";
import { isYnabRegister, listYnabPlans, parseYnabRegister, fetchYnabPlan, ynabApiToDataset } from "@/lib/import/bank/ynab";
import { isZip, readZip } from "@/lib/import/bank/zip";
import { parseActualExport, unpackActualExport } from "@/lib/import/bank/actual";
import { detectImport, headerFingerprint } from "@/lib/import/bank/detect";
import { suggestCategoryMap, splitLabel, type BudgetrCategory } from "@/lib/import/bank/category-map";
import { bankTxnId, findDuplicates } from "@/lib/import/bank/dedupe";

const FIX = fileURLToPath(new URL("./fixtures", import.meta.url));
const read = (name: string) => fs.readFileSync(path.join(FIX, name), "utf8");
const meta = { label: "test", fileHash: "h" };

function csv(name: string) {
  const table = readBankCsv(read(name));
  const guess = guessBankMapping(table);
  return { table, guess, data: bankCsvToDataset(table, guess.mapping, meta) };
}

/** Minimal zip writer (deflate or stored) for building test exports. */
export function makeZip(files: { name: string; data: Buffer; store?: boolean }[]): Buffer {
  const locals: Buffer[] = [];
  const centrals: Buffer[] = [];
  let offset = 0;
  for (const f of files) {
    const body = f.store ? f.data : deflateRawSync(f.data);
    const name = Buffer.from(f.name, "utf8");
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(f.store ? 0 : 8, 8);
    local.writeUInt32LE(0, 14); // crc (not checked by the reader)
    local.writeUInt32LE(body.length, 18);
    local.writeUInt32LE(f.data.length, 22);
    local.writeUInt16LE(name.length, 26);
    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(f.store ? 0 : 8, 10);
    central.writeUInt32LE(body.length, 20);
    central.writeUInt32LE(f.data.length, 24);
    central.writeUInt16LE(name.length, 28);
    central.writeUInt32LE(offset, 42);
    locals.push(local, name, body);
    centrals.push(central, name);
    offset += local.length + name.length + body.length;
  }
  const cd = Buffer.concat(centrals);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(files.length, 8);
  end.writeUInt16LE(files.length, 10);
  end.writeUInt32LE(cd.length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...locals, cd, end]);
}

describe("values", () => {
  it.each([
    ["-1,234.56", -1234.56],
    ["(12.50)", -12.5],
    ["$1,000", 1000],
    ["12.00 CR", 12],
    ["12.00 DR", -12],
    ["-€197,44", -197.44],
    ["kr 32 000,00", 32000],
    ["1.204,70", 1204.7],
    ["45-", -45],
    ["", null],
    ["n/a", null],
  ])("parseAmount(%s)", (raw, want) => {
    expect(parseAmount(raw)).toBe(want);
  });

  it("forces the decimal mark when told", () => {
    expect(parseAmount("1,234", ",")).toBe(1.234);
    expect(parseAmount("1,234", ".")).toBe(1234);
  });

  it.each([
    ["2026-12-01", "auto", "2026-12-01"],
    ["20261203120000[-8:PST]", "auto", "2026-12-03"],
    ["12/01/2026", "mdy", "2026-12-01"],
    ["12/01/2026", "dmy", "2026-01-12"],
    ["28.11.2026", "auto", "2026-11-28"],
    ["3 Dec 2026", "auto", "2026-12-03"],
    ["Dec 3, 2026", "auto", "2026-12-03"],
    ["02/30/2026", "mdy", null],
  ] as const)("parseDateValue(%s, %s)", (raw, order, want) => {
    expect(parseDateValue(raw, order)).toBe(want);
  });

  it("detects day-first columns and flags ambiguous ones", () => {
    expect(detectDateOrder(["28/11/2026", "01/12/2026"])).toEqual({ order: "dmy", ambiguous: false });
    expect(detectDateOrder(["11/28/2026"]).order).toBe("mdy");
    expect(detectDateOrder(["01/02/2026", "03/04/2026"]).ambiguous).toBe(true);
    expect(detectDecimal(["-45,30", "3.250,00"])).toBe(",");
    expect(detectDecimal(["-45.30", "3,250.00"])).toBe(".");
  });
});

describe("bank CSV", () => {
  it("reads a Chase checking export (signed amounts, negative = spending)", () => {
    const { guess, data } = csv("chase-checking.csv");
    expect(guess.mapping.columns).toMatchObject({ date: "Posting Date", description: "Description", amount: "Amount" });
    expect(guess.mapping.amountSign).toBe("negativeIsOutflow");
    expect(guess.confident).toBe(true);
    expect(data.transactions.map((t) => [t.date, t.amount])).toEqual([
      ["2026-12-01", 6.5],
      ["2026-12-01", -2500],
      ["2026-11-28", 84.12],
      ["2026-11-27", 1200],
    ]);
    expect(data.accounts).toHaveLength(1);
  });

  it("reads a Chase card export and keeps its categories", () => {
    const { guess, data } = csv("chase-card.csv");
    expect(guess.mapping.columns.date).toBe("Transaction Date");
    expect(guess.mapping.columns.direction).toBeUndefined(); // "Type" ignored: amounts are signed
    expect(data.transactions[0]).toMatchObject({ name: "TRADER JOE S #123", amount: 45.67, category: "Groceries" });
    expect(data.transactions[2].amount).toBe(-500); // the payment is money in
    expect(data.categories).toEqual(["Groceries", "Shopping", "Travel"]);
  });

  it("works out that Amex files use positive for charges", () => {
    const { guess, data } = csv("amex.csv");
    expect(guess.mapping.amountSign).toBe("positiveIsOutflow");
    expect(data.transactions.find((t) => /AUTOPAY/.test(t.name))?.amount).toBe(-1250);
    expect(data.transactions[0].amount).toBe(62.1);
  });

  it("reads separate debit and credit columns (Capital One)", () => {
    const { guess, data } = csv("capital-one.csv");
    expect(guess.mapping.columns).toMatchObject({ debit: "Debit", credit: "Credit" });
    expect(guess.mapping.columns.amount).toBeUndefined();
    expect(data.transactions.map((t) => t.amount)).toEqual([41.2, -300, 13.85]);
  });

  it("uses a debit/credit type column and splits accounts (Mint)", () => {
    const { guess, data } = csv("mint.csv");
    expect(guess.mapping.columns).toMatchObject({ direction: "Transaction Type", account: "Account Name", memo: "Notes" });
    expect(data.transactions.map((t) => t.amount)).toEqual([5.75, -2500, 1800]);
    expect(data.accounts.map((a) => [a.name, a.type])).toEqual([
      ["Freedom Card", "credit"],
      ["Everyday Checking", "depository"],
    ]);
    expect(data.transactions[2].memo).toBe("December rent");
  });

  it("handles a file with no header row (Wells Fargo)", () => {
    const { table, guess, data } = csv("wells-fargo-headerless.csv");
    expect(table.headerless).toBe(true);
    expect(guess.confident).toBe(false); // the user should glance at the matching
    expect(guess.mapping.columns).toMatchObject({ date: "Column 1", amount: "Column 2", description: "Column 5" });
    expect(data.transactions.map((t) => t.amount)).toEqual([23.45, -1500, 9.99]);
  });

  it("skips a preamble above the real header", () => {
    const { table, guess, data } = csv("preamble.csv");
    expect(table.headers[0]).toBe("Transaction Date");
    expect(guess.mapping.columns).toMatchObject({ debit: "Withdrawals", credit: "Deposits" });
    expect(data.transactions.map((t) => t.amount)).toEqual([54.32, -2000]);
  });

  it("reads a European export (semicolons, comma decimals, day-first dates)", () => {
    const { guess, data } = csv("european.csv");
    expect(guess.mapping.columns).toMatchObject({ date: "Buchungstag", description: "Verwendungszweck", amount: "Betrag" });
    expect(guess.mapping.decimal).toBe(",");
    expect(guess.mapping.dateOrder).toBe("dmy");
    expect(data.transactions.map((t) => [t.date, t.amount])).toEqual([
      ["2026-11-28", 45.3],
      ["2026-11-27", -3250],
      ["2026-11-26", 1100],
    ]);
  });

  it("flips signs when the user says positive is spending", () => {
    const { table, guess } = csv("chase-checking.csv");
    const flipped = { ...guess.mapping, amountSign: "positiveIsOutflow" as const };
    expect(rowAmount(table.rows[0], flipped)).toBe(-6.5);
  });

  it("fingerprints headers regardless of order or case", () => {
    expect(headerFingerprint(["Date", "Amount"])).toBe(headerFingerprint(["amount", "DATE"]));
    expect(headerFingerprint(["Date", "Amount"])).not.toBe(headerFingerprint(["Date", "Amount", "Memo"]));
  });
});

describe("bank OFX / QFX", () => {
  it("reads a checking statement", () => {
    const text = read("checking.ofx");
    expect(isBankOfx(text)).toBe(true);
    const data = parseBankOfx(text, meta);
    expect(data.accounts).toHaveLength(1);
    expect(data.accounts[0]).toMatchObject({ key: "9876543210", type: "depository", mask: "3210", balance: 3257.83 });
    expect(data.transactions.map((t) => [t.date, t.amount, t.externalId])).toEqual([
      ["2026-12-03", 42.17, "202612031"],
      ["2026-12-01", -2500, "202612011"],
      ["2026-11-30", 1200, "202611301"],
    ]);
    expect(data.transactions[0].name).toBe("PG&E WEB ONLINE");
    expect(data.transactions[2].name).toMatch(/1043/);
  });

  it("reads a credit card QFX, with the balance owed as a positive number", () => {
    const data = parseBankOfx(read("card.qfx"), meta);
    expect(data.accounts[0]).toMatchObject({ type: "credit", mask: "4321", balance: 1234.56 });
    expect(data.transactions.map((t) => t.amount)).toEqual([89.99, -300]);
  });
});

describe("YNAB export", () => {
  it("folds splits, links transfers and leaves out the starting balance", () => {
    const text = read("ynab-register.csv");
    expect(isYnabRegister(readBankCsv(text).headers)).toBe(true);
    const data = parseYnabRegister(text, meta);
    expect(data.source).toBe("ynab_csv");
    expect(data.accounts.map((a) => [a.name, a.type, a.balance])).toEqual([
      ["Checking", "depository", 3250],
      ["Visa", "credit", -184.51], // paid down past zero: YNAB shows the card in credit
    ]);
    const tj = data.transactions.find((t) => t.name === "Trader Joe's")!;
    expect(tj.amount).toBe(50);
    expect(tj.splits).toEqual([
      { amount: 40, category: "Everyday Expenses: Groceries", memo: "food" },
      { amount: 10, category: "Everyday Expenses: Household", memo: "soap" },
    ]);
    const out = data.transactions.find((t) => t.accountKey === "Checking" && t.transferAccountKey === "Visa")!;
    expect(out.amount).toBe(200);
    expect(data.transactions.find((t) => t.accountKey === "Visa" && t.transferAccountKey === "Checking")!.amount).toBe(-200);
    expect(data.transactions.some((t) => /starting balance/i.test(t.name))).toBe(false);
    expect(data.transactions.find((t) => t.name === "Acme Corp")!.amount).toBe(-2500);
  });

  it("reads a tab-separated export with comma decimals and day-first dates", () => {
    const data = parseYnabRegister(read("ynab-register-sek.tsv"), meta);
    expect(data.transactions.map((t) => [t.date, t.amount])).toEqual([
      ["2026-12-03", 230.5],
      ["2026-11-25", -32000],
    ]);
  });

  it("finds the register inside the export zip", () => {
    const zip = makeZip([
      { name: "My Plan as of 2026-12-05 10-00 - Plan.csv", data: Buffer.from('"Month","Category"\n') },
      { name: "My Plan as of 2026-12-05 10-00 - Register.csv", data: Buffer.from(read("ynab-register.csv")) },
    ]);
    expect(isZip(zip)).toBe(true);
    const d = detectImport(zip, "YNAB Export.zip");
    expect(d.kind).toBe("dataset");
    if (d.kind === "dataset") {
      expect(d.dataset.source).toBe("ynab_csv");
      expect(d.dataset.label).toMatch(/^My Plan/);
    }
  });
});

describe("YNAB API", () => {
  const accounts = [
    { id: "a1", name: "Checking", type: "checking", on_budget: true, closed: false, balance: 1_234_560 },
    { id: "a2", name: "Visa", type: "creditCard", on_budget: true, closed: false, balance: -50_000 },
    { id: "a3", name: "Old", type: "savings", on_budget: true, closed: true, balance: 0, deleted: true },
  ];
  const groups = [
    { name: "Bills", deleted: false, categories: [{ id: "c1", name: "Rent", deleted: false }] },
    { name: "Food", deleted: false, categories: [{ id: "c2", name: "Groceries", deleted: false }, { id: "c3", name: "Dining", deleted: false }] },
  ];
  const txns = [
    {
      id: "t1", date: "2026-12-01", amount: -1_800_000, memo: null, cleared: "cleared", account_id: "a1",
      payee_name: "Landlord", category_id: "c1", category_name: "Rent", transfer_account_id: null,
      transfer_transaction_id: null, deleted: false, subtransactions: [],
    },
    {
      id: "t2", date: "2026-12-02", amount: -60_000, memo: "weekly", cleared: "uncleared", account_id: "a2",
      payee_name: "Costco", category_id: null, category_name: "Split", transfer_account_id: null,
      transfer_transaction_id: null, deleted: false,
      subtransactions: [
        { id: "s1", amount: -45_000, memo: null, category_name: "Groceries", category_id: "c2", transfer_account_id: null, deleted: false },
        { id: "s2", amount: -15_000, memo: "lunch", category_name: "Dining", category_id: "c3", transfer_account_id: null, deleted: false },
      ],
    },
    {
      id: "t3", date: "2026-12-03", amount: -100_000, memo: null, cleared: "cleared", account_id: "a1",
      payee_name: "Transfer : Visa", category_id: null, category_name: null, transfer_account_id: "a2",
      transfer_transaction_id: "t4", deleted: false, subtransactions: [],
    },
    {
      id: "t4", date: "2026-12-03", amount: 100_000, memo: null, cleared: "cleared", account_id: "a2",
      payee_name: "Transfer : Checking", category_id: null, category_name: null, transfer_account_id: "a1",
      transfer_transaction_id: "t3", deleted: false, subtransactions: [],
    },
    {
      id: "t5", date: "2026-12-04", amount: -1, memo: null, cleared: "cleared", account_id: "a1",
      payee_name: "Gone", category_id: null, category_name: null, transfer_account_id: null,
      transfer_transaction_id: null, deleted: true, subtransactions: [],
    },
  ];

  it("turns milliunits into dollars in Plaid sign, with splits and transfers", () => {
    const data = ynabApiToDataset("Household", accounts, groups, txns);
    expect(data.source).toBe("ynab_api");
    expect(data.accounts.map((a) => [a.key, a.type, a.balance])).toEqual([
      ["a1", "depository", 1234.56],
      ["a2", "credit", 50],
    ]);
    expect(data.transactions.map((t) => t.externalId)).toEqual(["t1", "t2", "t3", "t4"]);
    expect(data.transactions[0]).toMatchObject({ amount: 1800, category: "Bills: Rent" });
    expect(data.transactions[1].splits).toEqual([
      { amount: 45, category: "Food: Groceries", memo: null },
      { amount: 15, category: "Food: Dining", memo: "lunch" },
    ]);
    expect(data.transactions[2]).toMatchObject({ amount: 100, transferAccountKey: "a2", transferExternalId: "t4" });
  });

  it("calls the plans endpoints with the token and since_date", async () => {
    const seen: string[] = [];
    const fake = async (url: string, init?: { headers?: Record<string, string> }) => {
      seen.push(url);
      expect(init?.headers?.Authorization).toBe("Bearer tok");
      const data = url.endsWith("/plans")
        ? { plans: [{ id: "p1", name: "Household", last_modified_on: "2026-12-01T00:00:00Z" }] }
        : url.includes("/accounts")
          ? { accounts }
          : url.includes("/categories")
            ? { category_groups: groups }
            : { transactions: txns };
      return { ok: true, status: 200, json: async () => ({ data }) };
    };
    expect(await listYnabPlans("tok", fake)).toEqual([{ id: "p1", name: "Household", lastModified: "2026-12-01T00:00:00Z" }]);
    const ds = await fetchYnabPlan("tok", { id: "p1", name: "Household" }, { sinceDate: "2020-01-01", fetchFn: fake });
    expect(ds.transactions).toHaveLength(4);
    expect(seen).toContain("https://api.ynab.com/v1/plans/p1/transactions?since_date=2020-01-01");
  });

  it("explains a rejected token", async () => {
    const fake = async () => ({ ok: false, status: 401, json: async () => ({}) });
    await expect(listYnabPlans("bad", fake)).rejects.toThrow(/didn't accept that token/);
  });
});

/** A small Actual Budget database with the tables the reader uses. */
function actualDb(): Buffer {
  const db = new Database(":memory:");
  db.exec(`
    CREATE TABLE accounts (id TEXT PRIMARY KEY, name TEXT, offbudget INTEGER DEFAULT 0, closed INTEGER DEFAULT 0, tombstone INTEGER DEFAULT 0);
    CREATE TABLE category_groups (id TEXT PRIMARY KEY, name TEXT, tombstone INTEGER DEFAULT 0);
    CREATE TABLE categories (id TEXT PRIMARY KEY, name TEXT, cat_group TEXT, tombstone INTEGER DEFAULT 0);
    CREATE TABLE category_mapping (id TEXT PRIMARY KEY, transferId TEXT);
    CREATE TABLE payees (id TEXT PRIMARY KEY, name TEXT, transfer_acct TEXT, tombstone INTEGER DEFAULT 0);
    CREATE TABLE payee_mapping (id TEXT PRIMARY KEY, targetId TEXT);
    CREATE TABLE transactions (
      id TEXT PRIMARY KEY, isParent INTEGER DEFAULT 0, isChild INTEGER DEFAULT 0, acct TEXT, category TEXT,
      amount INTEGER, description TEXT, notes TEXT, date INTEGER, starting_balance_flag INTEGER DEFAULT 0,
      transferred_id TEXT, parent_id TEXT, tombstone INTEGER DEFAULT 0
    );
    INSERT INTO accounts VALUES ('acc-chk','Checking',0,0,0),('acc-visa','Sapphire Visa',0,0,0),('acc-gone','Deleted',0,0,1);
    INSERT INTO category_groups VALUES ('g1','Food',0),('g2','Income',0);
    INSERT INTO categories VALUES ('c-gro','Groceries','g1',0),('c-din','Dining','g1',0),('c-inc','Salary','g2',0);
    INSERT INTO category_mapping VALUES ('c-gro','c-gro'),('c-din','c-din'),('c-inc','c-inc'),('c-old','c-gro');
    INSERT INTO payees VALUES ('p-tj','Trader Joes',NULL,0),('p-acme','Acme',NULL,0),('p-to-visa','',  'acc-visa',0),('p-to-chk','','acc-chk',0),('p-start','Starting Balance',NULL,0);
    INSERT INTO payee_mapping VALUES ('p-tj','p-tj'),('p-acme','p-acme'),('p-to-visa','p-to-visa'),('p-to-chk','p-to-chk'),('p-start','p-start');
    INSERT INTO transactions (id,isParent,isChild,acct,category,amount,description,notes,date,starting_balance_flag,transferred_id,parent_id) VALUES
      ('t-start',0,0,'acc-chk',NULL,100000,'p-start',NULL,20261101,1,NULL,NULL),
      ('t-pay',0,0,'acc-chk','c-inc',250000,'p-acme','paycheck',20261201,0,NULL,NULL),
      ('t-tj',0,0,'acc-visa','c-old',-4567,'p-tj',NULL,20261202,0,NULL,NULL),
      ('t-split',1,0,'acc-visa',NULL,-6000,'p-tj',NULL,20261203,0,NULL,NULL),
      ('t-split/1',0,1,'acc-visa','c-gro',-4000,NULL,'food',20261203,0,NULL,'t-split'),
      ('t-split/2',0,1,'acc-visa','c-din',-2000,NULL,NULL,20261203,0,NULL,'t-split'),
      ('t-xfer-out',0,0,'acc-chk',NULL,-20000,'p-to-visa',NULL,20261204,0,'t-xfer-in',NULL),
      ('t-xfer-in',0,0,'acc-visa',NULL,20000,'p-to-chk',NULL,20261204,0,'t-xfer-out',NULL);
    INSERT INTO transactions (id,acct,amount,description,date,tombstone) VALUES ('t-dead','acc-chk',-1,'p-tj',20261205,1);
  `);
  const buf = db.serialize();
  db.close();
  return buf;
}

describe("Actual Budget export", () => {
  it("reads accounts, splits, transfers and categories from the zip", () => {
    const zip = makeZip([
      { name: "My-Budget-abc/db.sqlite", data: actualDb() },
      { name: "My-Budget-abc/metadata.json", data: Buffer.from(JSON.stringify({ budgetName: "My Budget" })), store: true },
    ]);
    expect(unpackActualExport(zip).budgetName).toBe("My Budget");
    const data = parseActualExport(zip, { label: "export.zip", fileHash: "h" });
    expect(data.label).toBe("My Budget");
    expect(data.accounts.map((a) => [a.key, a.type, a.balance])).toEqual([
      ["acc-chk", "depository", 3300],
      ["acc-visa", "credit", -94.33], // -45.67 - 60.00 (split parent only) + 200.00 paid past zero
    ]);
    const byId = new Map(data.transactions.map((t) => [t.externalId, t]));
    expect(byId.has("t-start")).toBe(false);
    expect(byId.has("t-dead")).toBe(false);
    expect(byId.get("t-pay")).toMatchObject({ amount: -2500, category: "Income: Salary", name: "Acme", memo: "paycheck" });
    expect(byId.get("t-tj")).toMatchObject({ amount: 45.67, category: "Food: Groceries" }); // merged category followed
    expect(byId.get("t-split")!.splits).toEqual([
      { amount: 40, category: "Food: Groceries", memo: "food" },
      { amount: 20, category: "Food: Dining", memo: null },
    ]);
    expect(byId.get("t-xfer-out")).toMatchObject({ amount: 200, transferAccountKey: "acc-visa", transferExternalId: "t-xfer-in" });
    expect(data.warnings.some((w) => /starting-balance/.test(w.message))).toBe(true);
  });

  it("is detected from the file alone, zipped or not", () => {
    const raw = actualDb();
    expect(detectImport(raw, "db.sqlite").kind).toBe("dataset");
    const d = detectImport(makeZip([{ name: "db.sqlite", data: raw }]), "budget.zip");
    expect(d.kind === "dataset" && d.dataset.source).toBe("actual");
  });

  it("rejects a zip that isn't an export", () => {
    const zip = makeZip([{ name: "a.png", data: Buffer.from("x") }, { name: "b.png", data: Buffer.from("y") }]);
    expect(() => detectImport(zip, "photos.zip")).toThrow(/isn't a YNAB or Actual Budget export/);
  });
});

describe("zip reader", () => {
  it("reads stored and deflated entries and filters by name", () => {
    const zip = makeZip([
      { name: "a.txt", data: Buffer.from("hello"), store: true },
      { name: "b.txt", data: Buffer.from("world ".repeat(100)) },
    ]);
    const entries = readZip(zip);
    expect(entries.map((e) => [e.name, e.data.toString()])).toEqual([
      ["a.txt", "hello"],
      ["b.txt", "world ".repeat(100)],
    ]);
    expect(readZip(zip, (n) => n === "b.txt")).toHaveLength(1);
  });
});

describe("detectImport", () => {
  it("sends OFX straight to review and generic CSVs to column matching", () => {
    expect(detectImport(Buffer.from(read("checking.ofx")), "x.ofx").kind).toBe("dataset");
    const d = detectImport(Buffer.from(read("amex.csv")), "amex.csv");
    expect(d.kind).toBe("table");
  });

  it("strips a UTF-8 byte-order mark", () => {
    const d = detectImport(Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from(read("amex.csv"))]), "amex.csv");
    expect(d.kind === "table" && d.table.headers[0]).toBe("Date");
  });

  it("refuses an empty file", () => {
    expect(() => detectImport(Buffer.alloc(0), "x.csv")).toThrow(/empty/);
  });
});

describe("category matching", () => {
  const existing: BudgetrCategory[] = [
    { id: "cat_food", name: "Food & Drink", group: "spending", plaidPrimary: "FOOD_AND_DRINK" },
    { id: "cat_groceries", name: "Groceries", group: "spending", plaidPrimary: null },
    { id: "cat_income", name: "Income", group: "income", plaidPrimary: "INCOME" },
    { id: "cat_transfer_out", name: "Transfer out", group: "transfer", plaidPrimary: "TRANSFER_OUT" },
    { id: "cat_travel", name: "Travel", group: "spending", plaidPrimary: "TRAVEL" },
  ];

  it("splits group labels", () => {
    expect(splitLabel("Food: Groceries")).toEqual({ group: "Food", leaf: "Groceries" });
    expect(splitLabel("Groceries")).toEqual({ group: null, leaf: "Groceries" });
  });

  it("matches names, keeps budget-app categories, and maps card payments to transfers", () => {
    const map = suggestCategoryMap(
      ["Food: Groceries", "Fun: Concerts", "Inflow: Ready to Assign", "Credit Card Payments: Visa"],
      existing,
      "budgetApp",
    );
    expect(map["Food: Groceries"]).toEqual({ kind: "existing", categoryId: "cat_groceries" });
    expect(map["Fun: Concerts"]).toMatchObject({ kind: "create", name: "Concerts" });
    expect(map["Inflow: Ready to Assign"]).toEqual({ kind: "existing", categoryId: "cat_income" });
    expect(map["Credit Card Payments: Visa"]).toEqual({ kind: "existing", categoryId: "cat_transfer_out" });
  });

  it("maps bank categories by keyword and leaves unknown ones alone", () => {
    const map = suggestCategoryMap(["Dining", "Travel", "Childcare stuff", "Misc"], existing, "bank");
    expect(map["Dining"]).toEqual({ kind: "existing", categoryId: "cat_food" });
    expect(map["Travel"]).toEqual({ kind: "existing", categoryId: "cat_travel" });
    expect(map["Childcare stuff"].kind).not.toBe("existing"); // "car" inside "childcare" isn't Transportation
    expect(map["Misc"]).toEqual({ kind: "none" });
  });
});

describe("dedupe", () => {
  const existing = [
    { id: "plaid_1", accountId: "acc", date: "2026-12-01", amount: 6.5, name: "Blue Bottle Coffee" },
    { id: "plaid_2", accountId: "acc", date: "2026-12-03", amount: 6.5, name: "Blue Bottle Coffee" },
    { id: "plaid_3", accountId: "other", date: "2026-12-01", amount: 20, name: "Shell" },
  ];

  it("matches same account and amount within 3 days, each existing row once", () => {
    const incoming = [
      { key: "a", id: "x1", accountId: "acc", date: "2026-12-02", amount: 6.5, name: "BLUE BOTTLE COFFEE SF" },
      { key: "b", id: "x2", accountId: "acc", date: "2026-12-02", amount: 6.5, name: "BLUE BOTTLE" },
      { key: "c", id: "x3", accountId: "acc", date: "2026-12-02", amount: 6.5, name: "BLUE BOTTLE" },
      { key: "d", id: "x4", accountId: "acc", date: "2026-12-01", amount: 20, name: "Shell" },
      { key: "e", id: "x5", accountId: "acc", date: "2026-12-09", amount: 6.5, name: "Blue Bottle" },
    ];
    const { duplicates } = findDuplicates(incoming, existing);
    expect([...duplicates.keys()].sort()).toEqual(["a", "b"]);
    expect(new Set(duplicates.values())).toEqual(new Set(["plaid_1", "plaid_2"]));
  });

  it("recognises rows from an earlier import by id", () => {
    const id = bankTxnId({ accountId: "acc", externalId: null, date: "2026-12-01", amount: 6.5, name: "Coffee", seq: 0 });
    expect(id).toBe(bankTxnId({ accountId: "acc", externalId: null, date: "2026-12-01", amount: 6.5, name: "Coffee", seq: 0 }));
    expect(id).not.toBe(bankTxnId({ accountId: "acc", externalId: null, date: "2026-12-01", amount: 6.5, name: "Coffee", seq: 1 }));
    const { alreadyImported, duplicates } = findDuplicates(
      [{ key: "a", id, accountId: "acc", date: "2026-12-01", amount: 6.5, name: "Coffee" }],
      [{ id, accountId: "acc", date: "2026-12-01", amount: 6.5, name: "Coffee" }],
    );
    expect(alreadyImported.has("a")).toBe(true);
    expect(duplicates.size).toBe(0);
  });
});
