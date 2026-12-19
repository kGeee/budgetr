/**
 * Minimal ZIP reader for import files (YNAB "Export Plan", Actual Budget
 * "Export data"). Supports stored and deflated entries, which is all those apps
 * write — no new dependency needed. Not a general-purpose unzipper: no ZIP64,
 * no encryption, and a hard cap on inflated size so a hostile archive can't
 * exhaust memory.
 */
import { inflateRawSync } from "node:zlib";

export type ZipEntry = { name: string; data: Buffer };

const MAX_TOTAL_BYTES = 512 * 1024 * 1024;

export function isZip(buf: Buffer): boolean {
  return buf.length >= 4 && buf.readUInt32LE(0) === 0x04034b50;
}

/** List entry names without inflating anything. */
export function listZip(buf: Buffer): string[] {
  return centralDirectory(buf).map((e) => e.name);
}

/** Read the entries whose names pass `want` (default: all files). */
export function readZip(buf: Buffer, want: (name: string) => boolean = () => true): ZipEntry[] {
  const out: ZipEntry[] = [];
  let total = 0;
  for (const e of centralDirectory(buf)) {
    if (e.name.endsWith("/") || !want(e.name)) continue;
    if (buf.readUInt32LE(e.localOffset) !== 0x04034b50) throw new Error("Corrupt zip: bad local header.");
    const nameLen = buf.readUInt16LE(e.localOffset + 26);
    const extraLen = buf.readUInt16LE(e.localOffset + 28);
    const start = e.localOffset + 30 + nameLen + extraLen;
    const raw = buf.subarray(start, start + e.compressedSize);
    total += e.size;
    if (total > MAX_TOTAL_BYTES) throw new Error("This archive is too large to import.");
    let data: Buffer;
    if (e.method === 0) data = Buffer.from(raw);
    else if (e.method === 8) data = inflateRawSync(raw, { maxOutputLength: Math.max(e.size, 1) });
    else throw new Error(`Unsupported zip compression (method ${e.method}).`);
    out.push({ name: e.name, data });
  }
  return out;
}

type CdEntry = { name: string; method: number; compressedSize: number; size: number; localOffset: number };

function centralDirectory(buf: Buffer): CdEntry[] {
  // End-of-central-directory record: last 22 bytes + up to 64 KiB of comment.
  const min = Math.max(0, buf.length - 22 - 0xffff);
  let eocd = -1;
  for (let i = buf.length - 22; i >= min; i--) {
    if (buf.readUInt32LE(i) === 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw new Error("Not a zip file (no central directory).");
  const count = buf.readUInt16LE(eocd + 10);
  let p = buf.readUInt32LE(eocd + 16);
  const entries: CdEntry[] = [];
  for (let i = 0; i < count; i++) {
    if (p + 46 > buf.length || buf.readUInt32LE(p) !== 0x02014b50) throw new Error("Corrupt zip: bad directory.");
    const flags = buf.readUInt16LE(p + 8);
    const method = buf.readUInt16LE(p + 10);
    const compressedSize = buf.readUInt32LE(p + 20);
    const size = buf.readUInt32LE(p + 24);
    const nameLen = buf.readUInt16LE(p + 28);
    const extraLen = buf.readUInt16LE(p + 30);
    const commentLen = buf.readUInt16LE(p + 32);
    const localOffset = buf.readUInt32LE(p + 42);
    const name = buf.subarray(p + 46, p + 46 + nameLen).toString(flags & 0x800 ? "utf8" : "latin1");
    if (flags & 0x1) throw new Error("Encrypted zip files aren't supported.");
    entries.push({ name, method, compressedSize, size, localOffset });
    p += 46 + nameLen + extraLen + commentLen;
  }
  return entries;
}
