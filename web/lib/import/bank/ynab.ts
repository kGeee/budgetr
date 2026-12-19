/**
 * YNAB import, two ways:
 *
 *  1. The register file from YNAB's web app (profile menu → Export Plan). YNAB
 *     writes it as CSV, or TSV for comma-decimal currencies, sometimes inside a
 *     zip next to the plan file. Columns: Account, Flag, Date, Payee,
 *     Category Group/Category, Category Group, Category, Memo, Outflow, Inflow,
 *     Cleared. Split lines carry a "Split (1/3)" memo prefix.
 *
 *  2. YNAB's public API (api.ynab.com/v1) with a personal access token the user
 *     creates under Account Settings → Developer Settings. The token is used for
 *     the fetch and never stored. Amounts are milliunits, negative = outflow.
 *     The transactions endpoint returns only the last year unless since_date is
 *     passed, so we always pass one.
 */
import { readBankCsv } from "@/lib/import/bank/bank-csv";
import { parseAmount, parseDateValue, detectDateOrder, detectDecimal } from "@/lib/import/bank/values";
import {
  cents,
  collectCategories,
  type BankAccountType,
  type ImportDataset,
  type ImportedAccount,
  type ImportedTxn,
  type ImportWarning,
} from "@/lib/import/bank/types";

// ── register file ────────────────────────────────────────────────────────────

const REQUIRED = ["account", "date", "payee", "outflow", "inflow"];

/** True when a CSV header row is a YNAB register export. */
export function isYnabRegister(headers: string[]): boolean {
  const low = headers.map((h) => h.trim().toLowerCase());
  return REQUIRED.every((r) => low.includes(r));
}

const SPLIT_RE = /^Split \((\d+)\/(\d+)\)\s*/i;
const TRANSFER_RE = /^Transfer\s*:\s*(.+)$/i;
const STARTING_BALANCE = /^starting balance$/i;

type RegRow = {
  account: string;
  date: string;
  payee: string;
  category: string | null;
  memo: string | null;
  amount: number; // Plaid sign
  split: { i: number; n: number } | null;
};

export function parseYnabRegister(text: string, meta: { label: string; fileHash: string | null }): ImportDataset {
  const table = readBankCsv(text);
  const col = (name: string) => table.headers.find((h) => h.trim().toLowerCase() === name.toLowerCase());
  const cAccount = col("Account")!;
  const cDate = col("Date")!;
  const cPayee = col("Payee")!;
  const cGroupCat = col("Category Group/Category");
  const cGroup = col("Category Group");
  const cCat = col("Category");
  const cMemo = col("Memo");
  const cOut = col("Outflow")!;
  const cIn = col("Inflow")!;

  const { order } = detectDateOrder(table.rows.map((r) => r[cDate]));
  const decimal = detectDecimal(table.rows.flatMap((r) => [r[cOut], r[cIn]]));
  const warnings: ImportWarning[] = [];

  const rows: RegRow[] = [];
  let skipped = 0;
  let startingBalances = 0;
  const balance = new Map<string, number>(); // asset sign: inflow +

  for (const r of table.rows) {
    const date = parseDateValue(r[cDate], order);
    const out = parseAmount(r[cOut], decimal) ?? 0;
    const inn = parseAmount(r[cIn], decimal) ?? 0;
    const account = (r[cAccount] ?? "").trim();
    if (!date || !account) {
      skipped++;
      continue;
    }
    const amount = cents(Math.abs(out) - Math.abs(inn));
    balance.set(account, (balance.get(account) ?? 0) - amount);
    const payee = (r[cPayee] ?? "").trim();
    if (STARTING_BALANCE.test(payee)) {
      startingBalances++;
      continue;
    }
    let memo = (cMemo ? r[cMemo] : "")?.trim() ?? "";
    const sm = memo.match(SPLIT_RE);
    if (sm) memo = memo.slice(sm[0].length).trim();
    const groupCat =
      (cGroupCat ? r[cGroupCat]?.trim() : "") ||
      [cGroup ? r[cGroup]?.trim() : "", cCat ? r[cCat]?.trim() : ""].filter(Boolean).join(": ");
    rows.push({
      account,
      date,
      payee,
      category: groupCat || null,
      memo: memo || null,
      amount,
      split: sm ? { i: Number(sm[1]), n: Number(sm[2]) } : null,
    });
  }

  // Fold consecutive "Split (k/n)" lines into one transaction with splits, so the
  // record matches the single charge on the bank statement.
  const txns: ImportedTxn[] = [];
  for (let i = 0; i < rows.length; i++) {
    const r = rows[i];
    if (r.split && r.split.i === 1 && r.split.n > 1) {
      const group = [r];
      while (
        group.length < r.split.n &&
        i + 1 < rows.length &&
        rows[i + 1].split?.n === r.split.n &&
        rows[i + 1].account === r.account &&
        rows[i + 1].date === r.date
      ) {
        group.push(rows[++i]);
      }
      const total = cents(group.reduce((n, g) => n + g.amount, 0));
      txns.push({
        ...base(r),
        amount: total,
        memo: null,
        category: null,
        splits: group.map((g) => ({
          amount: g.amount,
          category: transferOf(g.payee) ? null : g.category,
          memo: g.memo,
        })),
      });
      continue;
    }
    txns.push(base(r));
  }

  const accounts: ImportedAccount[] = [...balance].map(([name, bal]) => {
    const type = guessYnabType(name, bal);
    return {
      key: name,
      name,
      type,
      subtype: type === "credit" ? "credit card" : null,
      balance: cents(type === "credit" || type === "loan" ? -bal : bal),
      closed: false,
      isoCurrencyCode: null,
      mask: null,
    };
  });

  if (skipped > 0) warnings.push({ level: "info", message: `${skipped} row(s) without a date or account were skipped.` });
  if (startingBalances > 0) {
    warnings.push({
      level: "info",
      message: `${startingBalances} "Starting Balance" entr${startingBalances === 1 ? "y was" : "ies were"} left out so they don't count as income. Account balances still include them.`,
    });
  }
  warnings.push({
    level: "info",
    message: "YNAB's file doesn't say which accounts are cards or loans, so check each account's type below.",
  });

  return {
    source: "ynab_csv",
    label: meta.label,
    accounts,
    transactions: txns,
    categories: collectCategories(txns),
    warnings,
    fileHash: meta.fileHash,
  };
}

function transferOf(payee: string): string | null {
  const m = payee.match(TRANSFER_RE);
  return m ? m[1].trim() : null;
}

function base(r: RegRow): ImportedTxn {
  const xfer = transferOf(r.payee);
  return {
    externalId: null,
    accountKey: r.account,
    date: r.date,
    amount: r.amount,
    name: xfer ? `Transfer: ${xfer}` : r.payee || "(no payee)",
    memo: r.memo,
    category: xfer ? null : r.category,
    transferAccountKey: xfer,
    transferExternalId: null,
    pending: false,
    splits: [],
  };
}

function guessYnabType(name: string, balance: number): BankAccountType {
  if (/visa|master|amex|express|discover|credit|card|sapphire|freedom/i.test(name)) return "credit";
  if (/mortgage|loan|student|auto|car note/i.test(name)) return "loan";
  if (/brokerage|401k|ira|roth|invest|hsa/i.test(name)) return "investment";
  return balance < 0 ? "credit" : "depository";
}

// ── API ──────────────────────────────────────────────────────────────────────

export const YNAB_API = "https://api.ynab.com/v1";

type Fetch = (url: string, init?: { headers?: Record<string, string> }) => Promise<{
  ok: boolean;
  status: number;
  json: () => Promise<unknown>;
}>;

export type YnabPlan = { id: string; name: string; lastModified: string | null };

type ApiAccount = {
  id: string;
  name: string;
  type: string;
  on_budget: boolean;
  closed: boolean;
  balance: number;
  deleted?: boolean;
};
type ApiSub = {
  id: string;
  amount: number;
  memo: string | null;
  category_name: string | null;
  category_id: string | null;
  transfer_account_id: string | null;
  deleted: boolean;
};
type ApiTxn = {
  id: string;
  date: string;
  amount: number;
  memo: string | null;
  cleared: string;
  account_id: string;
  payee_name: string | null;
  category_id: string | null;
  category_name: string | null;
  transfer_account_id: string | null;
  transfer_transaction_id: string | null;
  deleted: boolean;
  subtransactions: ApiSub[];
};
type ApiGroup = { name: string; deleted: boolean; categories: { id: string; name: string; deleted: boolean }[] };

export class YnabApiError extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message);
  }
}

async function get<T>(fetchFn: Fetch, token: string, path: string): Promise<T> {
  const res = await fetchFn(`${YNAB_API}${path}`, { headers: { Authorization: `Bearer ${token}` } });
  if (!res.ok) {
    const msg =
      res.status === 401
        ? "YNAB didn't accept that token. Check it, or make a new one in YNAB under Account Settings → Developer Settings."
        : res.status === 429
          ? "YNAB's limit of 200 requests an hour was reached. Try again in a little while."
          : `YNAB returned an error (${res.status}).`;
    throw new YnabApiError(msg, res.status);
  }
  const body = (await res.json()) as { data: T };
  return body.data;
}

export async function listYnabPlans(token: string, fetchFn: Fetch = fetch as unknown as Fetch): Promise<YnabPlan[]> {
  const data = await get<{ plans?: { id: string; name: string; last_modified_on?: string }[]; budgets?: { id: string; name: string; last_modified_on?: string }[] }>(
    fetchFn,
    token,
    "/plans",
  );
  const plans = data.plans ?? data.budgets ?? [];
  return plans.map((p) => ({ id: p.id, name: p.name, lastModified: p.last_modified_on ?? null }));
}

const YNAB_TYPES: Record<string, { type: BankAccountType; subtype: string | null }> = {
  checking: { type: "depository", subtype: "checking" },
  savings: { type: "depository", subtype: "savings" },
  cash: { type: "depository", subtype: "cash" },
  creditCard: { type: "credit", subtype: "credit card" },
  lineOfCredit: { type: "credit", subtype: "line of credit" },
  otherAsset: { type: "other", subtype: null },
  otherLiability: { type: "loan", subtype: null },
  mortgage: { type: "loan", subtype: "mortgage" },
  autoLoan: { type: "loan", subtype: "auto" },
  studentLoan: { type: "loan", subtype: "student" },
  personalLoan: { type: "loan", subtype: "personal" },
  medicalDebt: { type: "loan", subtype: "medical" },
  otherDebt: { type: "loan", subtype: null },
};

/**
 * Fetch one YNAB plan as a dataset: 3 requests (accounts, categories,
 * transactions since `sinceDate`), well inside YNAB's 200/hour limit.
 */
export async function fetchYnabPlan(
  token: string,
  plan: { id: string; name: string },
  opts: { sinceDate?: string; fetchFn?: Fetch } = {},
): Promise<ImportDataset> {
  const fetchFn = opts.fetchFn ?? (fetch as unknown as Fetch);
  const id = encodeURIComponent(plan.id);
  const [acctData, catData, txData] = await Promise.all([
    get<{ accounts: ApiAccount[] }>(fetchFn, token, `/plans/${id}/accounts`),
    get<{ category_groups: ApiGroup[] }>(fetchFn, token, `/plans/${id}/categories`),
    get<{ transactions: ApiTxn[] }>(
      fetchFn,
      token,
      `/plans/${id}/transactions?since_date=${encodeURIComponent(opts.sinceDate ?? "1900-01-01")}`,
    ),
  ]);
  return ynabApiToDataset(plan.name, acctData.accounts, catData.category_groups, txData.transactions);
}

/** Pure transform from API payloads (exported for tests). */
export function ynabApiToDataset(
  planName: string,
  apiAccounts: ApiAccount[],
  groups: ApiGroup[],
  apiTxns: ApiTxn[],
): ImportDataset {
  // "Group: Category" labels, so same-named categories in different groups stay apart.
  const catLabel = new Map<string, string>();
  for (const g of groups) {
    if (g.deleted) continue;
    for (const c of g.categories) if (!c.deleted) catLabel.set(c.id, `${g.name}: ${c.name}`);
  }
  const label = (id: string | null, name: string | null) => (id ? (catLabel.get(id) ?? name) : name);

  const accounts: ImportedAccount[] = apiAccounts
    .filter((a) => !a.deleted)
    .map((a) => {
      const t = YNAB_TYPES[a.type] ?? { type: "other" as const, subtype: null };
      const bal = a.balance / 1000;
      return {
        key: a.id,
        name: a.name,
        type: t.type,
        subtype: t.subtype,
        balance: cents(t.type === "credit" || t.type === "loan" ? -bal : bal),
        closed: a.closed,
        isoCurrencyCode: null,
        mask: null,
      };
    });
  const known = new Set(accounts.map((a) => a.key));

  const txns: ImportedTxn[] = [];
  let startingBalances = 0;
  for (const t of apiTxns) {
    if (t.deleted || !known.has(t.account_id)) continue;
    if (STARTING_BALANCE.test(t.payee_name ?? "")) {
      startingBalances++;
      continue;
    }
    const subs = (t.subtransactions ?? []).filter((s) => !s.deleted);
    const xfer = t.transfer_account_id;
    txns.push({
      externalId: t.id,
      accountKey: t.account_id,
      date: t.date,
      amount: cents(-t.amount / 1000),
      name: t.payee_name?.trim() || "(no payee)",
      memo: t.memo?.trim() || null,
      category: xfer || subs.length > 0 ? null : label(t.category_id, t.category_name),
      transferAccountKey: xfer,
      transferExternalId: t.transfer_transaction_id,
      // YNAB's endpoint already excludes pending; uncleared is still a real entry.
      pending: false,
      splits: subs.map((s) => ({
        amount: cents(-s.amount / 1000),
        category: s.transfer_account_id ? null : label(s.category_id, s.category_name),
        memo: s.memo?.trim() || null,
      })),
    });
  }

  const warnings: ImportWarning[] = [];
  if (startingBalances > 0) {
    warnings.push({
      level: "info",
      message: `${startingBalances} "Starting Balance" entr${startingBalances === 1 ? "y was" : "ies were"} left out so they don't count as income.`,
    });
  }
  return {
    source: "ynab_api",
    label: planName,
    accounts,
    transactions: txns,
    categories: collectCategories(txns),
    warnings,
    fileHash: null,
  };
}
