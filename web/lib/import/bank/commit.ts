/**
 * Bank-import persistence: plan → preview → commit → undo.
 *
 * Nothing is written until commit. The preview runs the exact same planning
 * step as the commit (account + category resolution, ids, duplicate matching)
 * so the numbers on the review screen are the numbers that get written.
 *
 * Imported accounts get deterministic ids (`manb_` + hash of source + source
 * account key), so importing the same YNAB plan or Actual budget again lands in
 * the same budgetr accounts instead of creating copies; together with the
 * deterministic transaction ids in dedupe.ts a re-import is a no-op.
 */
import { createHash } from "node:crypto";
import { and, eq, gte, inArray, lte, sql } from "drizzle-orm";
import { db } from "@/db";
import {
  accounts,
  balanceSnapshots,
  categories,
  importBatches,
  items,
  transactionMatches,
  transactionSplits,
  transactions,
} from "@/db/schema";
import { applyTagRules } from "@/lib/tag-rules";
import { signedBalance } from "@/lib/utils";
import { isDemoMode, setDemoMode } from "@/lib/app-config";
import { wipeFinancialData } from "@/lib/demo-data";
import { MANUAL_ITEM_ID } from "@/lib/import/account";
import {
  suggestCategoryMap,
  transferCategoryId,
  type BudgetrCategory,
  type CategoryChoice,
} from "@/lib/import/bank/category-map";
import { bankTxnId, findDuplicates, DATE_WINDOW_DAYS, type ExistingRow } from "@/lib/import/bank/dedupe";
import { dateRange, type BankAccountType, type ImportDataset } from "@/lib/import/bank/types";

export type AccountChoice =
  | { action: "create"; name: string; type: BankAccountType }
  | { action: "existing"; accountId: string }
  | { action: "skip" };

export type ImportPlan = {
  accounts: Record<string, AccountChoice>;
  categories: Record<string, CategoryChoice>;
};

export const BANK_SOURCES = ["bank_csv", "bank_ofx", "ynab_csv", "ynab_api", "actual"] as const;

function hash(s: string): string {
  return createHash("sha256").update(s).digest("hex").slice(0, 16);
}

/**
 * Deterministic id for the budgetr account an imported account becomes, so a
 * second import of the same YNAB plan, Actual budget or OFX account lands in
 * the same place. A plain CSV has no account identity of its own ("__file__"),
 * so its id is tied to the file's contents: the same file again maps to the
 * same account, while a different bank's CSV doesn't collide with it.
 */
export function bankAccountId(dataset: Pick<ImportDataset, "source" | "fileHash">, key: string): string {
  const scope = key === "__file__" ? `|${dataset.fileHash ?? crypto.randomUUID()}` : "";
  return `manb_${hash(`${dataset.source}|${key}${scope}`)}`;
}

/** Accounts a bank import can land in (everything but investment accounts). */
export function listBankDestinations() {
  return db
    .select({ id: accounts.id, name: accounts.name, type: accounts.type, source: accounts.source, mask: accounts.mask })
    .from(accounts)
    .where(sql`${accounts.type} != 'investment'`)
    .all();
}

export function listCategoryOptions(): BudgetrCategory[] {
  return db
    .select({
      id: categories.id,
      name: categories.name,
      group: categories.group,
      plaidPrimary: categories.plaidPrimary,
      archived: categories.archived,
    })
    .from(categories)
    .orderBy(categories.sortOrder)
    .all();
}

/** Default plan: re-use accounts from an earlier import of the same source, else create. */
export function suggestPlan(dataset: ImportDataset): ImportPlan {
  const existingIds = new Set(
    db
      .select({ id: accounts.id })
      .from(accounts)
      .where(inArray(accounts.id, dataset.accounts.map((a) => bankAccountId(dataset, a.key)).concat("__none__")))
      .all()
      .map((r) => r.id),
  );
  const used = new Set(dataset.transactions.map((t) => t.accountKey));
  const plan: ImportPlan = { accounts: {}, categories: {} };
  for (const a of dataset.accounts) {
    const id = bankAccountId(dataset, a.key);
    if (existingIds.has(id)) plan.accounts[a.key] = { action: "existing", accountId: id };
    // A closed account with no history adds nothing but a zero row.
    else if (a.closed && !used.has(a.key)) plan.accounts[a.key] = { action: "skip" };
    else plan.accounts[a.key] = { action: "create", name: a.name, type: a.type === "investment" ? "other" : a.type };
  }
  const strategy = dataset.source === "bank_csv" || dataset.source === "bank_ofx" ? "bank" : "budgetApp";
  plan.categories = suggestCategoryMap(dataset.categories, listCategoryOptions(), strategy);
  return plan;
}

// ── planning (shared by preview and commit) ─────────────────────────────────────

type PlannedTxn = {
  key: string;
  id: string;
  accountId: string;
  accountKey: string;
  date: string;
  amount: number;
  name: string;
  memo: string | null;
  /** budgetr category id, or a "new:<label>" placeholder resolved at commit. */
  categoryRef: string | null;
  splits: { amount: number; categoryRef: string | null; note: string | null }[];
  pending: boolean;
  externalId: string | null;
  transferAccountKey: string | null;
  transferExternalId: string | null;
};

export type AccountSummary = {
  key: string;
  name: string;
  destination: string; // display name of where it lands
  action: AccountChoice["action"];
  newRows: number;
  duplicates: number;
  alreadyImported: number;
};

export type ImportPreview = {
  source: ImportDataset["source"];
  label: string;
  dateStart: string | null;
  dateEnd: string | null;
  total: number;
  newRows: number;
  duplicates: number;
  alreadyImported: number;
  skippedAccounts: number;
  accounts: AccountSummary[];
  /** Up to 8 example rows that matched something already in budgetr. */
  duplicateExamples: { date: string; name: string; amount: number; matched: string }[];
  newCategories: string[];
  demoMode: boolean;
  warnings: ImportDataset["warnings"];
};

function categoryRef(choice: CategoryChoice | undefined, label: string): string | null {
  if (!choice || choice.kind === "none") return null;
  if (choice.kind === "existing") return choice.categoryId;
  return `new:${label}`;
}

const ACCOUNT_TYPES = new Set<BankAccountType>(["depository", "credit", "loan", "other"]);

/** Drop anything in a client-sent plan that doesn't point at a real target. */
function sanitize(dataset: ImportDataset, p: ImportPlan, cats: BudgetrCategory[]): ImportPlan {
  const destIds = new Set(listBankDestinations().map((a) => a.id));
  const catIds = new Set(cats.map((c) => c.id));
  const out: ImportPlan = { accounts: {}, categories: {} };
  for (const a of dataset.accounts) {
    const c = p.accounts?.[a.key];
    if (c?.action === "existing") {
      if (!destIds.has(c.accountId)) throw new Error(`The account chosen for "${a.name}" no longer exists. Pick another.`);
      out.accounts[a.key] = c;
    } else if (c?.action === "create") {
      out.accounts[a.key] = {
        action: "create",
        name: String(c.name ?? "").slice(0, 120) || a.name,
        type: ACCOUNT_TYPES.has(c.type) ? c.type : "other",
      };
    } else {
      out.accounts[a.key] = { action: "skip" };
    }
  }
  for (const label of dataset.categories) {
    const c = p.categories?.[label];
    if (c?.kind === "existing" && catIds.has(c.categoryId)) out.categories[label] = c;
    else if (c?.kind === "create" && String(c.name ?? "").trim())
      out.categories[label] = {
        kind: "create",
        name: String(c.name).trim().slice(0, 80),
        group: c.group === "income" ? "income" : c.group === "transfer" ? "transfer" : "spending",
      };
    else out.categories[label] = { kind: "none" };
  }
  return out;
}

function plan(dataset: ImportDataset, raw: ImportPlan) {
  const cats = listCategoryOptions();
  const p = sanitize(dataset, raw, cats);
  const accountIdFor = new Map<string, string>();
  for (const a of dataset.accounts) {
    const c = p.accounts[a.key];
    if (!c || c.action === "skip") continue;
    accountIdFor.set(a.key, c.action === "existing" ? c.accountId : bankAccountId(dataset, a.key));
  }

  const seq = new Map<string, number>();
  const planned: PlannedTxn[] = [];
  let skippedRows = 0;
  dataset.transactions.forEach((t, i) => {
    const accountId = accountIdFor.get(t.accountKey);
    if (!accountId) {
      skippedRows++;
      return;
    }
    const contentKey = `${accountId}|${t.date}|${t.amount}|${t.name}`;
    const n = seq.get(contentKey) ?? 0;
    seq.set(contentKey, n + 1);
    const isTransfer = Boolean(t.transferAccountKey);
    const xferCat = isTransfer ? transferCategoryId(cats, t.amount) : null;
    planned.push({
      key: String(i),
      id: bankTxnId({ accountId, externalId: t.externalId, date: t.date, amount: t.amount, name: t.name, seq: n }),
      accountId,
      accountKey: t.accountKey,
      date: t.date,
      amount: t.amount,
      name: t.name,
      memo: t.memo,
      categoryRef: isTransfer ? xferCat : t.category ? categoryRef(p.categories[t.category], t.category) : null,
      splits: t.splits.map((s) => ({
        amount: s.amount,
        categoryRef: s.category ? categoryRef(p.categories[s.category], s.category) : null,
        note: s.memo,
      })),
      pending: t.pending,
      externalId: t.externalId,
      transferAccountKey: t.transferAccountKey,
      transferExternalId: t.transferExternalId,
    });
  });

  // Existing rows in the destination accounts over the file's date range.
  const { start, end } = dateRange(dataset.transactions);
  const destIds = [...new Set(planned.map((r) => r.accountId))];
  let existing: ExistingRow[] = [];
  if (destIds.length && start && end) {
    existing = db
      .select({ id: transactions.id, accountId: transactions.accountId, date: transactions.date, amount: transactions.amount, name: transactions.name })
      .from(transactions)
      .where(
        and(
          inArray(transactions.accountId, destIds),
          gte(transactions.date, shiftDate(start, -DATE_WINDOW_DAYS)),
          lte(transactions.date, shiftDate(end, DATE_WINDOW_DAYS)),
        ),
      )
      .all();
  }
  const { duplicates, alreadyImported } = findDuplicates(planned, existing);
  const existingName = new Map(existing.map((e) => [e.id, e.name] as const));
  return { planned, duplicates, alreadyImported, existingName, skippedRows, cats, p };
}

function shiftDate(d: string, days: number): string {
  const t = Date.parse(`${d}T00:00:00Z`) + days * 86_400_000;
  return new Date(t).toISOString().slice(0, 10);
}

export function previewBankImport(dataset: ImportDataset, raw: ImportPlan): ImportPreview {
  const { planned, duplicates, alreadyImported, existingName, p } = plan(dataset, raw);
  const destNames = new Map(listBankDestinations().map((a) => [a.id, a.name] as const));

  const accountsOut: AccountSummary[] = [];
  let skippedAccounts = 0;
  for (const a of dataset.accounts) {
    const c = p.accounts[a.key] ?? { action: "skip" as const };
    if (c.action === "skip") {
      skippedAccounts++;
      continue;
    }
    const rows = planned.filter((r) => r.accountKey === a.key);
    const dup = rows.filter((r) => duplicates.has(r.key)).length;
    const already = rows.filter((r) => alreadyImported.has(r.key)).length;
    accountsOut.push({
      key: a.key,
      name: a.name,
      destination: c.action === "create" ? `New: ${c.name}` : (destNames.get(c.accountId) ?? c.accountId),
      action: c.action,
      newRows: rows.length - dup - already,
      duplicates: dup,
      alreadyImported: already,
    });
  }

  const duplicateExamples = planned
    .filter((r) => duplicates.has(r.key))
    .slice(0, 8)
    .map((r) => ({ date: r.date, name: r.name, amount: r.amount, matched: existingName.get(duplicates.get(r.key)!) ?? "" }));

  const newCategories = Object.values(p.categories)
    .filter((c): c is Extract<CategoryChoice, { kind: "create" }> => c.kind === "create")
    .map((c) => c.name);

  let start: string | null = null;
  let end: string | null = null;
  for (const r of planned) {
    if (!start || r.date < start) start = r.date;
    if (!end || r.date > end) end = r.date;
  }
  return {
    source: dataset.source,
    label: dataset.label,
    dateStart: start,
    dateEnd: end,
    total: planned.length,
    newRows: planned.length - duplicates.size - alreadyImported.size,
    duplicates: duplicates.size,
    alreadyImported: alreadyImported.size,
    skippedAccounts,
    accounts: accountsOut,
    duplicateExamples,
    newCategories: [...new Set(newCategories)],
    demoMode: isDemoMode(),
    warnings: dataset.warnings,
  };
}

export type BankCommitResult = {
  batchId: string;
  imported: number;
  duplicates: number;
  alreadyImported: number;
  accountsCreated: number;
  categoriesCreated: number;
};

/** Write a planned import. Idempotent: re-running it imports nothing new. */
export function commitBankImport(dataset: ImportDataset, raw: ImportPlan): BankCommitResult {
  // Imports are real data; mixing them into the sample dataset would make both
  // meaningless, so leave demo mode the same way the setup flow does.
  if (isDemoMode()) {
    // Sample accounts are about to disappear, so anything aimed at one becomes
    // a new account instead. Checked before the wipe so a bad plan can't leave
    // the user with neither the sample data nor their import.
    const safe = sanitize(dataset, raw, listCategoryOptions());
    for (const a of dataset.accounts) {
      if (safe.accounts[a.key]?.action === "existing") safe.accounts[a.key] = { action: "create", name: a.name, type: a.type === "investment" ? "other" : a.type };
    }
    raw = safe;
    wipeFinancialData();
    setDemoMode(false);
  }

  const { planned, duplicates, alreadyImported, cats, p } = plan(dataset, raw);
  const now = new Date();
  const today = now.toISOString().slice(0, 10);
  const batchId = `imp_batch_${crypto.randomUUID().slice(0, 8)}`;
  const { start, end } = dateRange(dataset.transactions);
  const singleAccount = new Set(planned.map((r) => r.accountId));

  let imported = 0;
  let accountsCreated = 0;
  let categoriesCreated = 0;
  const insertedIds: string[] = [];

  db.transaction((tx) => {
    tx.insert(importBatches)
      .values({
        id: batchId,
        source: dataset.source,
        broker: null,
        accountId: singleAccount.size === 1 && !dataset.accounts.some((a) => p.accounts[a.key]?.action === "create") ? [...singleAccount][0] : null,
        fileName: dataset.label,
        fileHash: dataset.fileHash,
        rowsParsed: dataset.transactions.length,
        rowsImported: 0,
        dateStart: start,
        dateEnd: end,
        symbolCount: 0,
        status: "committed",
        createdAt: now,
      })
      .run();

    // Accounts.
    const needsManualItem = dataset.accounts.some((a) => p.accounts[a.key]?.action === "create");
    if (needsManualItem) {
      tx.insert(items)
        .values({
          id: MANUAL_ITEM_ID,
          accessToken: "",
          institutionName: "Manual & imported",
          status: "active",
          source: "manual",
          createdAt: now,
          updatedAt: now,
        })
        .onConflictDoNothing({ target: items.id })
        .run();
    }
    for (const a of dataset.accounts) {
      const c = p.accounts[a.key];
      if (c?.action !== "create") continue;
      const id = bankAccountId(dataset, a.key);
      const res = tx
        .insert(accounts)
        .values({
          id,
          itemId: MANUAL_ITEM_ID,
          source: "manual",
          name: c.name.trim() || a.name,
          mask: a.mask,
          type: c.type,
          subtype: a.subtype,
          currentBalance: a.balance,
          isoCurrencyCode: a.isoCurrencyCode ?? "USD",
          excluded: false,
          updatedAt: now,
        })
        .onConflictDoNothing({ target: accounts.id })
        .run();
      if (res.changes > 0) accountsCreated++;
      if (a.balance != null) {
        tx.insert(balanceSnapshots)
          .values({ accountId: id, date: today, balance: signedBalance(c.type, a.balance), type: c.type, isoCurrencyCode: a.isoCurrencyCode })
          .onConflictDoUpdate({
            target: [balanceSnapshots.accountId, balanceSnapshots.date],
            set: { balance: signedBalance(c.type, a.balance), type: c.type },
          })
          .run();
      }
    }

    // New categories.
    const newCatId = new Map<string, string>();
    const maxSort = tx.select({ n: sql<number>`coalesce(max(${categories.sortOrder}), 0)` }).from(categories).get();
    let sort = (maxSort?.n ?? 0) + 1;
    const createdByName = new Map<string, string>();
    for (const [label, choice] of Object.entries(p.categories)) {
      if (choice.kind !== "create") continue;
      const nameKey = choice.name.trim().toLowerCase();
      const reuse = createdByName.get(nameKey) ?? cats.find((c) => c.name.trim().toLowerCase() === nameKey)?.id;
      if (reuse) {
        newCatId.set(label, reuse);
        continue;
      }
      const id = `cat_imp_${hash(`${choice.group}|${nameKey}`)}`;
      const res = tx
        .insert(categories)
        .values({ id, name: choice.name.trim(), group: choice.group, plaidPrimary: null, sortOrder: sort++, archived: false })
        .onConflictDoNothing({ target: categories.id })
        .run();
      if (res.changes > 0) categoriesCreated++;
      createdByName.set(nameKey, id);
      newCatId.set(label, id);
    }
    const plaidOf = new Map(cats.map((c) => [c.id, c.plaidPrimary] as const));
    const resolve = (ref: string | null) => (ref?.startsWith("new:") ? (newCatId.get(ref.slice(4)) ?? null) : ref);

    // Transactions (+ splits).
    for (const r of planned) {
      if (duplicates.has(r.key) || alreadyImported.has(r.key)) continue;
      const catId = r.splits.length ? null : resolve(r.categoryRef);
      const res = tx
        .insert(transactions)
        .values({
          id: r.id,
          accountId: r.accountId,
          amount: r.amount,
          isoCurrencyCode: null,
          date: r.date,
          name: r.name,
          merchantName: null,
          category: catId ? (plaidOf.get(catId) ?? null) : null,
          categoryDetailed: null,
          pending: r.pending,
          paymentChannel: null,
          userCategoryId: catId,
          notes: r.memo,
          importBatchId: batchId,
        })
        .onConflictDoNothing({ target: transactions.id })
        .run();
      if (res.changes === 0) continue;
      imported++;
      insertedIds.push(r.id);
      r.splits.forEach((s, i) => {
        tx.insert(transactionSplits)
          .values({ id: `${r.id}_s${i}`, transactionId: r.id, categoryId: resolve(s.categoryRef), amount: s.amount, note: s.note })
          .onConflictDoNothing({ target: transactionSplits.id })
          .run();
      });
    }

    // Link both halves of transfers the source recorded, so cashflow doesn't
    // count money moved between your own accounts as spending and income.
    const inserted = new Set(insertedIds);
    const byExternal = new Map<string, PlannedTxn>();
    for (const r of planned) if (r.externalId) byExternal.set(r.externalId, r);
    const done = new Set<string>();
    for (const r of planned) {
      if (!inserted.has(r.id) || !r.transferAccountKey) continue;
      let other: PlannedTxn | undefined =
        r.transferExternalId != null ? byExternal.get(r.transferExternalId) : undefined;
      if (!other) {
        other = planned.find(
          (o) =>
            o !== r &&
            o.accountKey === r.transferAccountKey &&
            o.date === r.date &&
            Math.abs(o.amount + r.amount) < 0.005 &&
            !done.has(o.id),
        );
      }
      if (!other || !inserted.has(other.id) || done.has(r.id)) continue;
      const [a, b] = r.id < other.id ? [r.id, other.id] : [other.id, r.id];
      tx.insert(transactionMatches)
        .values({ id: `match_${hash(`${a}|${b}`)}`, txnAId: a, txnBId: b, kind: "transfer", status: "confirmed", createdAt: now })
        .onConflictDoNothing()
        .run();
      done.add(r.id);
      done.add(other.id);
    }

    tx.update(importBatches).set({ rowsImported: imported }).where(eq(importBatches.id, batchId)).run();
  });

  if (insertedIds.length) applyTagRules(insertedIds);

  return {
    batchId,
    imported,
    duplicates: duplicates.size,
    alreadyImported: alreadyImported.size,
    accountsCreated,
    categoriesCreated,
  };
}

/**
 * Undo a bank import: delete exactly the transactions it added (splits and
 * transfer links cascade), then remove any account the importer created that
 * is now empty. Categories it created are kept, since budgets may use them.
 */
export function revertBankBatch(batchId: string): { deleted: number; accountsRemoved: number } {
  return db.transaction((tx) => {
    const touched = tx
      .selectDistinct({ accountId: transactions.accountId })
      .from(transactions)
      .where(eq(transactions.importBatchId, batchId))
      .all()
      .map((r) => r.accountId);
    const res = tx.delete(transactions).where(eq(transactions.importBatchId, batchId)).run();
    let accountsRemoved = 0;
    for (const id of touched) {
      if (!id.startsWith("manb_")) continue;
      const left = tx.select({ n: sql<number>`count(*)` }).from(transactions).where(eq(transactions.accountId, id)).get();
      if ((left?.n ?? 0) === 0) {
        accountsRemoved += tx.delete(accounts).where(eq(accounts.id, id)).run().changes;
      }
    }
    tx.update(importBatches).set({ status: "reverted" }).where(eq(importBatches.id, batchId)).run();
    return { deleted: res.changes, accountsRemoved };
  });
}

/** Bank import batches, newest first. */
export function listBankBatches() {
  return db
    .select()
    .from(importBatches)
    .where(inArray(importBatches.source, [...BANK_SOURCES]))
    .orderBy(sql`${importBatches.createdAt} DESC`)
    .all();
}
