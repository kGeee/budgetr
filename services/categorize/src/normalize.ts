/**
 * The server-side cache key for a payee. The iPhone already sends
 * `PayeeNormalizer` keys (lower-case, store numbers / city / processor prefix
 * stripped); this only makes keys canonical for any client: Unicode NFKC,
 * lower-case, whitespace collapsed, trimmed. Idempotent.
 */
export function normalizePayee(payee: string): string {
  return payee.normalize("NFKC").toLowerCase().replace(/\s+/g, " ").trim();
}
