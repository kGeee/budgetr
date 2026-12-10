/**
 * Bank and credit-card OFX / QFX / QBO ("Download for Quicken") statements.
 *
 * Reuses the investment importer's tokenizer (parseOfxTree handles both the SGML
 * 1.x and XML 2.x dialects) and reads the banking aggregates instead:
 * STMTRS (checking/savings) and CCSTMTRS (cards), each with an account id, a
 * transaction list (STMTTRN) and a ledger balance. Every STMTTRN carries a
 * bank-assigned FITID, which makes re-imports exact no-ops.
 */
import { parseOfxTree } from "@/lib/import/ofx";
import {
  cents,
  collectCategories,
  type ImportDataset,
  type ImportedAccount,
  type ImportedTxn,
} from "@/lib/import/bank/types";

type Node = string | { [tag: string]: Node | Node[] };
type Obj = { [tag: string]: Node | Node[] };

function asObj(n: Node | Node[] | undefined): Obj | null {
  if (!n || typeof n === "string") return null;
  if (Array.isArray(n)) return asObj(n[0]);
  return n;
}
function leaf(n: Node | Node[] | undefined, tag: string): string | null {
  const o = asObj(n);
  if (!o) return null;
  const v = o[tag];
  if (typeof v === "string") return v;
  if (Array.isArray(v) && typeof v[0] === "string") return v[0];
  return null;
}
function child(n: Node | Node[] | undefined, tag: string): Node | Node[] | undefined {
  return asObj(n)?.[tag];
}
function all(node: Node | Node[] | undefined, tag: string, out: Node[] = []): Node[] {
  if (!node || typeof node === "string") return out;
  if (Array.isArray(node)) {
    for (const n of node) all(n, tag, out);
    return out;
  }
  for (const [k, v] of Object.entries(node)) {
    if (k === tag) {
      if (Array.isArray(v)) out.push(...v);
      else out.push(v);
    }
    all(v, tag, out);
  }
  return out;
}
function num(s: string | null): number | null {
  if (s == null) return null;
  // OFX allows a comma decimal ("12,50"); "1,234.56" uses it as a separator.
  const t = s.includes(".") ? s.replace(/,/g, "") : s.replace(",", ".");
  const n = Number(t);
  return Number.isFinite(n) ? n : null;
}
function ofxDate(s: string | null): string | null {
  const m = s ? /^(\d{4})(\d{2})(\d{2})/.exec(s.trim()) : null;
  return m ? `${m[1]}-${m[2]}-${m[3]}` : null;
}

/** True when the text is an OFX file with bank or card statements in it. */
export function isBankOfx(text: string): boolean {
  const head = text.slice(0, 200_000);
  return /<OFX>/i.test(head) && /<(STMTRS|CCSTMTRS)>/i.test(head);
}

/** Parse a bank/card OFX file into a dataset (one account per statement). */
export function parseBankOfx(text: string, meta: { label: string; fileHash: string | null }): ImportDataset {
  const root = parseOfxTree(text) as Node;
  const accounts = new Map<string, ImportedAccount>();
  const txns: ImportedTxn[] = [];

  const statements: { node: Node; card: boolean }[] = [
    ...all(root, "STMTRS").map((node) => ({ node, card: false })),
    ...all(root, "CCSTMTRS").map((node) => ({ node, card: true })),
  ];

  for (const { node, card } of statements) {
    const from = child(node, card ? "CCACCTFROM" : "BANKACCTFROM");
    const acctId = leaf(from, "ACCTID") ?? `statement-${accounts.size + 1}`;
    const acctType = (leaf(from, "ACCTTYPE") ?? "").toUpperCase();
    const currency = leaf(node, "CURDEF");
    const balRaw = num(leaf(child(node, "LEDGERBAL"), "BALAMT"));
    const mask = acctId.replace(/\D/g, "").slice(-4) || null;

    const type: ImportedAccount["type"] = card || acctType === "CREDITLINE" ? "credit" : "depository";
    if (!accounts.has(acctId)) {
      accounts.set(acctId, {
        key: acctId,
        name: accountName(meta.label, card, acctType, mask),
        type,
        subtype: card ? "credit card" : acctType ? acctType.toLowerCase().replace("moneymrkt", "money market") : null,
        // Card statements report what you owe as a negative balance.
        balance: balRaw == null ? null : type === "credit" ? Math.abs(balRaw) : balRaw,
        closed: false,
        isoCurrencyCode: currency,
        mask,
      });
    }

    for (const t of all(child(node, "BANKTRANLIST"), "STMTTRN")) {
      const amt = num(leaf(t, "TRNAMT"));
      const date = ofxDate(leaf(t, "DTPOSTED") ?? leaf(t, "DTUSER"));
      if (amt == null || !date) continue;
      const check = leaf(t, "CHECKNUM");
      const name =
        leaf(t, "NAME") ??
        leaf(child(t, "PAYEE"), "NAME") ??
        leaf(t, "MEMO") ??
        (check ? `Check ${check}` : null) ??
        leaf(t, "TRNTYPE") ??
        "";
      const memo = leaf(t, "MEMO");
      txns.push({
        externalId: leaf(t, "FITID"),
        accountKey: acctId,
        date,
        // OFX: negative TRNAMT is money out. budgetr: positive is money out.
        amount: cents(-amt),
        name: name.trim() || (check ? `Check ${check}` : "(no description)"),
        memo: memo && memo !== name ? memo : null,
        category: null,
        transferAccountKey: null,
        transferExternalId: null,
        pending: false,
        splits: [],
      });
    }
  }

  return {
    source: "bank_ofx",
    label: meta.label,
    accounts: [...accounts.values()],
    transactions: txns,
    categories: collectCategories(txns),
    warnings: [],
    fileHash: meta.fileHash,
  };
}

function accountName(label: string, card: boolean, acctType: string, mask: string | null): string {
  const base = label.replace(/\.(ofx|qfx|qbo)$/i, "").trim();
  const kind = card ? "Card" : acctType === "SAVINGS" ? "Savings" : acctType === "CHECKING" ? "Checking" : "Account";
  if (mask) return `${kind} ••${mask}`;
  return base || kind;
}
