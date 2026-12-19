"use server";

import { revalidatePath } from "next/cache";
import { db } from "@/db";
import {
  accounts,
  allocationTargets,
  attachments,
  budgetRollovers,
  budgets,
  categories,
  costBasisMethod,
  holdingCostBasisOverrides,
  investmentAssetClasses,
  investmentGeographies,
  investmentSectors,
  items,
  manualHoldings,
  savedFilters,
  tagBudgets,
  tagRules,
  tags,
  taxLotOverrides,
  transactionMatches,
  transactionSplits,
  transactionTags,
  transactions,
  vendorGroupMembers,
  vendorGroups,
  walletTokenRules,
  wallets,
} from "@/db/schema";
import { decrypt } from "@/lib/crypto";
import { getPlaidClient } from "@/lib/plaid";
import { isValidAddress, type Chain } from "@/lib/onchain";
import { syncWallet, type WalletSyncResult } from "@/lib/wallet-sync";
import { and, eq, inArray, sql } from "drizzle-orm";
import { applyTagRules } from "@/lib/tag-rules";
import { cleanTransactionName } from "@/lib/utils";
import {
  getAttachments,
  getCategoryDailySpend,
  getCategoryMonthlyBreakdown,
  getCategorySuggestion,
  getCategoryTransactions,
  getTagSuggestions,
  getTransactionSplits,
  getTransactionsByDate,
  spendRowsCte,
  type AttachmentRow,
  type CategoryDay,
  type CategoryMonth,
  type CategorySuggestion,
  type TagSuggestion,
  type TransactionRow,
  type TransactionSplitRow,
  type TxnCriteria,
} from "@/lib/queries";
import { getMatchCounterpart, type MatchCounterpart, type MatchKind } from "@/lib/matching";
import { settledOnly } from "@/lib/pending";
import { deleteAttachmentFile, saveAttachmentFile } from "@/lib/attachments";

/**
 * Server Actions for budgetr's user overlay (categories, review status, tags,
 * notes, budgets). Each mutation writes to the local SQLite DB and then
 * revalidates the whole app — pages are `force-dynamic`, and revalidating the
 * root layout also refreshes the sidebar's account/nav data.
 *
 * Populated per phase: Phase 1 (categories), Phase 2 (review/tags/notes),
 * Phase 3 (budgets).
 */

/** Invalidate every route + the layout so server components re-read the DB. */
function revalidateAll() {
  revalidatePath("/", "layout");
}

// ── Accounts ──────────────────────────────────────────────────────────────

/**
 * Hide/show an account. Excluded accounts drop out of net worth, the sidebar,
 * the accounts total, and cashflow cash — but stay listed (dimmed) on the
 * Accounts page so they can be un-hidden. Never touched by Plaid sync.
 */
export async function setAccountExcluded(id: string, excluded: boolean) {
  await db.update(accounts).set({ excluded }).where(eq(accounts.id, id));
  revalidateAll();
}

export type DisconnectResult = {
  /** Institution name (or id) that was removed, for the confirmation copy. */
  institution: string;
  /** Accounts, transactions and holdings dropped with it. */
  accountsRemoved: number;
  /**
   * Whether Plaid's /item/remove succeeded. False means the local rows are gone
   * but the link is still live on Plaid's side — worth telling the user, since
   * they'd otherwise keep being billed for an item they think they deleted.
   */
  revokedAtPlaid: boolean;
  /** Present when the revoke failed; the reason, for the toast. */
  revokeError?: string;
};

/**
 * Disconnect an institution: revoke the Plaid link, then delete the item.
 *
 * Deleting the item cascades to its accounts and from there to transactions,
 * holdings, investment transactions and recurring streams (see db/schema.ts) —
 * so this is a full erase of everything that connection brought in, not a hide.
 * `setAccountExcluded` is the reversible option and stays the right one for
 * "stop counting this"; this is for "I closed the account / linked the wrong
 * bank / I'm done with this app touching my data".
 *
 * Order matters. Plaid is called FIRST, because if the local row is gone we no
 * longer have the access token needed to revoke, and the item would linger on
 * Plaid's side forever (still billable, still syncable by anyone holding the
 * token). But a Plaid failure does NOT block the local delete: the user asked to
 * remove their data, and a network error or an already-revoked token must not
 * trap rows in the database. The result says which half happened.
 */
export async function disconnectItem(itemId: string): Promise<DisconnectResult> {
  const item = db.select().from(items).where(eq(items.id, itemId)).get();
  if (!item) throw new Error("That connection no longer exists.");

  const owned = db.select({ id: accounts.id }).from(accounts).where(eq(accounts.itemId, itemId)).all();
  const institution = item.institutionName ?? item.id;

  // The 'manual' container holds imported/hand-entered accounts and has no real
  // access token — there is nothing at Plaid to revoke. A SimpleFIN connection
  // has no revoke call either (the user disables it in SimpleFIN; the dialog
  // says so), so deleting the item and its encrypted Access URL is the whole job.
  let revokedAtPlaid = item.source !== "plaid";
  let revokeError: string | undefined;

  if (item.source === "plaid") {
    try {
      await getPlaidClient().itemRemove({ access_token: decrypt(item.accessToken) });
      revokedAtPlaid = true;
    } catch (err) {
      revokeError = err instanceof Error ? err.message : String(err);
    }
  }

  db.delete(items).where(eq(items.id, itemId)).run();

  revalidateAll();
  return { institution, accountsRemoved: owned.length, revokedAtPlaid, revokeError };
}

// ── Categories ──────────────────────────────────────────────────────────────

type CategoryGroup = "income" | "spending" | "transfer";

/**
 * Lazily load a category's monthly breakdown + transactions for the inline
 * expandable panels on the Categories and Budgets pages. Read-only — it just
 * wraps the queries so client components can fetch on demand when a row opens.
 */
export async function getTransactionsForDate(date: string): Promise<TransactionRow[]> {
  return getTransactionsByDate(date);
}

export async function getCategoryDetail(
  categoryId: string,
): Promise<{ days: CategoryDay[]; months: CategoryMonth[]; txns: TransactionRow[] }> {
  return {
    days: getCategoryDailySpend(categoryId),
    months: getCategoryMonthlyBreakdown(categoryId),
    txns: getCategoryTransactions(categoryId),
  };
}

/** Create a user category (no Plaid mapping). Returns the new id. */
export async function createCategory(name: string, group: CategoryGroup = "spending") {
  const trimmed = name.trim();
  if (!trimmed) return;
  const id = `cat_user_${crypto.randomUUID().slice(0, 8)}`;
  const max = db.get<{ m: number }>(sql`SELECT COALESCE(MAX(sort_order), 0) AS m FROM categories`);
  db.insert(categories)
    .values({ id, name: trimmed, group, sortOrder: (max?.m ?? 0) + 1, archived: false })
    .run();
  revalidateAll();
  return id;
}

export async function renameCategory(id: string, name: string) {
  const trimmed = name.trim();
  if (!trimmed) return;
  db.update(categories).set({ name: trimmed }).where(eq(categories.id, id)).run();
  revalidateAll();
}

export async function setCategoryIcon(id: string, icon: string) {
  db.update(categories).set({ icon }).where(eq(categories.id, id)).run();
  revalidateAll();
}

/** Soft-delete: hide from pickers/reports. Transaction overrides FK set null on hard delete only. */
export async function archiveCategory(id: string) {
  db.update(categories).set({ archived: true }).where(eq(categories.id, id)).run();
  revalidateAll();
}

export async function unarchiveCategory(id: string) {
  db.update(categories).set({ archived: false }).where(eq(categories.id, id)).run();
  revalidateAll();
}

// ── Transaction review / overlay ──────────────────────────────────────────────

/** Mark one or more transactions reviewed (or un-reviewed). */
export async function setReviewed(ids: string[], reviewed: boolean) {
  if (ids.length === 0) return;
  db.update(transactions)
    .set({ reviewed })
    .where(inArray(transactions.id, ids))
    .run();
  revalidateAll();
}

/** Override a transaction's category (null clears the override → falls back to Plaid mapping). */
export async function setTransactionCategory(txnId: string, categoryId: string | null) {
  db.update(transactions)
    .set({ userCategoryId: categoryId })
    .where(eq(transactions.id, txnId))
    .run();
  revalidateAll();
}

export type VendorReclass = { vendorName: string; count: number };

/**
 * After categorizing one transaction, count OTHER transactions from the same
 * vendor (group-aware) that currently resolve to a *different* category — i.e.
 * candidates to bulk-apply the same category to. Returns null when there are
 * none. The vendor is derived from the transaction itself, so this works on any
 * page, not just Vendors.
 */
export async function getVendorReclassCount(
  txnId: string,
  categoryId: string,
): Promise<VendorReclass | null> {
  const tx = db.get<{ vendorKey: string; merchant: string | null; name: string }>(
    sql`SELECT COALESCE(NULLIF(merchant_name, ''), name) AS vendorKey,
               merchant_name AS merchant, name AS name
        FROM transactions WHERE id = ${txnId}`,
  );
  if (!tx) return null;

  const grp = db.get<{ groupId: string }>(
    sql`SELECT group_id AS groupId FROM vendor_group_members WHERE vendor_key = ${tx.vendorKey}`,
  );
  const match = grp
    ? sql`COALESCE(NULLIF(t.merchant_name, ''), t.name) IN
          (SELECT vendor_key FROM vendor_group_members WHERE group_id = ${grp.groupId})`
    : sql`COALESCE(NULLIF(t.merchant_name, ''), t.name) = ${tx.vendorKey}`;

  const row = db.get<{ n: number }>(sql`
    SELECT COUNT(*) AS n FROM transactions t
    WHERE t.id != ${txnId} AND t.pending = 0 AND ${match}
      AND COALESCE(t.user_category_id,
            (SELECT c.id FROM categories c WHERE c.plaid_primary = t.category)) IS NOT ${categoryId}`);

  const count = Number(row?.n ?? 0);
  if (count === 0) return null;
  return { vendorName: cleanTransactionName(tx.name, tx.merchant), count };
}

/**
 * Apply a category override to every (non-pending) transaction from the same
 * vendor (group-aware) as `txnId`. Returns the number of rows updated.
 */
export async function applyCategoryToVendor(txnId: string, categoryId: string): Promise<number> {
  const tx = db.get<{ vendorKey: string }>(
    sql`SELECT COALESCE(NULLIF(merchant_name, ''), name) AS vendorKey
        FROM transactions WHERE id = ${txnId}`,
  );
  if (!tx) return 0;

  const grp = db.get<{ groupId: string }>(
    sql`SELECT group_id AS groupId FROM vendor_group_members WHERE vendor_key = ${tx.vendorKey}`,
  );
  const match = grp
    ? sql`COALESCE(NULLIF(merchant_name, ''), name) IN
          (SELECT vendor_key FROM vendor_group_members WHERE group_id = ${grp.groupId})`
    : sql`COALESCE(NULLIF(merchant_name, ''), name) = ${tx.vendorKey}`;

  const res = db.run(
    sql`UPDATE transactions SET user_category_id = ${categoryId} WHERE pending = 0 AND ${match}`,
  );
  revalidateAll();
  return (res as { changes: number }).changes;
}

export async function setTransactionNotes(txnId: string, notes: string) {
  const trimmed = notes.trim();
  db.update(transactions)
    .set({ notes: trimmed || null })
    .where(eq(transactions.id, txnId))
    .run();
  revalidateAll();
}

// ── Transaction splits ────────────────────────────────────────────────────────

export type SplitInput = { categoryId: string | null; amount: number; note?: string | null };

/** Read-only loader so the detail drawer can lazily fetch a transaction's splits. */
export async function loadTransactionSplits(txnId: string): Promise<TransactionSplitRow[]> {
  return getTransactionSplits(txnId);
}

/**
 * Replace a transaction's category splits (delete-then-insert in one pass). The
 * split amounts must sum to the transaction's own amount — reject otherwise, so
 * category/budget reporting can never over- or under-count. An empty array clears
 * the splits (the transaction reverts to resolving through effectiveCatId).
 */
export async function setTransactionSplits(
  txnId: string,
  splits: SplitInput[],
): Promise<{ ok: boolean; error?: string }> {
  const tx = db
    .select({ amount: transactions.amount })
    .from(transactions)
    .where(eq(transactions.id, txnId))
    .get();
  if (!tx) return { ok: false, error: "Transaction not found." };

  const clean = splits.filter((s) => Number.isFinite(s.amount) && s.amount !== 0);
  if (clean.length === 0) {
    db.delete(transactionSplits).where(eq(transactionSplits.transactionId, txnId)).run();
    revalidateAll();
    return { ok: true };
  }

  // Split amounts must reconcile to the parent amount (allow a cent of rounding).
  const sum = clean.reduce((a, s) => a + s.amount, 0);
  if (Math.abs(sum - tx.amount) > 0.01) {
    return {
      ok: false,
      error: `Splits must add up to ${tx.amount.toFixed(2)} (currently ${sum.toFixed(2)}).`,
    };
  }

  db.transaction((t) => {
    t.delete(transactionSplits).where(eq(transactionSplits.transactionId, txnId)).run();
    for (const s of clean) {
      t.insert(transactionSplits)
        .values({
          id: `split_${crypto.randomUUID().slice(0, 8)}`,
          transactionId: txnId,
          categoryId: s.categoryId,
          amount: s.amount,
          note: s.note?.trim() || null,
        })
        .run();
    }
  });
  revalidateAll();
  return { ok: true };
}

/** Drop every split on a transaction; it reverts to single-category resolution. */
export async function clearSplits(txnId: string) {
  db.delete(transactionSplits).where(eq(transactionSplits.transactionId, txnId)).run();
  revalidateAll();
}

// ── Receipt attachments ───────────────────────────────────────────────────────

/** Read-only loader so the detail drawer can lazily fetch a transaction's files. */
export async function loadAttachments(txnId: string): Promise<AttachmentRow[]> {
  return getAttachments(txnId);
}

/**
 * Upload a receipt/invoice file for a transaction. The bytes are written to disk
 * under ATTACHMENTS_DIR (outside public/) and a metadata row records where. The
 * FormData is expected to carry `transactionId` and a `file` File. Returns a
 * simple result the client drawer can surface without throwing.
 */
export async function uploadAttachment(
  form: FormData,
): Promise<{ ok: boolean; error?: string }> {
  const txnId = String(form.get("transactionId") ?? "");
  const file = form.get("file");
  if (!txnId) return { ok: false, error: "Missing transaction." };
  if (!(file instanceof File) || file.size === 0) {
    return { ok: false, error: "Choose a file to upload." };
  }
  // Guard against runaway uploads (25 MB is generous for a receipt scan/PDF).
  if (file.size > 25 * 1024 * 1024) {
    return { ok: false, error: "File is too large (max 25 MB)." };
  }

  const txn = db
    .select({ id: transactions.id })
    .from(transactions)
    .where(eq(transactions.id, txnId))
    .get();
  if (!txn) return { ok: false, error: "Transaction not found." };

  const buffer = Buffer.from(await file.arrayBuffer());
  const filePath = saveAttachmentFile(buffer, file.name);

  db.insert(attachments)
    .values({
      id: `att_${crypto.randomUUID().slice(0, 8)}`,
      transactionId: txnId,
      filePath,
      mimeType: file.type || null,
      size: file.size,
      originalName: file.name || null,
      createdAt: new Date(),
    })
    .run();

  revalidateAll();
  return { ok: true };
}

/** Delete an attachment — remove the on-disk file, then its metadata row. */
export async function deleteAttachment(id: string) {
  const row = db
    .select({ filePath: attachments.filePath })
    .from(attachments)
    .where(eq(attachments.id, id))
    .get();
  if (row) deleteAttachmentFile(row.filePath);
  db.delete(attachments).where(eq(attachments.id, id)).run();
  revalidateAll();
}

// ── Refund & transfer matching ──────────────────────────────────────────────

/** Read-only loader so the detail drawer can lazily fetch a txn's match counterpart. */
export async function loadMatchCounterpart(txnId: string): Promise<MatchCounterpart | null> {
  return getMatchCounterpart(txnId);
}

/**
 * Link two offsetting transactions as a confirmed match, so both legs drop out of
 * cashflow and category spend. Idempotent — re-confirming (or flipping a prior
 * dismissal) just sets the pair back to `confirmed`.
 */
export async function confirmMatch(aId: string, bId: string, kind: MatchKind) {
  if (!aId || !bId || aId === bId) return;
  db.insert(transactionMatches)
    .values({
      id: `match_${crypto.randomUUID().slice(0, 8)}`,
      txnAId: aId,
      txnBId: bId,
      kind,
      status: "confirmed",
      createdAt: new Date(),
    })
    .onConflictDoUpdate({
      target: [transactionMatches.txnAId, transactionMatches.txnBId],
      set: { status: "confirmed", kind },
    })
    .run();
  revalidateAll();
}

/**
 * Record a `dismissed` tombstone for a suggested pair so it's never re-suggested,
 * without excluding either transaction from reporting.
 */
export async function dismissMatch(aId: string, bId: string) {
  if (!aId || !bId || aId === bId) return;
  db.insert(transactionMatches)
    .values({
      id: `match_${crypto.randomUUID().slice(0, 8)}`,
      txnAId: aId,
      txnBId: bId,
      kind: "transfer",
      status: "dismissed",
      createdAt: new Date(),
    })
    .onConflictDoUpdate({
      target: [transactionMatches.txnAId, transactionMatches.txnBId],
      set: { status: "dismissed" },
    })
    .run();
  revalidateAll();
}

/** Remove a match link entirely (both legs return to normal reporting). */
export async function unmatch(id: string) {
  if (!id) return;
  db.delete(transactionMatches).where(eq(transactionMatches.id, id)).run();
  revalidateAll();
}

// ── Tags ──────────────────────────────────────────────────────────────────────

/** Find-or-create a tag by name (case-insensitive), returning its id. */
function ensureTag(name: string): string {
  const trimmed = name.trim();
  const existing = db.get<{ id: string }>(
    sql`SELECT id FROM tags WHERE lower(name) = lower(${trimmed}) LIMIT 1`,
  );
  if (existing) return existing.id;
  const id = `tag_${crypto.randomUUID().slice(0, 8)}`;
  db.insert(tags).values({ id, name: trimmed }).run();
  return id;
}

/** Attach a tag (by name) to a transaction, creating the tag if new. */
export async function addTagToTransaction(txnId: string, name: string) {
  if (!name.trim()) return;
  const tagId = ensureTag(name);
  db.insert(transactionTags)
    .values({ transactionId: txnId, tagId })
    .onConflictDoNothing()
    .run();
  revalidateAll();
}

export async function removeTagFromTransaction(txnId: string, tagId: string) {
  db.delete(transactionTags)
    .where(and(eq(transactionTags.transactionId, txnId), eq(transactionTags.tagId, tagId)))
    .run();
  revalidateAll();
}

// ── History-based suggestions ───────────────────────────────────────────────────

export type TxnSuggestion = { category: CategorySuggestion | null; tags: TagSuggestion[] };

/**
 * Read-only loader wrapping the history-based category + tag suggestions so
 * client components (the detail drawer, the review inbox) can fetch on open —
 * the same lazy pattern as getVendorReclassCount. Nothing is mutated here.
 */
export async function suggestForTransaction(txnId: string): Promise<TxnSuggestion> {
  return { category: getCategorySuggestion(txnId), tags: getTagSuggestions(txnId) };
}

// ── Auto-tag rules ────────────────────────────────────────────────────────────

/**
 * Create a rule from a transaction's vendor ("always tag this vendor"), then
 * backfill the tag onto every existing matching transaction.
 */
export async function createTagRuleFromTransaction(txnId: string, tagName: string) {
  const trimmed = tagName.trim();
  if (!trimmed) return;
  const tx = db
    .select({ merchantName: transactions.merchantName, name: transactions.name })
    .from(transactions)
    .where(eq(transactions.id, txnId))
    .get();
  if (!tx) return;

  // Match on the cleanest vendor signal available.
  const pattern = (tx.merchantName?.trim() || cleanTransactionName(tx.name, null)).toLowerCase();
  if (!pattern) return;
  const label = cleanTransactionName(tx.name, tx.merchantName);
  const tagId = ensureTag(trimmed);

  db.insert(tagRules)
    .values({ id: `rule_${crypto.randomUUID().slice(0, 8)}`, pattern, label, tagId, createdAt: new Date() })
    .run();
  applyTagRules(); // backfill all existing transactions
  revalidateAll();
}

/** Optional conditions layered on top of the pattern/tag of a rule. */
export type TagRuleOptions = {
  matchType?: "contains" | "exact" | "regex";
  minAmount?: number | null;
  maxAmount?: number | null;
  accountId?: string | null;
  categoryId?: string | null;
};

// `contains`/`exact` match on the lowercased vendor signal, so store the pattern
// lowercased; `regex` is tested case-insensitively in JS, so keep it verbatim.
function normalizePattern(pattern: string, matchType: string): string {
  return matchType === "regex" ? pattern.trim() : pattern.trim().toLowerCase();
}

/**
 * Manually create a rule: when a transaction matches `pattern` (per matchType)
 * and every set condition, apply `tagName` (and optionally a category).
 */
export async function createTagRule(
  pattern: string,
  tagName: string,
  opts: TagRuleOptions = {},
) {
  const matchType = opts.matchType ?? "contains";
  const p = normalizePattern(pattern, matchType);
  const t = tagName.trim();
  if (!p || !t) return;
  const tagId = ensureTag(t);
  db.insert(tagRules)
    .values({
      id: `rule_${crypto.randomUUID().slice(0, 8)}`,
      pattern: p,
      label: pattern.trim(),
      tagId,
      matchType,
      minAmount: opts.minAmount ?? null,
      maxAmount: opts.maxAmount ?? null,
      accountId: opts.accountId ?? null,
      categoryId: opts.categoryId ?? null,
      createdAt: new Date(),
    })
    .run();
  applyTagRules();
  revalidateAll();
}

/** Edit an existing rule's pattern, tag, and conditions, then re-backfill. */
export async function updateTagRule(
  id: string,
  pattern: string,
  tagName: string,
  opts: TagRuleOptions = {},
) {
  const matchType = opts.matchType ?? "contains";
  const p = normalizePattern(pattern, matchType);
  const t = tagName.trim();
  if (!p || !t) return;
  const tagId = ensureTag(t);
  db.update(tagRules)
    .set({
      pattern: p,
      label: pattern.trim(),
      tagId,
      matchType,
      minAmount: opts.minAmount ?? null,
      maxAmount: opts.maxAmount ?? null,
      accountId: opts.accountId ?? null,
      categoryId: opts.categoryId ?? null,
    })
    .where(eq(tagRules.id, id))
    .run();
  applyTagRules();
  revalidateAll();
}

export async function deleteTagRule(id: string) {
  db.delete(tagRules).where(eq(tagRules.id, id)).run();
  revalidateAll();
}

// ── Saved filters ─────────────────────────────────────────────────────────────

/** Persist a named transaction filter set (criteria JSON-serialized). */
export async function saveFilter(name: string, criteria: TxnCriteria) {
  const trimmed = name.trim();
  if (!trimmed) return;
  db.insert(savedFilters)
    .values({
      id: `filter_${crypto.randomUUID().slice(0, 8)}`,
      name: trimmed,
      query: JSON.stringify(criteria),
      createdAt: new Date(),
    })
    .run();
  revalidateAll();
}

export async function deleteFilter(id: string) {
  db.delete(savedFilters).where(eq(savedFilters.id, id)).run();
  revalidateAll();
}

// ── Budgets ─────────────────────────────────────────────────────────────────

/** Set (or update) the monthly budget for a category. amount <= 0 clears it. */
export async function setBudget(categoryId: string, amount: number) {
  if (!Number.isFinite(amount) || amount <= 0) {
    return clearBudget(categoryId);
  }
  db.insert(budgets)
    .values({ id: `bud_${categoryId}`, categoryId, amount })
    .onConflictDoUpdate({ target: budgets.categoryId, set: { amount } })
    .run();
  revalidateAll();
}

export async function clearBudget(categoryId: string) {
  db.delete(budgets).where(eq(budgets.categoryId, categoryId)).run();
  revalidateAll();
}

/**
 * Toggle envelope/rollover mode for a category's budget. No-op if the category
 * has no budget row yet (the UI only surfaces the toggle once a budget is set).
 */
export async function setBudgetRollover(categoryId: string, enabled: boolean) {
  db.update(budgets)
    .set({ rollover: enabled })
    .where(eq(budgets.categoryId, categoryId))
    .run();
  revalidateAll();
}

/**
 * Mark a category's budget as a fixed cost (rent, a loan payment). Fixed
 * budgets are read as paid/unpaid and left out of the spending pace. A budget
 * is also treated as fixed on its own when its spend keeps landing in one
 * charge (see `looksFixed`), until this is called with `false`. No-op if the
 * category has no budget row yet, like the rollover toggle.
 */
export async function setBudgetFixed(categoryId: string, fixed: boolean) {
  // Switching it off is a decision, so it also stops budgetr from detecting
  // the budget as fixed again; switching it on leaves detection alone.
  db.update(budgets)
    .set(fixed ? { fixed } : { fixed, fixedAuto: false })
    .where(eq(budgets.categoryId, categoryId))
    .run();
  revalidateAll();
}

/**
 * Seed each rollover-enabled category's carry-in for `month` ('YYYY-MM') from
 * the prior month's leftover (budget + priorCarryIn − priorSpent), so an
 * envelope's balance rolls forward. Idempotent: re-running recomputes and
 * upserts the same (categoryId, month) carry via the unique index.
 */
export async function rolloverToMonth(month: string) {
  // Prior calendar month, handling year wrap. `month` is 1-indexed YYYY-MM, so
  // (m - 2) lands JS's 0-indexed Date on the month before it.
  const [y, m] = month.split("-").map(Number);
  const prev = new Date(y, m - 2, 1);
  const priorMonth = `${prev.getFullYear()}-${String(prev.getMonth() + 1).padStart(2, "0")}`;

  // Prior-month spend reads spend_rows, not raw transactions, so it matches
  // what the budgets page showed for that month: a split bill charges the
  // envelope only your own share, and the reimbursable slice — parked in the
  // `transfer` group — never touches it. Summing parent amounts here shrank the
  // carry-in rolled forward by other people's share of every split bill.
  const rows = db.all<{ categoryId: string; leftover: number }>(
    sql`WITH ${spendRowsCte}
        SELECT cat.id AS categoryId,
           (b.amount
             + COALESCE((
                 SELECT r.carry_in FROM budget_rollovers r
                 WHERE r.category_id = cat.id AND r.month = ${priorMonth}
               ), 0)
             - COALESCE((
                 SELECT SUM(sr.amount) FROM spend_rows sr
                 WHERE ${settledOnly("sr")} AND sr.amount > 0
                   AND sr.category_id = cat.id
                   AND substr(sr.date, 1, 7) = ${priorMonth}
               ), 0)
           ) AS leftover
        FROM budgets b
        JOIN categories cat ON cat.id = b.category_id
        WHERE b.rollover = 1 AND cat.archived = 0 AND cat."group" = 'spending'`,
  );

  for (const row of rows) {
    const carryIn = Number(row.leftover);
    db.insert(budgetRollovers)
      .values({
        id: `roll_${row.categoryId}_${month}`,
        categoryId: row.categoryId,
        month,
        carryIn,
      })
      .onConflictDoUpdate({
        target: [budgetRollovers.categoryId, budgetRollovers.month],
        set: { carryIn },
      })
      .run();
  }
  revalidateAll();
}

/** Set (or update) the monthly budget for a tag. amount <= 0 clears it. */
export async function setTagBudget(tagId: string, amount: number) {
  if (!Number.isFinite(amount) || amount <= 0) {
    return clearTagBudget(tagId);
  }
  db.insert(tagBudgets)
    .values({ id: `tagbud_${tagId}`, tagId, amount })
    .onConflictDoUpdate({ target: tagBudgets.tagId, set: { amount } })
    .run();
  revalidateAll();
}

export async function clearTagBudget(tagId: string) {
  db.delete(tagBudgets).where(eq(tagBudgets.tagId, tagId)).run();
  revalidateAll();
}

// ── Vendor groups ─────────────────────────────────────────────────────────────

/** Create a new vendor group with an optional initial member. Returns the group id. */
export async function createVendorGroup(name: string, initialVendorKey?: string) {
  const trimmed = name.trim();
  if (!trimmed) return;
  const id = `vg_${crypto.randomUUID().slice(0, 8)}`;
  db.insert(vendorGroups).values({ id, name: trimmed, createdAt: new Date() }).run();
  if (initialVendorKey) {
    db.insert(vendorGroupMembers)
      .values({ vendorKey: initialVendorKey, groupId: id })
      .onConflictDoUpdate({ target: vendorGroupMembers.vendorKey, set: { groupId: id } })
      .run();
  }
  revalidateAll();
  return id;
}

export async function renameVendorGroup(groupId: string, name: string) {
  const trimmed = name.trim();
  if (!trimmed) return;
  db.update(vendorGroups).set({ name: trimmed }).where(eq(vendorGroups.id, groupId)).run();
  revalidateAll();
}

export async function deleteVendorGroup(groupId: string) {
  // Members cascade-delete via FK.
  db.delete(vendorGroups).where(eq(vendorGroups.id, groupId)).run();
  revalidateAll();
}

/** Add a raw vendor key to an existing group (or move it from another group). */
export async function addVendorToGroup(vendorKey: string, groupId: string) {
  db.insert(vendorGroupMembers)
    .values({ vendorKey, groupId })
    .onConflictDoUpdate({ target: vendorGroupMembers.vendorKey, set: { groupId } })
    .run();
  revalidateAll();
}

/** Remove a raw vendor key from its group (returns it to standalone). */
export async function removeVendorFromGroup(vendorKey: string) {
  db.delete(vendorGroupMembers).where(eq(vendorGroupMembers.vendorKey, vendorKey)).run();
  revalidateAll();
}

// ── Manual (off-Plaid) holdings ──────────────────────────────────────────────

export type ManualHoldingInput = {
  name: string;
  symbol?: string | null;
  type?: string | null;
  quantity?: number | null;
  costBasis?: number | null;
  manualValue?: number | null;
};

/**
 * Add an off-account holding. A `symbol` makes it tickered (valued by quantity ×
 * market price); without one it's a fixed-value asset valued by `manualValue`.
 */
export async function addManualHolding(input: ManualHoldingInput) {
  const name = input.name?.trim();
  if (!name) return;
  const symbol = input.symbol?.trim().toUpperCase() || null;
  const now = new Date();
  const id = `mh_${crypto.randomUUID().slice(0, 8)}`;
  db.insert(manualHoldings)
    .values({
      id,
      symbol,
      name,
      type: input.type?.trim() || (symbol ? "crypto" : "other"),
      quantity: symbol ? input.quantity ?? null : null,
      costBasis: input.costBasis ?? null,
      manualValue: symbol ? null : input.manualValue ?? null,
      isoCurrencyCode: "USD",
      createdAt: now,
      updatedAt: now,
    })
    .run();
  revalidateAll();
  return id;
}

/** Edit an off-account holding's quantity / cost basis / fixed value / name. */
export async function updateManualHolding(
  id: string,
  patch: { name?: string; quantity?: number | null; costBasis?: number | null; manualValue?: number | null },
) {
  const now = new Date();
  const set: Record<string, unknown> = { updatedAt: now };
  if (patch.name !== undefined) set.name = patch.name.trim();
  if (patch.quantity !== undefined) set.quantity = patch.quantity;
  if (patch.costBasis !== undefined) set.costBasis = patch.costBasis;
  if (patch.manualValue !== undefined) set.manualValue = patch.manualValue;

  const row = db
    .select({
      walletId: manualHoldings.walletId,
      name: manualHoldings.name,
      contractAddress: manualHoldings.contractAddress,
    })
    .from(manualHoldings)
    .where(eq(manualHoldings.id, id))
    .get();

  db.update(manualHoldings).set(set).where(eq(manualHoldings.id, id)).run();

  // Wallet rows are rebuilt by every sync, so a user-set basis has to be mirrored
  // into the rules table to survive (see walletTokenRules).
  if (row?.walletId && patch.costBasis !== undefined) {
    db.insert(walletTokenRules)
      .values({
        holdingId: id,
        walletId: row.walletId,
        label: row.name,
        contractAddress: row.contractAddress,
        hidden: false,
        costBasis: patch.costBasis,
        createdAt: now,
        updatedAt: now,
      })
      .onConflictDoUpdate({
        target: walletTokenRules.holdingId,
        set: { costBasis: patch.costBasis, label: row.name, updatedAt: now },
      })
      .run();
  }
  revalidateAll();
}

/** Remove an off-account holding. */
export async function deleteManualHolding(id: string) {
  db.delete(manualHoldings).where(eq(manualHoldings.id, id)).run();
  revalidateAll();
}

// ── Connected crypto wallets ─────────────────────────────────────────────────

export type ConnectWalletResult =
  | { ok: true; sync: WalletSyncResult }
  | { ok: false; error: string };

const CHAINS: Chain[] = ["bitcoin", "ethereum", "solana"];

/**
 * Connect a read-only on-chain wallet and pull its (junk-filtered) balances.
 * Idempotent per (chain, address): re-connecting the same address re-syncs it.
 */
export async function connectWallet(input: {
  chain: string;
  address: string;
  label?: string | null;
}): Promise<ConnectWalletResult> {
  const chain = input.chain as Chain;
  const address = input.address?.trim();
  if (!CHAINS.includes(chain)) return { ok: false, error: "Unsupported chain." };
  if (!address || !isValidAddress(chain, address)) {
    return { ok: false, error: "That doesn't look like a valid address for this chain." };
  }

  const id = `wallet:${chain}:${address}`;
  const label = input.label?.trim() || `${chain[0].toUpperCase()}${chain.slice(1)} wallet`;
  const now = new Date();

  db.insert(wallets)
    .values({ id, chain, address, label, createdAt: now, updatedAt: now })
    .onConflictDoUpdate({ target: wallets.id, set: { label, updatedAt: now } })
    .run();

  try {
    // Re-connecting an existing address keeps its dust floor (and its hide rules).
    const existing = db
      .select({ minValueUsd: wallets.minValueUsd })
      .from(wallets)
      .where(eq(wallets.id, id))
      .get();
    const sync = await syncWallet({ id, chain, address, minValueUsd: existing?.minValueUsd ?? null });
    revalidateAll();
    return { ok: true, sync };
  } catch (e) {
    const error = e instanceof Error ? e.message : "Sync failed.";
    db.update(wallets).set({ lastError: error, updatedAt: new Date() }).where(eq(wallets.id, id)).run();
    revalidateAll();
    return { ok: false, error };
  }
}

/** Re-pull balances for an already-connected wallet. */
export async function resyncWallet(id: string): Promise<ConnectWalletResult> {
  const w = db.select().from(wallets).where(eq(wallets.id, id)).get();
  if (!w) return { ok: false, error: "Wallet not found." };
  try {
    const sync = await syncWallet({
      id: w.id,
      chain: w.chain,
      address: w.address,
      minValueUsd: w.minValueUsd,
    });
    revalidateAll();
    return { ok: true, sync };
  } catch (e) {
    const error = e instanceof Error ? e.message : "Sync failed.";
    db.update(wallets).set({ lastError: error, updatedAt: new Date() }).where(eq(wallets.id, id)).run();
    revalidateAll();
    return { ok: false, error };
  }
}

/** Disconnect a wallet and remove its imported holdings. */
export async function removeWallet(id: string) {
  // The wallet_id FK was added via ALTER TABLE, which SQLite can't attach an
  // ON DELETE action to — so delete child holdings first, then the wallet,
  // atomically. (Deleting the wallet while rows reference it would otherwise
  // fail the foreign-key constraint.)
  db.transaction((tx) => {
    tx.delete(manualHoldings).where(eq(manualHoldings.walletId, id)).run();
    tx.delete(walletTokenRules).where(eq(walletTokenRules.walletId, id)).run();
    tx.delete(wallets).where(eq(wallets.id, id)).run();
  });
  revalidateAll();
}

/**
 * Hide a wallet-imported token by hand — the manual junk filter for spam that
 * CoinGecko happens to track. Drops the holding now and writes a rule so future
 * syncs never bring it back; the wallet's snapshot totals are recomputed from the
 * surviving rows so the Accounts figure doesn't stay stale until the next sync.
 */
export async function hideWalletToken(holdingId: string) {
  const row = db
    .select({
      walletId: manualHoldings.walletId,
      name: manualHoldings.name,
      contractAddress: manualHoldings.contractAddress,
      lastValueUsd: manualHoldings.lastValueUsd,
      manualValue: manualHoldings.manualValue,
    })
    .from(manualHoldings)
    .where(eq(manualHoldings.id, holdingId))
    .get();
  if (!row?.walletId) return;
  const walletId = row.walletId;
  const now = new Date();

  db.transaction((tx) => {
    tx.insert(walletTokenRules)
      .values({
        holdingId,
        walletId,
        label: row.name,
        contractAddress: row.contractAddress,
        hidden: true,
        hiddenValueUsd: row.lastValueUsd ?? row.manualValue ?? null,
        createdAt: now,
        updatedAt: now,
      })
      .onConflictDoUpdate({
        target: walletTokenRules.holdingId,
        set: {
          hidden: true,
          label: row.name,
          hiddenValueUsd: row.lastValueUsd ?? row.manualValue ?? null,
          updatedAt: now,
        },
      })
      .run();
    tx.delete(manualHoldings).where(eq(manualHoldings.id, holdingId)).run();

    const rest = tx
      .select({ lastValueUsd: manualHoldings.lastValueUsd })
      .from(manualHoldings)
      .where(eq(manualHoldings.walletId, walletId))
      .all();
    tx.update(wallets)
      .set({
        lastValueUsd: rest.reduce((s, r) => s + (r.lastValueUsd ?? 0), 0),
        lastTokenCount: rest.length,
        updatedAt: now,
      })
      .where(eq(wallets.id, walletId))
      .run();
  });
  revalidateAll();
}

/** Un-hide a token and re-sync its wallet so it comes straight back. */
export async function unhideWalletToken(holdingId: string): Promise<ConnectWalletResult> {
  const rule = db
    .select({ walletId: walletTokenRules.walletId })
    .from(walletTokenRules)
    .where(eq(walletTokenRules.holdingId, holdingId))
    .get();
  if (!rule) return { ok: false, error: "That token isn't hidden." };
  db.update(walletTokenRules)
    .set({ hidden: false, hiddenValueUsd: null, updatedAt: new Date() })
    .where(eq(walletTokenRules.holdingId, holdingId))
    .run();
  return resyncWallet(rule.walletId);
}

/**
 * Raise (or reset) a wallet's dust floor — the USD value a token must clear to be
 * imported at all. Re-syncs so the change takes effect immediately. Null restores
 * the built-in $1 default.
 */
export async function setWalletDustFloor(
  walletId: string,
  minValueUsd: number | null,
): Promise<ConnectWalletResult> {
  const floor = minValueUsd != null && Number.isFinite(minValueUsd) && minValueUsd > 0 ? minValueUsd : null;
  const w = db.select().from(wallets).where(eq(wallets.id, walletId)).get();
  if (!w) return { ok: false, error: "Wallet not found." };
  db.update(wallets).set({ minValueUsd: floor, updatedAt: new Date() }).where(eq(wallets.id, walletId)).run();
  return resyncWallet(walletId);
}

// ── Investment sectors ──────────────────────────────────────────────────────

/**
 * Assign (or clear) the sector for a holding. `sectorKey` is the symbol-scoped
 * key from `sectorKeyFor` — so setting "Technology" on one AAPL row tags every
 * AAPL position at once. An empty/whitespace sector clears the assignment.
 */
export async function setHoldingSector(sectorKey: string, sector: string) {
  const key = sectorKey.trim();
  if (!key) return;
  const name = sector.trim();
  if (!name) {
    db.delete(investmentSectors).where(eq(investmentSectors.sectorKey, key)).run();
  } else {
    db.insert(investmentSectors)
      .values({ sectorKey: key, sector: name })
      .onConflictDoUpdate({ target: investmentSectors.sectorKey, set: { sector: name } })
      .run();
  }
  revalidateAll();
}

// ── Allocation targets & asset-class / geography overrides ───────────────────

/**
 * Set a target allocation percentage. `targetKey` is namespaced by dimension
 * (`class:stocks` | `sector:Technology` | `ticker:NVDA` — see targetKeyFor).
 * The percent is clamped to 0–100; a non-positive value clears the target.
 */
export async function setAllocationTarget(targetKey: string, pct: number) {
  const key = targetKey.trim();
  if (!key) return;
  if (!Number.isFinite(pct) || pct <= 0) {
    return clearAllocationTarget(key);
  }
  const target = Math.min(100, pct);
  db.insert(allocationTargets)
    .values({ targetKey: key, target })
    .onConflictDoUpdate({ target: allocationTargets.targetKey, set: { target } })
    .run();
  revalidateAll();
}

/** Drop an allocation target so it no longer shows in the drift table. */
export async function clearAllocationTarget(targetKey: string) {
  const key = targetKey.trim();
  if (!key) return;
  db.delete(allocationTargets).where(eq(allocationTargets.targetKey, key)).run();
  revalidateAll();
}

/**
 * Override a position's asset class (keyed by sectorKey, like sectors, so it
 * spans every lot of a ticker). An empty value clears the override, reverting
 * to the auto-classification.
 */
export async function setAssetClass(sectorKey: string, assetClass: string) {
  const key = sectorKey.trim();
  if (!key) return;
  const cls = assetClass.trim().toLowerCase();
  if (!cls) {
    db.delete(investmentAssetClasses)
      .where(eq(investmentAssetClasses.sectorKey, key))
      .run();
  } else {
    db.insert(investmentAssetClasses)
      .values({ sectorKey: key, assetClass: cls })
      .onConflictDoUpdate({
        target: investmentAssetClasses.sectorKey,
        set: { assetClass: cls },
      })
      .run();
  }
  revalidateAll();
}

/**
 * Set (or clear) a position's geography/region (keyed by sectorKey). This is
 * the only source of the region-exposure breakdown; an empty value clears it.
 */
export async function setGeography(sectorKey: string, region: string) {
  const key = sectorKey.trim();
  if (!key) return;
  const name = region.trim();
  if (!name) {
    db.delete(investmentGeographies)
      .where(eq(investmentGeographies.sectorKey, key))
      .run();
  } else {
    db.insert(investmentGeographies)
      .values({ sectorKey: key, region: name })
      .onConflictDoUpdate({ target: investmentGeographies.sectorKey, set: { region: name } })
      .run();
  }
  revalidateAll();
}

// ── Plaid holding cost-basis overrides ───────────────────────────────────────

export type HoldingCostBasisInput = {
  /** Total dollars paid for the whole position. */
  totalCost?: number | null;
  /** Average cost per share (preferred — survives quantity changes). */
  unitCost?: number | null;
  /** Optional informational date, e.g. a brokerage transfer date (YYYY-MM-DD). */
  asOfDate?: string | null;
  note?: string | null;
};

/**
 * Set (or replace) a user cost-basis correction for a Plaid holding. Stored in
 * its own table so the next sync can't overwrite it. Passing neither figure
 * clears any existing override (falls back to the brokerage-reported basis).
 */
export async function setHoldingCostBasisOverride(
  holdingId: string,
  input: HoldingCostBasisInput,
) {
  const id = holdingId?.trim();
  if (!id) return;
  const totalCost = input.totalCost ?? null;
  const unitCost = input.unitCost ?? null;
  if (totalCost == null && unitCost == null) {
    return clearHoldingCostBasisOverride(id);
  }
  const asOfDate = input.asOfDate?.trim() || null;
  const note = input.note?.trim() || null;
  const now = new Date();
  db.insert(holdingCostBasisOverrides)
    .values({ holdingId: id, totalCost, unitCost, asOfDate, note, updatedAt: now })
    .onConflictDoUpdate({
      target: holdingCostBasisOverrides.holdingId,
      set: { totalCost, unitCost, asOfDate, note, updatedAt: now },
    })
    .run();
  revalidateAll();
}

/** Drop a cost-basis correction; the holding reverts to the brokerage figure. */
export async function clearHoldingCostBasisOverride(holdingId: string) {
  const id = holdingId?.trim();
  if (!id) return;
  db.delete(holdingCostBasisOverrides)
    .where(eq(holdingCostBasisOverrides.holdingId, id))
    .run();
  revalidateAll();
}

// ── Cost-basis method + spec-ID lot overrides (realized gains) ────────────────

const COST_BASIS_METHODS = new Set(["FIFO", "LIFO", "specid"]);

/**
 * Set the cost-basis matching method for a scope — `*` (global) or `sym:AAPL`
 * (per-ticker). An empty/invalid method clears the row, reverting the scope to
 * its next fallback (per-ticker → global → FIFO default).
 */
export async function setCostBasisMethod(scopeKey: string, method: string) {
  const key = scopeKey?.trim();
  if (!key) return;
  if (!COST_BASIS_METHODS.has(method)) {
    db.delete(costBasisMethod).where(eq(costBasisMethod.scopeKey, key)).run();
    revalidateAll();
    return;
  }
  db.insert(costBasisMethod)
    .values({ scopeKey: key, method })
    .onConflictDoUpdate({ target: costBasisMethod.scopeKey, set: { method } })
    .run();
  revalidateAll();
}

/** Pin `quantity` shares of a sell to a specific buy lot (spec-ID matching). */
export async function addTaxLotOverride(
  sellTxnId: string,
  buyTxnId: string,
  quantity: number,
) {
  const sell = sellTxnId?.trim();
  const buy = buyTxnId?.trim();
  if (!sell || !buy) return;
  if (!Number.isFinite(quantity) || quantity <= 0) return;
  db.insert(taxLotOverrides)
    .values({ id: `tlo_${crypto.randomUUID().slice(0, 8)}`, sellTxnId: sell, buyTxnId: buy, quantity })
    .run();
  revalidateAll();
}

/** Remove a spec-ID lot assignment; its shares revert to FIFO matching. */
export async function removeTaxLotOverride(id: string) {
  const key = id?.trim();
  if (!key) return;
  db.delete(taxLotOverrides).where(eq(taxLotOverrides.id, key)).run();
  revalidateAll();
}
