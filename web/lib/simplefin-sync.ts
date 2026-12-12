/**
 * SimpleFIN sync — the DB half of SimpleFIN bank sync (protocol in
 * lib/integrations/simplefin.ts).
 *
 * A SimpleFIN connection is stored exactly like a Plaid link so the rest of the
 * app (accounts, net worth, connection health, disconnect, auto-sync) treats it
 * as one more institution:
 *
 *   - one `items` row per Access URL, `source = 'simplefin'`, with the Access URL
 *     AES-GCM encrypted in `access_token` (the same helper that encrypts Plaid
 *     access tokens and keys — lib/crypto.ts, APP_ENCRYPTION_KEY);
 *   - `transactions_cursor` holds the unix-seconds time of the last successful
 *     fetch, which drives the next window (minus a 5-day overlap) and the
 *     once-an-hour throttle;
 *   - accounts and transactions are written with the same Plaid conventions
 *     (liability balances positive, spending positive) and the same upsert-by-id
 *     `set:` clauses, so user overlays (excluded, reviewed, category, notes)
 *     survive every re-sync and overlapping windows can't duplicate rows.
 */

import { db } from "@/db";
import { accounts, balanceSnapshots, items, transactions } from "@/db/schema";
import { encrypt, decrypt } from "@/lib/crypto";
import { applyTagRules } from "@/lib/tag-rules";
import { signedBalance } from "@/lib/utils";
import { and, eq, gte, inArray, sql } from "drizzle-orm";
import type { Item } from "@/db/schema";
import {
  SimplefinError,
  accountRowId,
  claimAccessUrl,
  connectionLabel,
  currencyCode,
  epochToDate,
  errorMessages,
  fetchAccountSet,
  fetchDue,
  inferAccountType,
  mapTransaction,
  simplefinItemId,
  storedBalance,
  syncWindow,
  toNumber,
} from "@/lib/integrations/simplefin";

export const SIMPLEFIN_SOURCE = "simplefin";

/** Prefix marking `items.error` as SimpleFIN's own words (shown verbatim). */
export const SIMPLEFIN_MESSAGE_PREFIX = "simplefin:";

type FetchLike = (input: string, init?: RequestInit) => Promise<Response>;

export type SimplefinSyncResult = {
  /** Display label for the connection (its banks), after this sync. */
  institution: string;
  /** Accounts SimpleFIN returned. */
  accounts: number;
  added: number;
  modified: number;
  removed: number;
  /** Errors SimpleFIN asked to be shown to the user (errlist). */
  warnings: string[];
  /** True when the sync was skipped because the last fetch was too recent. */
  skipped?: boolean;
};

function nowSeconds(): number {
  return Math.floor(Date.now() / 1000);
}

/**
 * Fetch one SimpleFIN connection and write what it returns. Throttled: if this
 * connection was fetched less than an hour ago it does nothing (pass
 * `force` only for the very first fetch right after connecting).
 */
export async function syncSimplefinItem(
  item: Item,
  opts: { force?: boolean; now?: number; fetchImpl?: FetchLike } = {},
): Promise<SimplefinSyncResult> {
  const now = opts.now ?? nowSeconds();
  const last = item.transactionsCursor ? Number(item.transactionsCursor) : null;
  if (!opts.force && !fetchDue(last, now)) {
    return {
      institution: item.institutionName ?? "SimpleFIN",
      accounts: 0,
      added: 0,
      modified: 0,
      removed: 0,
      warnings: [],
      skipped: true,
    };
  }

  const accessUrl = decrypt(item.accessToken);
  const window = syncWindow(last, now);
  const set = await fetchAccountSet(accessUrl, window, opts.fetchImpl);
  const warnings = errorMessages(set);

  const { movedFrom, ...counts } = writeAccountSet(item.id, set, window.start, now);
  const institution = connectionLabel(set);

  db.update(items)
    .set({
      institutionName: institution,
      transactionsCursor: String(now),
      // SimpleFIN asks that its errors always reach the user; keep the data we
      // did get, but flag the connection so the Accounts page says why.
      status: warnings.length > 0 ? "error" : "active",
      error: warnings.length > 0 ? `${SIMPLEFIN_MESSAGE_PREFIX}${warnings.join(" · ")}` : null,
      updatedAt: new Date(now * 1000),
    })
    .where(eq(items.id, item.id))
    .run();
  removeEmptiedSimplefinItems(movedFrom, item.id);

  return { institution, accounts: set.accounts.length, ...counts, warnings };
}

/** Write one /accounts response. Returns transaction counts. Exported for tests. */
export function writeAccountSet(
  itemId: string,
  set: Awaited<ReturnType<typeof fetchAccountSet>>,
  windowStart: number,
  now: number,
): { added: number; modified: number; removed: number; movedFrom: string[] } {
  const updatedAt = new Date(now * 1000);
  const today = epochToDate(now);
  const startDate = epochToDate(windowStart);
  let added = 0;
  let modified = 0;
  let removed = 0;
  const touched: string[] = [];
  const movedFrom = new Set<string>();

  db.transaction((tx) => {
    for (const a of set.accounts) {
      if (!a?.id) continue;
      const id = accountRowId(a.id);
      const balance = toNumber(a.balance);
      const { type, subtype } = inferAccountType(a.name ?? "", balance, (a.holdings?.length ?? 0) > 0);
      const existing = tx
        .select({ itemId: accounts.itemId, type: accounts.type, subtype: accounts.subtype })
        .from(accounts)
        .where(eq(accounts.id, id))
        .get();
      // Keep the type the account already has: a guess is only for new rows,
      // and a later edit to the account's name must not reshuffle net worth.
      const finalType = existing?.type ?? type;
      const finalSubtype = existing ? existing.subtype : subtype;
      if (existing && existing.itemId !== itemId) movedFrom.add(existing.itemId);

      const row = {
        id,
        itemId,
        source: SIMPLEFIN_SOURCE,
        name: (a.name ?? "").trim() || "Account",
        officialName: null,
        mask: null,
        type: finalType,
        subtype: finalSubtype,
        currentBalance: storedBalance(finalType, balance),
        availableBalance: storedBalance(finalType, toNumber(a["available-balance"])),
        isoCurrencyCode: currencyCode(a.currency),
        updatedAt,
      };
      tx.insert(accounts)
        .values(row)
        .onConflictDoUpdate({
          target: accounts.id,
          set: {
            // itemId moves the account to the newest connection when the same
            // bank is reconnected with a fresh setup token.
            itemId: row.itemId,
            name: row.name,
            currentBalance: row.currentBalance,
            availableBalance: row.availableBalance,
            isoCurrencyCode: row.isoCurrencyCode,
            updatedAt: row.updatedAt,
          },
        })
        .run();

      const snap = signedBalance(finalType, row.currentBalance);
      tx.insert(balanceSnapshots)
        .values({ accountId: id, date: today, balance: snap, type: finalType, isoCurrencyCode: row.isoCurrencyCode })
        .onConflictDoUpdate({
          target: [balanceSnapshots.accountId, balanceSnapshots.date],
          set: { balance: snap, type: finalType },
        })
        .run();

      const mapped = (a.transactions ?? [])
        .map((t) => mapTransaction(a, t, now))
        .filter((t): t is NonNullable<typeof t> => t !== null);
      const ids = mapped.map((t) => t.id);
      const known = new Set(
        ids.length === 0
          ? []
          : tx.select({ id: transactions.id }).from(transactions).where(inArray(transactions.id, ids)).all().map((r) => r.id),
      );

      for (const t of mapped) {
        if (known.has(t.id)) modified++;
        else added++;
        touched.push(t.id);
        tx.insert(transactions)
          .values({ ...t, category: null, categoryDetailed: null, paymentChannel: null })
          .onConflictDoUpdate({
            target: transactions.id,
            set: {
              amount: t.amount,
              isoCurrencyCode: t.isoCurrencyCode,
              date: t.date,
              name: t.name,
              merchantName: t.merchantName,
              pending: t.pending,
            },
          })
          .run();
      }

      // A pending charge usually comes back under a new id once it posts. Any
      // pending row inside this window that the server no longer lists has
      // either posted (and is in `mapped` under its new id) or dropped off, so
      // it goes — otherwise every card swipe would count twice.
      const present = new Set(ids);
      const stalePending = tx
        .select({ id: transactions.id })
        .from(transactions)
        .where(
          and(
            eq(transactions.accountId, id),
            eq(transactions.pending, true),
            gte(transactions.date, startDate),
          ),
        )
        .all()
        .filter((r) => !present.has(r.id));
      for (const r of stalePending) {
        tx.delete(transactions).where(eq(transactions.id, r.id)).run();
        removed++;
      }
    }
  });

  if (touched.length > 0) applyTagRules(touched);
  return { added, modified, removed, movedFrom: [...movedFrom] };
}

export type ConnectSimplefinResult = {
  itemId: string;
  institution: string;
  accounts: number;
  added: number;
  warnings: string[];
  /** Set when the code was claimed but the first fetch failed; a later Sync retries. */
  syncError?: string;
};

/**
 * Claim a setup token, store the Access URL encrypted, and pull the first 90
 * days. The token is single-use, so the item is saved BEFORE the first fetch:
 * if that fetch fails, the connection still exists and the next Sync retries
 * instead of the user needing a new token.
 */
export async function connectSimplefin(
  setupToken: string,
  opts: { now?: number; fetchImpl?: FetchLike; onClaimed?: () => void } = {},
): Promise<ConnectSimplefinResult> {
  const accessUrl = await claimAccessUrl(setupToken, opts.fetchImpl);
  try {
    opts.onClaimed?.();
  } catch (err) {
    // The token is spent now; losing the Access URL over a side step would
    // force the user to make a new one. Note it and carry on.
    console.warn("[simplefin] post-claim step failed:", (err as Error).message);
  }
  const itemId = simplefinItemId(accessUrl);
  const now = opts.now ?? nowSeconds();
  const at = new Date(now * 1000);

  db.insert(items)
    .values({
      id: itemId,
      accessToken: encrypt(accessUrl),
      plaidEnv: null,
      institutionId: "simplefin",
      institutionName: "SimpleFIN",
      transactionsCursor: null,
      status: "active",
      source: SIMPLEFIN_SOURCE,
      createdAt: at,
      updatedAt: at,
    })
    .onConflictDoUpdate({
      target: items.id,
      set: { accessToken: encrypt(accessUrl), status: "active", error: null, updatedAt: at },
    })
    .run();

  const item = db.select().from(items).where(eq(items.id, itemId)).get()!;
  try {
    const r = await syncSimplefinItem(item, { force: true, now, fetchImpl: opts.fetchImpl });
    return { itemId, institution: r.institution, accounts: r.accounts, added: r.added, warnings: r.warnings };
  } catch (err) {
    db.update(items)
      .set({ status: "error", error: simplefinErrorCode(err), updatedAt: at })
      .where(eq(items.id, itemId))
      .run();
    return {
      itemId,
      institution: "SimpleFIN",
      accounts: 0,
      added: 0,
      warnings: [],
      syncError: err instanceof Error ? err.message : String(err),
    };
  }
}

/** What to store in `items.error` for a failed SimpleFIN sync: the stable code
 * when the server gave one (connection-health explains it), else the message. */
export function simplefinErrorCode(err: unknown): string {
  if (err instanceof SimplefinError) return err.code;
  return `${SIMPLEFIN_MESSAGE_PREFIX}${err instanceof Error ? err.message : String(err)}`;
}

/**
 * Reconnecting a bank with a fresh setup token moves its accounts onto the new
 * connection (account ids are stable). An older SimpleFIN connection left with
 * no accounts at all is the stale half of that reconnect — remove it so the
 * Accounts page doesn't show a dead link beside the live one.
 */
function removeEmptiedSimplefinItems(candidateIds: string[], keep: string): void {
  for (const id of candidateIds) {
    if (id === keep) continue;
    const item = db.select().from(items).where(eq(items.id, id)).get();
    if (!item || item.source !== SIMPLEFIN_SOURCE) continue;
    const left = db
      .select({ n: sql<number>`count(*)` })
      .from(accounts)
      .where(eq(accounts.itemId, id))
      .get();
    if (Number(left?.n ?? 0) === 0) db.delete(items).where(eq(items.id, id)).run();
  }
}
