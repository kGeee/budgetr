/**
 * SimpleFIN client — the protocol half of SimpleFIN bank sync.
 *
 * SimpleFIN (https://www.simplefin.org/protocol.html) is the "paste one code"
 * alternative to Plaid: the user subscribes to a SimpleFIN server (usually
 * SimpleFIN Bridge), connects their banks there, and hands budgetr a one-time
 * Setup Token. budgetr never needs developer keys of its own.
 *
 *   1. Setup Token  = base64(claim URL)
 *   2. POST claim URL (empty body) → the body is the Access URL. The token is
 *      single-use: once claimed it 403s forever, so the Access URL must be saved.
 *   3. GET {Access URL}/accounts?version=2&start-date=…&end-date=…&pending=1
 *
 * The Access URL embeds HTTP Basic credentials (https://user:pass@host/path).
 * Node's fetch refuses URLs that carry credentials, so they are split out into
 * an Authorization header here.
 *
 * Server rules this module is built around (SimpleFIN Bridge developer guide):
 *   - ~24 requests a day or fewer, separate quotas per endpoint;
 *   - at most 90 days between start-date and end-date in one request;
 *   - overlap windows by ~5 days so nothing is missed;
 *   - always show the `errlist` errors to the user.
 *
 * Everything here is free of DB access (and of "@/…" imports) so the parsing,
 * mapping and windowing rules are unit-testable on their own. The DB half lives
 * in lib/simplefin-sync.ts.
 */

import crypto from "node:crypto";

// ── Protocol types (version 2) ──────────────────────────────────────────────

export type SimplefinErrorEntry = {
  code: string;
  msg: string;
  conn_id?: string;
  account_id?: string;
};

export type SimplefinConnection = {
  conn_id: string;
  name: string;
  org_id: string;
  org_url?: string;
  sfin_url?: string;
};

export type SimplefinTransaction = {
  id: string;
  /** Unix seconds. May be 0 for a pending transaction. */
  posted: number;
  /** Numeric string. Positive = money INTO the account. */
  amount: string;
  description: string;
  /** Unix seconds, when the purchase actually happened (optional). */
  transacted_at?: number;
  pending?: boolean;
  /** Not in the v2 spec, but some servers still send it (v1 field). */
  payee?: string;
  memo?: string;
  extra?: Record<string, unknown>;
};

export type SimplefinAccount = {
  id: string;
  name: string;
  conn_id?: string;
  /** ISO 4217 code, or a URL for a custom currency. */
  currency: string;
  /** Numeric string. Negative for money owed (credit cards, loans). */
  balance: string;
  "available-balance"?: string;
  /** Unix seconds. */
  "balance-date": number;
  transactions?: SimplefinTransaction[];
  /** Not in the v2 spec; some servers send brokerage positions here. */
  holdings?: unknown[];
  /** v1 only — replaced by conn_id + connections in v2. */
  org?: { name?: string; domain?: string; id?: string };
  extra?: Record<string, unknown>;
};

export type SimplefinAccountSet = {
  errlist?: SimplefinErrorEntry[];
  /** Deprecated v1 display strings. Still read, in case a server sends them. */
  errors?: string[];
  connections?: SimplefinConnection[];
  accounts: SimplefinAccount[];
};

/** A failure talking to the SimpleFIN server, with a stable code the
 * connection-health copy can explain (see lib/connection-health.ts). */
export class SimplefinError extends Error {
  readonly code: string;
  constructor(code: string, message: string) {
    super(message);
    this.name = "SimplefinError";
    this.code = code;
  }
}

// ── Setup token → claim URL → Access URL ────────────────────────────────────

/** True for hosts a setup token must never point the app at (it runs on the
 * user's own Mac, so a crafted token could otherwise probe their network). */
function isLocalHost(hostname: string): boolean {
  const h = hostname.toLowerCase().replace(/^\[|\]$/g, "");
  if (h === "localhost" || h.endsWith(".localhost") || h.endsWith(".local")) return true;
  if (h === "::1" || h === "0.0.0.0") return true;
  if (/^(fc|fd)[0-9a-f]{2}:/.test(h) || h.startsWith("fe80:")) return true;
  const v4 = h.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (v4) {
    const [a, b] = [Number(v4[1]), Number(v4[2])];
    if (a === 10 || a === 127 || a === 0) return true;
    if (a === 169 && b === 254) return true;
    if (a === 172 && b >= 16 && b <= 31) return true;
    if (a === 192 && b === 168) return true;
    if (a === 100 && b >= 64 && b <= 127) return true;
  }
  return false;
}

/**
 * Decode a SimpleFIN Setup Token to its claim URL. Accepts standard or URL-safe
 * base64, with or without padding, and tolerates whitespace from a sloppy paste.
 * Also accepts the claim URL itself, which some users paste instead.
 * Throws a display-ready Error when it isn't a usable token.
 */
export function decodeSetupToken(token: string): URL {
  const cleaned = token.replace(/\s+/g, "");
  if (!cleaned) throw new Error("Paste your SimpleFIN setup token first.");

  let text: string;
  if (/^https:\/\//i.test(cleaned)) {
    text = cleaned;
  } else {
    if (!/^[A-Za-z0-9+/_-]+={0,2}$/.test(cleaned)) {
      throw new Error("That doesn't look like a SimpleFIN setup token. Copy the whole code and try again.");
    }
    text = Buffer.from(cleaned.replace(/-/g, "+").replace(/_/g, "/"), "base64").toString("utf8").trim();
  }

  let url: URL;
  try {
    url = new URL(text);
  } catch {
    throw new Error("That doesn't look like a SimpleFIN setup token. Copy the whole code and try again.");
  }
  if (url.protocol !== "https:") {
    throw new Error("This setup token points at an insecure (non-HTTPS) address, so budgetr won't use it.");
  }
  if (url.username || url.password) {
    throw new Error(
      "That looks like a SimpleFIN access URL, not a setup token. Create a new setup token in SimpleFIN and paste that.",
    );
  }
  if (isLocalHost(url.hostname)) {
    throw new Error("This setup token points at a local network address, so budgetr won't use it.");
  }
  if (!/\/claim\//.test(url.pathname)) {
    throw new Error("That doesn't look like a SimpleFIN setup token. Copy the whole code and try again.");
  }
  return url;
}

/** Validate a stored/returned Access URL: https, with Basic credentials. */
export function parseAccessUrl(accessUrl: string): { baseUrl: string; authorization: string } {
  let url: URL;
  try {
    url = new URL(accessUrl.trim());
  } catch {
    throw new SimplefinError("SIMPLEFIN_BAD_ACCESS_URL", "The saved SimpleFIN access address is unreadable.");
  }
  if (url.protocol !== "https:" || !url.username || isLocalHost(url.hostname)) {
    throw new SimplefinError("SIMPLEFIN_BAD_ACCESS_URL", "The SimpleFIN server returned an access address budgetr can't use.");
  }
  const user = decodeURIComponent(url.username);
  const pass = decodeURIComponent(url.password);
  url.username = "";
  url.password = "";
  const baseUrl = url.toString().replace(/\/+$/, "");
  const authorization = `Basic ${Buffer.from(`${user}:${pass}`, "utf8").toString("base64")}`;
  return { baseUrl, authorization };
}

/**
 * Stable local id for the connection an Access URL represents. A one-way hash,
 * so the plaintext item id never reveals the credentials (the Access URL itself
 * is stored encrypted, like a Plaid access token).
 */
export function simplefinItemId(accessUrl: string): string {
  return `sfin_${crypto.createHash("sha256").update(accessUrl.trim()).digest("hex").slice(0, 16)}`;
}

type FetchLike = (input: string, init?: RequestInit) => Promise<Response>;

/**
 * Exchange a Setup Token for its Access URL. Single-use: a second claim (or a
 * made-up token) gets a 403, which SimpleFIN says may mean someone else claimed
 * it — so the copy says so.
 */
export async function claimAccessUrl(setupToken: string, fetchImpl: FetchLike = fetch): Promise<string> {
  const claimUrl = decodeSetupToken(setupToken);
  let res: Response;
  try {
    res = await fetchImpl(claimUrl.toString(), {
      method: "POST",
      headers: { "Content-Length": "0" },
      signal: AbortSignal.timeout(30_000),
    });
  } catch {
    throw new SimplefinError("SIMPLEFIN_UNREACHABLE", "Couldn't reach SimpleFIN. Check your connection and try again.");
  }
  if (res.status === 403) {
    throw new SimplefinError(
      "SIMPLEFIN_TOKEN_USED",
      "SimpleFIN says this setup token was already used or doesn't exist. Create a new one in SimpleFIN and paste it here. " +
        "If you didn't use it yourself, disable it in SimpleFIN, since someone else may have claimed it.",
    );
  }
  if (!res.ok) {
    throw new SimplefinError("SIMPLEFIN_CLAIM_FAILED", `SimpleFIN couldn't accept this setup token (HTTP ${res.status}).`);
  }
  const accessUrl = (await res.text()).trim();
  parseAccessUrl(accessUrl); // throws if unusable
  return accessUrl;
}

// ── Fetching accounts ───────────────────────────────────────────────────────

export const DAY_SECONDS = 86_400;
/** SimpleFIN servers reject a single request spanning more than this. */
export const MAX_WINDOW_DAYS = 90;
/** Re-read this much of what the last sync already saw, so late posts land. */
export const OVERLAP_DAYS = 5;
/**
 * Minimum time between two fetches for the same connection. SimpleFIN data only
 * refreshes about daily, and the Bridge disables tokens that go well past ~24
 * requests a day — so a Sync button pressed five times, or hourly auto-sync on
 * top of it, must not turn into five requests.
 */
export const MIN_FETCH_INTERVAL_SECONDS = 60 * 60;

/**
 * The [start, end) window for the next /accounts request, in unix seconds.
 * First sync: the most history one request allows. Later syncs: from the last
 * successful fetch minus the overlap, capped to the 90-day maximum. `end` is a
 * day ahead because end-date is exclusive and servers stamp dates loosely.
 */
export function syncWindow(lastFetchedAt: number | null, now: number): { start: number; end: number } {
  const end = now + DAY_SECONDS;
  const earliest = end - MAX_WINDOW_DAYS * DAY_SECONDS;
  if (lastFetchedAt === null || !Number.isFinite(lastFetchedAt) || lastFetchedAt > now) {
    return { start: earliest, end };
  }
  return { start: Math.max(lastFetchedAt - OVERLAP_DAYS * DAY_SECONDS, earliest), end };
}

/** Whether a fetch is allowed now, given the last successful one. */
export function fetchDue(lastFetchedAt: number | null, now: number): boolean {
  if (lastFetchedAt === null || !Number.isFinite(lastFetchedAt) || lastFetchedAt > now) return true;
  return now - lastFetchedAt >= MIN_FETCH_INTERVAL_SECONDS;
}

/** GET /accounts for a window (always version 2, pending included). */
export async function fetchAccountSet(
  accessUrl: string,
  window: { start: number; end: number },
  fetchImpl: FetchLike = fetch,
): Promise<SimplefinAccountSet> {
  const { baseUrl, authorization } = parseAccessUrl(accessUrl);
  const qs = new URLSearchParams({
    version: "2",
    "start-date": String(Math.floor(window.start)),
    "end-date": String(Math.floor(window.end)),
    pending: "1",
  });
  let res: Response;
  try {
    res = await fetchImpl(`${baseUrl}/accounts?${qs}`, {
      headers: { Authorization: authorization, Accept: "application/json" },
      signal: AbortSignal.timeout(120_000),
    });
  } catch {
    throw new SimplefinError("SIMPLEFIN_UNREACHABLE", "Couldn't reach SimpleFIN. budgetr will try again on the next sync.");
  }
  if (res.status === 403) {
    throw new SimplefinError(
      "SIMPLEFIN_ACCESS_REVOKED",
      "SimpleFIN no longer accepts this connection. It may have been disabled in SimpleFIN.",
    );
  }
  if (res.status === 402) {
    throw new SimplefinError("SIMPLEFIN_PAYMENT_REQUIRED", "SimpleFIN says the subscription for this connection needs payment.");
  }
  if (!res.ok) {
    throw new SimplefinError(`SIMPLEFIN_HTTP_${res.status}`, `SimpleFIN returned an error (HTTP ${res.status}).`);
  }
  let body: unknown;
  try {
    body = await res.json();
  } catch {
    throw new SimplefinError("SIMPLEFIN_BAD_RESPONSE", "SimpleFIN sent a response budgetr couldn't read.");
  }
  if (!body || typeof body !== "object" || !Array.isArray((body as SimplefinAccountSet).accounts)) {
    throw new SimplefinError("SIMPLEFIN_BAD_RESPONSE", "SimpleFIN sent a response budgetr couldn't read.");
  }
  return body as SimplefinAccountSet;
}

// ── Mapping into budgetr's (Plaid-shaped) rows ──────────────────────────────

/**
 * The errors the server wants shown to the user, as display strings. Prefers the
 * structured v2 errlist (naming the bank when the error carries a conn_id), and
 * falls back to the deprecated v1 `errors` strings. De-duplicated, in order.
 */
export function errorMessages(set: Pick<SimplefinAccountSet, "errlist" | "errors" | "connections">): string[] {
  const names = new Map((set.connections ?? []).map((c) => [c.conn_id, c.name]));
  const out: string[] = [];
  for (const e of set.errlist ?? []) {
    const msg = String(e.msg ?? e.code ?? "").trim();
    if (!msg) continue;
    const bank = e.conn_id ? names.get(e.conn_id) : undefined;
    out.push(bank && !msg.includes(bank) ? `${bank}: ${msg}` : msg);
  }
  if (out.length === 0) for (const s of set.errors ?? []) if (String(s).trim()) out.push(String(s).trim());
  return [...new Set(out)];
}

/** Display name for the connection: the banks it covers, briefly. */
export function connectionLabel(set: Pick<SimplefinAccountSet, "connections" | "accounts">): string {
  const names = (set.connections ?? []).map((c) => c.name?.trim()).filter(Boolean) as string[];
  // v1 servers name the bank on each account instead.
  if (names.length === 0) {
    for (const a of set.accounts ?? []) if (a.org?.name?.trim()) names.push(a.org.name.trim());
  }
  const unique = [...new Set(names)];
  if (unique.length === 0) return "SimpleFIN";
  if (unique.length <= 3) return unique.join(", ");
  return `${unique.slice(0, 2).join(", ")} +${unique.length - 2} more`;
}

/** Parse a SimpleFIN numeric string. Null when absent or unreadable. */
export function toNumber(value: string | number | null | undefined): number | null {
  if (value === null || value === undefined || value === "") return null;
  const n = typeof value === "number" ? value : Number(String(value).replace(/,/g, ""));
  return Number.isFinite(n) ? n : null;
}

/** Unix seconds → YYYY-MM-DD (UTC, matching how servers stamp posted dates). */
export function epochToDate(seconds: number): string {
  return new Date(seconds * 1000).toISOString().slice(0, 10);
}

/** ISO 4217 code, or null for a custom (URL) currency. */
export function currencyCode(currency: string | undefined): string | null {
  const c = currency?.trim().toUpperCase();
  return c && /^[A-Z]{3}$/.test(c) ? c : null;
}

/**
 * SimpleFIN doesn't say what kind of account something is, and budgetr's net
 * worth, cashflow and budgets all key off Plaid's types. So infer one from the
 * name (and from holdings or a negative balance as tie-breakers). Getting this
 * wrong only misfiles an account under Cash vs Owed — the money stays right
 * because the sign is carried by the type (see storedBalance).
 */
export function inferAccountType(
  name: string,
  balance: number | null,
  hasHoldings = false,
): { type: string; subtype: string | null } {
  const n = name.toLowerCase();
  if (/\b(mortgage|heloc)\b/.test(n)) return { type: "loan", subtype: "mortgage" };
  if (/\b(auto loan|car loan|vehicle loan)\b/.test(n)) return { type: "loan", subtype: "auto" };
  if (/\b(student loan)\b/.test(n)) return { type: "loan", subtype: "student" };
  if (/\b(loan|line of credit)\b/.test(n)) return { type: "loan", subtype: null };
  if (/\b(checking|chequing|debit)\b/.test(n)) return { type: "depository", subtype: "checking" };
  if (/\b(credit card|card|visa|mastercard|amex|american express|discover|sapphire|freedom)\b/.test(n)) {
    return { type: "credit", subtype: "credit card" };
  }
  if (/\b(roth|ira)\b/.test(n)) return { type: "investment", subtype: "ira" };
  if (/\b401\s?\(?k\)?|\b403\s?\(?b\)?/.test(n)) return { type: "investment", subtype: "401k" };
  if (/\b(hsa)\b/.test(n)) return { type: "investment", subtype: "hsa" };
  if (/\b(brokerage|invest(ment|ing)?|individual|trading|stocks?|crypto)\b/.test(n) || hasHoldings) {
    return { type: "investment", subtype: "brokerage" };
  }
  if (/\b(savings?|money market|cd|certificate)\b/.test(n)) return { type: "depository", subtype: "savings" };
  // Unrecognised name: a negative balance is almost always money owed.
  if (balance !== null && balance < 0) return { type: "credit", subtype: null };
  return { type: "depository", subtype: null };
}

/**
 * budgetr stores balances the Plaid way: liabilities as the positive amount
 * owed (signedBalance negates them for net worth), assets as-is. SimpleFIN
 * reports owed money as a negative balance, so liabilities flip.
 */
export function storedBalance(type: string, balance: number | null): number | null {
  if (balance === null) return null;
  const v = type === "credit" || type === "loan" ? -balance : balance;
  return v === 0 ? 0 : v; // no -0
}

/** Local account row id. SimpleFIN account ids are stable across setup tokens,
 * so re-connecting the same bank with a new token updates the same rows. */
export function accountRowId(sfinAccountId: string): string {
  return `sfin:${sfinAccountId}`;
}

/** Local transaction row id: SimpleFIN ids are only unique within an account. */
export function transactionRowId(sfinAccountId: string, sfinTxId: string): string {
  return `sfin:${sfinAccountId}:${sfinTxId}`;
}

export type MappedTransaction = {
  id: string;
  accountId: string;
  /** Plaid convention: positive = money leaving the account. */
  amount: number;
  isoCurrencyCode: string | null;
  date: string;
  name: string;
  merchantName: string | null;
  pending: boolean;
};

/** One SimpleFIN transaction → a transactions row (null if unusable). */
export function mapTransaction(
  acct: Pick<SimplefinAccount, "id" | "currency">,
  t: SimplefinTransaction,
  now: number,
): MappedTransaction | null {
  const amount = toNumber(t.amount);
  if (amount === null || !t.id) return null;
  const posted = Number(t.posted) || 0;
  const pending = Boolean(t.pending) || posted === 0;
  const when = posted > 0 ? posted : Number(t.transacted_at) > 0 ? Number(t.transacted_at) : now;
  const name = (t.description ?? "").trim() || (t.payee ?? "").trim() || "Transaction";
  const flipped = -amount;
  return {
    id: transactionRowId(acct.id, String(t.id)),
    accountId: accountRowId(acct.id),
    amount: flipped === 0 ? 0 : flipped,
    isoCurrencyCode: currencyCode(acct.currency),
    date: epochToDate(when),
    name,
    merchantName: t.payee?.trim() || null,
    pending,
  };
}
