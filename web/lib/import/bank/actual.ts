/**
 * Actual Budget import from its export zip (Settings → Export data). The zip
 * holds `db.sqlite` (the whole budget) and `metadata.json` (its name), possibly
 * under a folder. We open the SQLite file read-only in memory and read the
 * tables Actual itself reads (see Actual's loot-core migrations):
 *
 *   transactions  amount in integer cents, POSITIVE = inflow; date YYYYMMDD int;
 *                 category → category_mapping.transferId; description (payee id)
 *                 → payee_mapping.targetId → payees.name; split parents have
 *                 isParent=1 and children isChild=1 with parent_id.
 *   payees        transfer_acct set on transfer payees.
 *   accounts / categories / category_groups, each with a tombstone flag.
 *
 * Mapping tables can lag the rows, so every join falls back to the raw id.
 */
import Database from "better-sqlite3";
import { isZip, readZip } from "@/lib/import/bank/zip";
import {
  cents,
  collectCategories,
  type BankAccountType,
  type ImportDataset,
  type ImportedAccount,
  type ImportedTxn,
  type ImportWarning,
} from "@/lib/import/bank/types";

/** Pull db.sqlite (+ the budget name) out of an Actual export zip. */
export function unpackActualExport(buf: Buffer): { db: Buffer; budgetName: string | null } {
  if (!isZip(buf)) {
    // A bare db.sqlite is fine too.
    if (buf.subarray(0, 16).toString("latin1").startsWith("SQLite format 3")) return { db: buf, budgetName: null };
    throw new Error("That isn't an Actual Budget export. In Actual, use Settings → Export data, then choose the zip.");
  }
  const entries = readZip(buf, (n) => /(^|\/)(db\.sqlite|metadata\.json)$/.test(n));
  const db = entries.find((e) => /(^|\/)db\.sqlite$/.test(e.name));
  if (!db) throw new Error("This zip has no db.sqlite inside, so it isn't an Actual Budget export.");
  let budgetName: string | null = null;
  const meta = entries.find((e) => /(^|\/)metadata\.json$/.test(e.name));
  if (meta) {
    try {
      const j = JSON.parse(meta.data.toString("utf8")) as { budgetName?: string };
      budgetName = j.budgetName ?? null;
    } catch {
      /* name is cosmetic */
    }
  }
  return { db: db.data, budgetName };
}

function columns(sql: Database.Database, table: string): Set<string> {
  const rows = sql.prepare(`PRAGMA table_info(${table})`).all() as { name: string }[];
  return new Set(rows.map((r) => r.name));
}

function hasTable(sql: Database.Database, table: string): boolean {
  return Boolean(sql.prepare("SELECT 1 FROM sqlite_master WHERE type IN ('table','view') AND name = ?").get(table));
}

function actualDate(n: number | string | null): string | null {
  const s = String(n ?? "");
  const m = /^(\d{4})(\d{2})(\d{2})$/.exec(s);
  return m ? `${m[1]}-${m[2]}-${m[3]}` : null;
}

function guessType(name: string, offbudget: boolean, balance: number): BankAccountType {
  if (/visa|master|amex|express|discover|credit|card|sapphire|freedom/i.test(name)) return "credit";
  if (/mortgage|loan|student|auto|car note/i.test(name)) return "loan";
  // Tracking-only brokerage accounts carry cash movements, not holdings, so they
  // come in as "other" rather than as budgetr investment accounts.
  if (/brokerage|401k|ira|roth|invest|hsa|retire/i.test(name)) return "other";
  if (offbudget && balance < 0) return "loan";
  return balance < 0 ? "credit" : "depository";
}

type TxRow = {
  id: string;
  isParent: number | null;
  isChild: number | null;
  parent_id: string | null;
  acct: string;
  category: string | null;
  amount: number | null;
  payee: string | null;
  notes: string | null;
  date: number | null;
  starting_balance_flag: number | null;
  transferred_id: string | null;
};

/** Read an Actual export (zip or bare db.sqlite) into a dataset. */
export function parseActualExport(buf: Buffer, meta: { label: string; fileHash: string | null }): ImportDataset {
  const { db: dbBuf, budgetName } = unpackActualExport(buf);
  const sql = new Database(dbBuf, { readonly: true });
  try {
    return readActual(sql, budgetName ?? meta.label.replace(/\.(zip|sqlite)$/i, ""), meta.fileHash);
  } finally {
    sql.close();
  }
}

/** Read from an open Actual database (exported for tests). */
export function readActual(sql: Database.Database, label: string, fileHash: string | null): ImportDataset {
  if (!hasTable(sql, "transactions") || !hasTable(sql, "accounts")) {
    throw new Error("This database doesn't look like an Actual Budget file.");
  }
  const tCols = columns(sql, "transactions");
  const has = (c: string) => tCols.has(c);
  const parentExpr = has("parent_id") ? "t.parent_id" : "CASE WHEN t.isChild = 1 THEN substr(t.id, 1, instr(t.id, '/') - 1) END";
  const catJoin = hasTable(sql, "category_mapping") ? "LEFT JOIN category_mapping cm ON cm.id = t.category" : "";
  const catExpr = catJoin ? "COALESCE(cm.transferId, t.category)" : "t.category";
  const payJoin = hasTable(sql, "payee_mapping") ? "LEFT JOIN payee_mapping pm ON pm.id = t.description" : "";
  const payExpr = payJoin ? "COALESCE(pm.targetId, t.description)" : "t.description";

  const txRows = sql
    .prepare(
      `SELECT t.id, t.isParent, t.isChild, ${parentExpr} AS parent_id, t.acct, ${catExpr} AS category,
              t.amount, ${payExpr} AS payee, t.notes, t.date,
              ${has("starting_balance_flag") ? "t.starting_balance_flag" : "0"} AS starting_balance_flag,
              ${has("transferred_id") ? "t.transferred_id" : "NULL"} AS transferred_id
         FROM transactions t ${catJoin} ${payJoin}
        WHERE IFNULL(t.tombstone, 0) = 0 AND t.date IS NOT NULL AND t.acct IS NOT NULL`,
    )
    .all() as TxRow[];

  // Payees (name + transfer account).
  const payees = new Map<string, { name: string; transferAcct: string | null }>();
  if (hasTable(sql, "payees")) {
    const pCols = columns(sql, "payees");
    for (const p of sql
      .prepare(`SELECT id, name, ${pCols.has("transfer_acct") ? "transfer_acct" : "NULL"} AS transfer_acct FROM payees`)
      .all() as { id: string; name: string | null; transfer_acct: string | null }[]) {
      payees.set(p.id, { name: p.name ?? "", transferAcct: p.transfer_acct });
    }
  }

  // Categories as "Group: Name".
  const cats = new Map<string, string>();
  if (hasTable(sql, "categories")) {
    const groupJoin = hasTable(sql, "category_groups") ? "LEFT JOIN category_groups g ON g.id = c.cat_group" : "";
    for (const c of sql
      .prepare(
        `SELECT c.id, c.name, ${groupJoin ? "g.name" : "NULL"} AS grp FROM categories c ${groupJoin}
          WHERE IFNULL(c.tombstone, 0) = 0`,
      )
      .all() as { id: string; name: string; grp: string | null }[]) {
      cats.set(c.id, c.grp ? `${c.grp}: ${c.name}` : c.name);
    }
  }

  const aCols = columns(sql, "accounts");
  const acctRows = sql
    .prepare(
      `SELECT id, name, ${aCols.has("offbudget") ? "offbudget" : "0"} AS offbudget,
              ${aCols.has("closed") ? "closed" : "0"} AS closed
         FROM accounts WHERE IFNULL(tombstone, 0) = 0`,
    )
    .all() as { id: string; name: string; offbudget: number; closed: number }[];
  const live = new Set(acctRows.map((a) => a.id));

  // Children whose parent was deleted are deleted too (Actual's own view does this).
  const parentIds = new Set(txRows.filter((t) => t.isParent).map((t) => t.id));
  const children = new Map<string, TxRow[]>();
  for (const t of txRows) {
    if (t.isChild && t.parent_id) {
      if (!parentIds.has(t.parent_id)) continue;
      const list = children.get(t.parent_id) ?? children.set(t.parent_id, []).get(t.parent_id)!;
      list.push(t);
    }
  }

  const balance = new Map<string, number>(); // cents, Actual sign (+ inflow)
  const txns: ImportedTxn[] = [];
  let startingBalances = 0;

  for (const t of txRows) {
    if (t.isChild || !live.has(t.acct)) continue;
    const date = actualDate(t.date);
    if (!date) continue;
    const amountCents = t.amount ?? 0;
    balance.set(t.acct, (balance.get(t.acct) ?? 0) + amountCents);
    if (t.starting_balance_flag) {
      startingBalances++;
      continue;
    }
    const payee = t.payee ? payees.get(t.payee) : undefined;
    const transferAcct = payee?.transferAcct ?? null;
    const kids = t.isParent ? (children.get(t.id) ?? []) : [];
    txns.push({
      externalId: t.id,
      accountKey: t.acct,
      date,
      amount: cents(-amountCents / 100),
      name: payee?.name?.trim() || (transferAcct ? "Transfer" : "(no payee)"),
      memo: t.notes?.trim() || null,
      category: transferAcct || kids.length > 0 ? null : t.category ? (cats.get(t.category) ?? null) : null,
      transferAccountKey: transferAcct,
      transferExternalId: transferAcct ? t.transferred_id : null,
      pending: false,
      splits: kids.map((k) => ({
        amount: cents(-(k.amount ?? 0) / 100),
        category: k.category ? (cats.get(k.category) ?? null) : null,
        memo: k.notes?.trim() || null,
      })),
    });
  }

  const accounts: ImportedAccount[] = acctRows.map((a) => {
    const bal = (balance.get(a.id) ?? 0) / 100;
    const type = guessType(a.name, Boolean(a.offbudget), bal);
    return {
      key: a.id,
      name: a.name,
      type,
      subtype: type === "credit" ? "credit card" : null,
      balance: cents(type === "credit" || type === "loan" ? -bal : bal),
      closed: Boolean(a.closed),
      isoCurrencyCode: null,
      mask: null,
    };
  });

  const warnings: ImportWarning[] = [];
  if (startingBalances > 0) {
    warnings.push({
      level: "info",
      message: `${startingBalances} starting-balance entr${startingBalances === 1 ? "y was" : "ies were"} left out so they don't count as income. Account balances still include them.`,
    });
  }
  return {
    source: "actual",
    label,
    accounts,
    transactions: txns,
    categories: collectCategories(txns),
    warnings,
    fileHash,
  };
}
