/**
 * Bank / card CSV import — any bank's "Download transactions (CSV)" file.
 *
 * There's no standard, so the flow is: read the table (finding the real header
 * row under any preamble), guess a column mapping and sign convention from the
 * headers and the data, let the user correct it on the column-matching screen,
 * then turn rows into neutral `ImportedTxn`s. Mappings the user confirms are
 * saved by header fingerprint (see profiles.ts) so the next file from the same
 * bank skips the matching step.
 *
 * No Node-only imports here: the column-matching screen runs rowAmount and the
 * guessers in the browser for its live preview.
 */
import Papa from "papaparse";
import {
  parseAmount,
  parseDateValue,
  detectDateOrder,
  detectDecimal,
  type DateOrder,
} from "@/lib/import/bank/values";
import {
  cents,
  collectCategories,
  type ImportDataset,
  type ImportedAccount,
  type ImportedTxn,
  type ImportWarning,
} from "@/lib/import/bank/types";

export type CsvTable = { headers: string[]; rows: Record<string, string>[]; headerless: boolean };

export type BankField =
  | "date"
  | "description"
  | "amount"
  | "debit"
  | "credit"
  | "direction"
  | "category"
  | "memo"
  | "account"
  | "status";

/**
 * How a CSV's columns become transactions.
 *  - amount alone: a signed column; `amountSign` says which sign is spending.
 *  - amount + direction: an unsigned amount with a Debit/Credit type column (Mint).
 *  - debit + credit: two unsigned columns (Capital One and many credit unions).
 */
export type BankCsvMapping = {
  columns: Partial<Record<BankField, string>>;
  amountSign: "negativeIsOutflow" | "positiveIsOutflow";
  dateOrder: DateOrder;
  decimal: "." | ",";
};

const HINTS = [
  "date",
  "description",
  "amount",
  "debit",
  "credit",
  "payee",
  "memo",
  "category",
  "balance",
  "transaction",
  "merchant",
  "withdrawal",
  "deposit",
  "details",
  "name",
  // A few common non-English headers (German, Dutch, French, Spanish).
  "datum",
  "buchung",
  "betrag",
  "verwendung",
  "bedrag",
  "omschrijving",
  "montant",
  "libell",
  "fecha",
  "importe",
  "concepto",
  "saldo",
];

function hintScore(cells: string[]): number {
  let n = 0;
  for (const c of cells) {
    const low = c.toLowerCase();
    if (HINTS.some((h) => low.includes(h))) n++;
  }
  return n;
}

function looksLikeData(cells: string[]): boolean {
  return cells.some((c) => parseDateValue(c) != null) && cells.some((c) => /\d/.test(c) && parseAmount(c) != null);
}

/**
 * Parse CSV/TSV text. Finds the header among the first ~20 rows (skipping bank
 * preambles like "Account: ****1234"), and handles header-less exports (Wells
 * Fargo) by naming columns "Column 1…N".
 */
export function readBankCsv(text: string): CsvTable {
  const clean = text.replace(/^﻿/, "");
  const raw = Papa.parse<string[]>(clean, { header: false, skipEmptyLines: "greedy" });
  const grid = (raw.data as string[][]).map((r) => r.map((c) => (c ?? "").trim()));
  if (grid.length === 0) return { headers: [], rows: [], headerless: false };

  let headerIdx = -1;
  let best = 0;
  for (let i = 0; i < Math.min(grid.length, 20); i++) {
    const s = hintScore(grid[i]);
    if (s > best && !looksLikeData(grid[i])) {
      best = s;
      headerIdx = i;
    }
  }

  let headers: string[];
  let body: string[][];
  let headerless = false;
  if (headerIdx >= 0 && best >= 2) {
    headers = dedupeHeaders(grid[headerIdx]);
    body = grid.slice(headerIdx + 1);
  } else {
    // No header row: the widest row sets the column count.
    const width = Math.max(...grid.map((r) => r.length));
    headers = Array.from({ length: width }, (_, i) => `Column ${i + 1}`);
    body = grid;
    headerless = true;
  }

  const rows: Record<string, string>[] = [];
  for (const r of body) {
    if (r.every((c) => c === "")) continue;
    const row: Record<string, string> = {};
    headers.forEach((h, i) => (row[h] = r[i] ?? ""));
    rows.push(row);
  }
  return { headers, rows, headerless };
}

function dedupeHeaders(cells: string[]): string[] {
  const seen = new Map<string, number>();
  return cells.map((c, i) => {
    const base = c || `Column ${i + 1}`;
    const n = seen.get(base) ?? 0;
    seen.set(base, n + 1);
    return n === 0 ? base : `${base} (${n + 1})`;
  });
}

// ── guessing ─────────────────────────────────────────────────────────────────

const PATTERNS: Record<BankField, RegExp[]> = {
  // Earlier patterns win; "posted"/"post date" lose to "transaction date".
  date: [
    /^(transaction |trans\.? )?date$/i,
    /^date/i,
    /transaction date/i,
    /posted|post date|posting date/i,
    /date/i,
    /^(buchungstag|datum|fecha)$/i,
    /buchung|datum|fecha|valuta/i,
  ],
  description: [
    /^(payee|merchant|description)$/i,
    /^name$/i,
    /^(transaction )?description/i,
    /payee|merchant/i,
    /^details$/i,
    /desc|narrative|particulars/i,
    /verwendungszweck|buchungstext|beschreibung|omschrijving|libell|concepto/i,
  ],
  amount: [/^amount$/i, /^(transaction )?amount/i, /amount/i, /^value$/i, /betrag|bedrag|montant|importe/i],
  debit: [/^(debit|withdrawal|outflow)s?( amount)?$/i, /debit|withdraw|outflow|money out|paid out/i],
  credit: [/^(credit|deposit|inflow)s?( amount)?$/i, /credit|deposit|inflow|money in|paid in/i],
  direction: [/^(transaction )?type$/i, /debit\s*\/\s*credit|dr\/cr|cr\/dr/i],
  category: [/^category$/i, /category/i],
  memo: [/^(memo|notes?)$/i, /memo|note/i, /original (description|statement)/i],
  account: [/^account( name)?$/i, /account name/i],
  status: [/^(status|cleared|pending)$/i],
};

/** Best-guess a column for each field from header names (no data). */
export function guessColumns(headers: string[]): Partial<Record<BankField, string>> {
  const used = new Set<string>();
  const out: Partial<Record<BankField, string>> = {};
  const order: BankField[] = ["date", "amount", "debit", "credit", "description", "category", "memo", "account", "direction", "status"];
  for (const f of order) {
    for (const re of PATTERNS[f]) {
      const hit = headers.find((h) => !used.has(h) && re.test(h.trim()));
      if (hit) {
        // "Credit Card" / "Card No." aren't credit columns; "Balance" never is an amount.
        if ((f === "credit" || f === "debit") && /card|balance|saldo/i.test(hit)) continue;
        if (f === "amount" && /balance|saldo/i.test(hit)) continue;
        out[f] = hit;
        used.add(hit);
        break;
      }
    }
  }
  // A signed amount column wins over debit/credit only when both don't exist.
  if (out.debit && out.credit && out.amount) delete out.amount;
  if (out.amount && (!out.debit || !out.credit)) {
    delete out.debit;
    delete out.credit;
  }
  // A "Type" column is only a direction when amounts are unsigned.
  if (out.direction && !out.amount) delete out.direction;
  return out;
}

/** Guess columns for a header-less file from the data itself. */
function guessHeaderless(headers: string[], rows: Record<string, string>[]): Partial<Record<BankField, string>> {
  const sample = rows.slice(0, 25);
  const share = (h: string, test: (v: string) => boolean) =>
    sample.filter((r) => r[h] && test(r[h])).length / Math.max(1, sample.length);
  const out: Partial<Record<BankField, string>> = {};
  out.date = headers.find((h) => share(h, (v) => parseDateValue(v) != null) > 0.8);
  out.amount = headers.find(
    (h) => h !== out.date && share(h, (v) => /^[\s\-+($]*[\d,]+(\.\d{1,2})?\)?$/.test(v)) > 0.8,
  );
  // Description: the column with the longest average text.
  let bestLen = 0;
  for (const h of headers) {
    if (h === out.date || h === out.amount) continue;
    const avg = sample.reduce((n, r) => n + (r[h]?.length ?? 0), 0) / Math.max(1, sample.length);
    if (avg > bestLen && share(h, (v) => /[A-Za-z]/.test(v)) > 0.5) {
      bestLen = avg;
      out.description = h;
    }
  }
  return out;
}

const INFLOW_WORDS = /\b(payment (thank you|received)|thank you|autopay payment|deposit|payroll|direct dep|refund|interest paid|transfer from|zelle from|salary|reversal|cashback|credit)\b/i;

/**
 * Infer which sign means spending. Strongest evidence is rows that are almost
 * always inflows (card payments, payroll, refunds): their sign is the inflow
 * sign. Failing that, most rows in a bank or card export are spending.
 */
export function guessAmountSign(
  rows: Record<string, string>[],
  amountCol: string,
  descCol: string | undefined,
  decimal: "." | ",",
): BankCsvMapping["amountSign"] {
  let inflowNeg = 0;
  let inflowPos = 0;
  let neg = 0;
  let pos = 0;
  for (const r of rows) {
    const v = parseAmount(r[amountCol], decimal);
    if (v == null || v === 0) continue;
    if (v < 0) neg++;
    else pos++;
    if (descCol && INFLOW_WORDS.test(r[descCol] ?? "")) {
      if (v < 0) inflowNeg++;
      else inflowPos++;
    }
  }
  if (inflowNeg + inflowPos >= 1 && inflowNeg !== inflowPos) {
    return inflowNeg > inflowPos ? "positiveIsOutflow" : "negativeIsOutflow";
  }
  return pos > neg ? "positiveIsOutflow" : "negativeIsOutflow";
}

export type MappingGuess = {
  mapping: BankCsvMapping;
  /** True when we're unsure and the user should look at the matching screen. */
  confident: boolean;
  dateAmbiguous: boolean;
};

/** Guess a full mapping (columns, sign, date order, decimal mark) for a table. */
export function guessBankMapping(table: CsvTable): MappingGuess {
  const columns = table.headerless ? guessHeaderless(table.headers, table.rows) : guessColumns(table.headers);
  const sample = table.rows.slice(0, 200);
  const { order, ambiguous } = detectDateOrder(sample.map((r) => (columns.date ? r[columns.date] : null)));
  const amountSamples = sample.flatMap((r) =>
    [columns.amount, columns.debit, columns.credit].filter(Boolean).map((c) => r[c!]),
  );
  const decimal = detectDecimal(amountSamples);
  // A Debit/Credit type column only decides direction for unsigned amounts.
  if (columns.direction && columns.amount) {
    const signed = sample.some((r) => (parseAmount(r[columns.amount!], decimal) ?? 0) < 0);
    if (signed) delete columns.direction;
  }
  const amountSign =
    columns.amount && !columns.direction
      ? guessAmountSign(sample, columns.amount, columns.description, decimal)
      : "negativeIsOutflow";
  const hasAmount = Boolean(columns.amount || (columns.debit && columns.credit));
  return {
    mapping: { columns, amountSign, dateOrder: order, decimal },
    confident: Boolean(columns.date && columns.description && hasAmount && !table.headerless),
    dateAmbiguous: ambiguous,
  };
}

// ── transform ────────────────────────────────────────────────────────────────

// Only unambiguous direction words: "Payment" on a card statement is money IN
// to the card, so words like that are left to the amount's own sign.
const OUT_WORDS = /^(debit|dr|withdrawal|outflow)\b/i;
const IN_WORDS = /^(credit|cr|deposit|inflow)\b/i;

/** Resolve one row's amount in Plaid sign (+ outflow). Null when unreadable. */
export function rowAmount(row: Record<string, string>, m: BankCsvMapping): number | null {
  const c = m.columns;
  if (c.debit && c.credit && !c.amount) {
    const d = parseAmount(row[c.debit], m.decimal);
    const cr = parseAmount(row[c.credit], m.decimal);
    if ((d == null || d === 0) && (cr == null || cr === 0)) return d === 0 || cr === 0 ? 0 : null;
    return Math.abs(d ?? 0) - Math.abs(cr ?? 0);
  }
  if (!c.amount) return null;
  const v = parseAmount(row[c.amount], m.decimal);
  if (v == null) return null;
  if (c.direction) {
    const dir = (row[c.direction] ?? "").trim();
    if (OUT_WORDS.test(dir)) return Math.abs(v);
    if (IN_WORDS.test(dir)) return -Math.abs(v);
  }
  return m.amountSign === "negativeIsOutflow" ? -v : v;
}

const FILE_ACCOUNT = "__file__";

/**
 * Turn mapped rows into a dataset. Each distinct value of the account column (if
 * mapped) becomes its own account; otherwise the whole file is one account.
 */
export function bankCsvToDataset(
  table: CsvTable,
  mapping: BankCsvMapping,
  meta: { label: string; fileHash: string | null },
): ImportDataset {
  const c = mapping.columns;
  const txns: ImportedTxn[] = [];
  const accountNames = new Map<string, string>();
  let skipped = 0;

  for (const row of table.rows) {
    const date = parseDateValue(c.date ? row[c.date] : null, mapping.dateOrder);
    const amount = rowAmount(row, mapping);
    const name = (c.description ? row[c.description] : "")?.trim() ?? "";
    if (!date || amount == null || (!name && amount === 0)) {
      skipped++;
      continue;
    }
    const accountLabel = c.account ? (row[c.account] ?? "").trim() || "Imported account" : null;
    const accountKey = accountLabel ?? FILE_ACCOUNT;
    if (accountLabel) accountNames.set(accountKey, accountLabel);
    const status = c.status ? (row[c.status] ?? "").toLowerCase() : "";
    txns.push({
      externalId: null,
      accountKey,
      date,
      amount: cents(amount),
      name: name || "(no description)",
      memo: c.memo ? row[c.memo]?.trim() || null : null,
      category: c.category ? row[c.category]?.trim() || null : null,
      transferAccountKey: null,
      transferExternalId: null,
      pending: /pending|uncleared/.test(status),
      splits: [],
    });
  }

  const accounts: ImportedAccount[] = c.account
    ? [...accountNames].map(([key, name]) => blankAccount(key, name))
    : [blankAccount(FILE_ACCOUNT, meta.label.replace(/\.(csv|tsv|txt)$/i, ""))];

  const warnings: ImportWarning[] = [];
  if (skipped > 0) {
    warnings.push({
      level: "info",
      message: `${skipped} row(s) had no readable date or amount (headers, totals or blank lines) and were skipped.`,
    });
  }
  return {
    source: "bank_csv",
    label: meta.label,
    accounts,
    transactions: txns,
    categories: collectCategories(txns),
    warnings,
    fileHash: meta.fileHash,
  };
}

function blankAccount(key: string, name: string): ImportedAccount {
  const type = /credit|card|visa|mastercard|amex/i.test(name) ? "credit" : "depository";
  return {
    key,
    name,
    type,
    subtype: type === "credit" ? "credit card" : null,
    balance: null,
    closed: false,
    isoCurrencyCode: null,
    mask: null,
  };
}

/** Whether a mapping has the minimum columns to produce transactions. */
export function mappingIsUsable(m: BankCsvMapping): boolean {
  const c = m.columns;
  return Boolean(c.date && c.description && (c.amount || (c.debit && c.credit)));
}
