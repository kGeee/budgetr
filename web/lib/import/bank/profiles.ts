/**
 * Saved column matchings for bank CSVs, stored in the shared import_profiles
 * table under broker "bank". Keyed by a fingerprint of the header row, so the
 * next export from the same bank skips the matching screen.
 */
import { and, eq } from "drizzle-orm";
import { db } from "@/db";
import { importProfiles } from "@/db/schema";
import type { BankCsvMapping } from "@/lib/import/bank/bank-csv";

export const BANK_PROFILE_BROKER = "bank";

export function findBankProfile(fingerprint: string): { name: string; mapping: BankCsvMapping } | null {
  const row = db
    .select()
    .from(importProfiles)
    .where(and(eq(importProfiles.broker, BANK_PROFILE_BROKER), eq(importProfiles.headerFingerprint, fingerprint)))
    .get();
  if (!row) return null;
  try {
    const mapping = JSON.parse(row.mapping) as BankCsvMapping;
    if (!mapping || typeof mapping !== "object" || !mapping.columns) return null;
    return { name: row.name, mapping };
  } catch {
    return null;
  }
}

/** Save (or replace) the matching for this header layout. */
export function saveBankProfile(fingerprint: string, name: string, mapping: BankCsvMapping): void {
  const existing = db
    .select({ id: importProfiles.id })
    .from(importProfiles)
    .where(and(eq(importProfiles.broker, BANK_PROFILE_BROKER), eq(importProfiles.headerFingerprint, fingerprint)))
    .get();
  const values = {
    name: name.trim() || "Bank CSV",
    mapping: JSON.stringify(mapping),
    signConvention: mapping.amountSign,
    dateFormat: mapping.dateOrder,
  };
  if (existing) {
    db.update(importProfiles).set(values).where(eq(importProfiles.id, existing.id)).run();
  } else {
    db.insert(importProfiles)
      .values({
        id: `prof_bank_${fingerprint.slice(0, 12)}`,
        broker: BANK_PROFILE_BROKER,
        headerFingerprint: fingerprint,
        createdAt: new Date(),
        ...values,
      })
      .onConflictDoNothing()
      .run();
  }
}
