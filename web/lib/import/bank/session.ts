/**
 * Short-lived server-side holding area for an import in progress.
 *
 * The file (or YNAB download) is parsed once on upload; the review screen then
 * goes back and forth with small JSON requests (mapping, plan) instead of
 * re-sending a large file each time. Entries live in process memory for 30
 * minutes, which is fine for a single-user desktop app: if the app restarts
 * mid-import, the user just picks the file again.
 *
 * Never holds a YNAB token: only the downloaded data.
 */
import { randomUUID } from "node:crypto";
import type { CsvTable } from "@/lib/import/bank/bank-csv";
import type { ImportDataset } from "@/lib/import/bank/types";

export type ImportSession = {
  id: string;
  fileName: string;
  fileHash: string | null;
  /** Generic CSV: the table still needs a column matching to become a dataset. */
  table: CsvTable | null;
  /** Header fingerprint of that table, for saving its column matching. */
  fingerprint: string | null;
  /** Ready-to-review data (YNAB, Actual, OFX, or a matched CSV). */
  dataset: ImportDataset | null;
  expires: number;
};

const TTL_MS = 30 * 60 * 1000;
const MAX_SESSIONS = 8;

const store: Map<string, ImportSession> = ((globalThis as { __bankImportSessions?: Map<string, ImportSession> })
  .__bankImportSessions ??= new Map());

function sweep(now = Date.now()) {
  for (const [id, s] of store) if (s.expires < now) store.delete(id);
  while (store.size > MAX_SESSIONS) store.delete(store.keys().next().value!);
}

export function createSession(input: Omit<ImportSession, "id" | "expires">): ImportSession {
  sweep();
  const s: ImportSession = { ...input, id: randomUUID(), expires: Date.now() + TTL_MS };
  store.set(s.id, s);
  return s;
}

export function getSession(id: string): ImportSession | null {
  sweep();
  const s = store.get(id);
  if (!s) return null;
  s.expires = Date.now() + TTL_MS;
  return s;
}

export function dropSession(id: string): void {
  store.delete(id);
}
