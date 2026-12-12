/**
 * Work out what an uploaded file is and read it.
 *
 *  - zip with db.sqlite (or a bare SQLite file) → Actual Budget export
 *  - zip with a "…Register" CSV/TSV            → YNAB export
 *  - OFX/QFX                                   → bank statement download
 *  - CSV/TSV with YNAB register headers        → YNAB export (unzipped)
 *  - any other CSV/TSV                         → generic bank CSV, needs a column matching
 */
import { createHash } from "node:crypto";
import { parseActualExport } from "@/lib/import/bank/actual";
import { guessBankMapping, readBankCsv, type CsvTable, type MappingGuess } from "@/lib/import/bank/bank-csv";
import { isBankOfx, parseBankOfx } from "@/lib/import/bank/bank-ofx";
import type { ImportDataset } from "@/lib/import/bank/types";
import { isYnabRegister, parseYnabRegister } from "@/lib/import/bank/ynab";
import { isZip, readZip } from "@/lib/import/bank/zip";

export const MAX_UPLOAD_BYTES = 100 * 1024 * 1024;

export type Detected =
  | { kind: "dataset"; dataset: ImportDataset }
  | { kind: "table"; table: CsvTable; guess: MappingGuess; fingerprint: string; fileHash: string };

/** Order-independent fingerprint of a header set, for saved mappings. */
export function headerFingerprint(headers: string[]): string {
  const norm = headers.map((h) => h.trim().toLowerCase()).sort().join("|");
  return createHash("sha256").update(`bank|${norm}`).digest("hex").slice(0, 24);
}

export function fileHash(buf: Buffer): string {
  return createHash("sha256").update(buf).digest("hex");
}

/** Decode text, honouring a UTF-8 or UTF-16 byte-order mark. */
export function decodeText(buf: Buffer): string {
  if (buf[0] === 0xff && buf[1] === 0xfe) return new TextDecoder("utf-16le").decode(buf.subarray(2));
  if (buf[0] === 0xfe && buf[1] === 0xff) return new TextDecoder("utf-16be").decode(buf.subarray(2));
  const text = new TextDecoder("utf-8").decode(buf);
  return text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
}

function isSqlite(buf: Buffer): boolean {
  return buf.subarray(0, 15).toString("latin1") === "SQLite format 3";
}

function stripExt(name: string): string {
  return name.replace(/\.[a-z0-9]+$/i, "");
}

export function detectImport(buf: Buffer, fileName: string): Detected {
  if (buf.length === 0) throw new Error("That file is empty.");
  if (buf.length > MAX_UPLOAD_BYTES) throw new Error("That file is larger than 100 MB, which is more than an import can take.");
  const hash = fileHash(buf);
  const label = stripExt(fileName) || "Import";

  if (isSqlite(buf)) return { kind: "dataset", dataset: parseActualExport(buf, { label, fileHash: hash }) };

  if (isZip(buf)) {
    const entries = readZip(buf, (n) => /(^|\/)(db\.sqlite|metadata\.json)$/.test(n) || /\.(csv|tsv|txt)$/i.test(n));
    if (entries.some((e) => /(^|\/)db\.sqlite$/.test(e.name))) {
      return { kind: "dataset", dataset: parseActualExport(buf, { label, fileHash: hash }) };
    }
    const texts = entries
      .filter((e) => !e.name.startsWith("__MACOSX/"))
      .map((e) => ({ name: e.name, text: decodeText(e.data) }));
    const register =
      texts.find((t) => /register/i.test(t.name) && isYnabRegister(readBankCsv(t.text).headers)) ??
      texts.find((t) => isYnabRegister(readBankCsv(t.text).headers));
    if (register) {
      const name = stripExt(register.name.split("/").pop() ?? register.name).replace(/\s*-\s*Register$/i, "");
      return { kind: "dataset", dataset: parseYnabRegister(register.text, { label: name || label, fileHash: hash }) };
    }
    if (texts.length === 1) return detectText(texts[0].text, label, hash);
    throw new Error(
      "This zip isn't a YNAB or Actual Budget export. For a bank download, unzip it and choose the CSV, OFX or QFX file inside.",
    );
  }

  return detectText(decodeText(buf), label, hash);
}

function detectText(text: string, label: string, hash: string): Detected {
  if (isBankOfx(text)) return { kind: "dataset", dataset: parseBankOfx(text, { label, fileHash: hash }) };
  if (/^\s*(OFXHEADER|<\?xml[^>]*\?>\s*<\?OFX|<OFX)/i.test(text)) {
    throw new Error("This OFX file has no bank or card statement in it. Investment OFX files go in Investments → Import.");
  }
  const table = readBankCsv(text);
  if (table.headers.length < 2 || table.rows.length === 0) {
    throw new Error("budgetr couldn't find any rows in that file. Choose a CSV, OFX, QFX, YNAB export or Actual Budget export.");
  }
  if (isYnabRegister(table.headers)) {
    return { kind: "dataset", dataset: parseYnabRegister(text, { label: label.replace(/\s*-\s*Register$/i, ""), fileHash: hash }) };
  }
  return { kind: "table", table, guess: guessBankMapping(table), fingerprint: headerFingerprint(table.headers), fileHash: hash };
}
