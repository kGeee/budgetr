/**
 * Shared shapes for bank-transaction import (CSV, OFX/QFX, YNAB, Actual Budget).
 *
 * Every source parser produces one neutral `ImportDataset`; nothing here knows
 * about the database. The commit step (commit.ts) maps a dataset onto budgetr
 * accounts/categories using the user's choices from the review screen.
 *
 * Sign convention matches `transactions.amount` (Plaid's): POSITIVE = money
 * leaving the account (spending), NEGATIVE = money coming in. Parsers convert
 * from their source's convention exactly once, at the edge.
 */

export type ImportSource = "bank_csv" | "bank_ofx" | "ynab_csv" | "ynab_api" | "actual";

/** budgetr account types an imported account can become. */
export type BankAccountType = "depository" | "credit" | "loan" | "investment" | "other";

export type ImportedAccount = {
  /** Source-local key (YNAB/Actual id, OFX ACCTID, or the CSV's account label). */
  key: string;
  name: string;
  type: BankAccountType;
  subtype: string | null;
  /** Current balance in the source's own sign (assets +, debts as a positive owed amount). */
  balance: number | null;
  closed: boolean;
  isoCurrencyCode: string | null;
  /** Last 4 of the account number when the source has it (OFX). */
  mask: string | null;
};

export type ImportedSplit = {
  amount: number; // Plaid sign, same as the parent
  category: string | null; // source category label
  memo: string | null;
};

export type ImportedTxn = {
  /** Source-stable id when the source has one (YNAB/Actual id, OFX FITID). */
  externalId: string | null;
  accountKey: string;
  date: string; // YYYY-MM-DD
  amount: number; // Plaid sign: + outflow, − inflow
  name: string; // payee / description as shown in the source
  memo: string | null;
  /** Source category label, e.g. "Bills: Rent" (YNAB) or "Groceries". */
  category: string | null;
  /** Source account key on the other side when the source marks it a transfer. */
  transferAccountKey: string | null;
  /** The other side's externalId, when the source links both halves. */
  transferExternalId: string | null;
  pending: boolean;
  splits: ImportedSplit[];
};

export type ImportWarning = { level: "warn" | "info"; message: string };

export type ImportDataset = {
  source: ImportSource;
  /** Display label for the history list: file name, plan name, etc. */
  label: string;
  accounts: ImportedAccount[];
  transactions: ImportedTxn[];
  /** Every distinct source category label seen (including split categories). */
  categories: string[];
  warnings: ImportWarning[];
  /** sha256 of the raw input, when there was a file. */
  fileHash: string | null;
};

/** Distinct, sorted category labels across transactions and their splits. */
export function collectCategories(txns: ImportedTxn[]): string[] {
  const set = new Set<string>();
  for (const t of txns) {
    if (t.category) set.add(t.category);
    for (const s of t.splits) if (s.category) set.add(s.category);
  }
  return [...set].sort((a, b) => a.localeCompare(b));
}

export function dateRange(txns: ImportedTxn[]): { start: string | null; end: string | null } {
  let start: string | null = null;
  let end: string | null = null;
  for (const t of txns) {
    if (!start || t.date < start) start = t.date;
    if (!end || t.date > end) end = t.date;
  }
  return { start, end };
}

/** Round to cents so float noise from milliunits/parsing never leaks into the DB. */
export function cents(n: number): number {
  return Math.round(n * 100) / 100;
}
