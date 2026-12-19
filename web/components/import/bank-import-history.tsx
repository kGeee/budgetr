"use client";

/** Past bank / budget-app imports, each with an undo that removes exactly what it added. */

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { Loader2, RotateCcw } from "lucide-react";
import { Card } from "@/components/ui/card";

type Batch = {
  id: string;
  source: string;
  fileName: string | null;
  rowsImported: number;
  dateStart: string | null;
  dateEnd: string | null;
  status: string;
  createdAt: Date | string;
};

const SOURCE: Record<string, string> = {
  bank_csv: "CSV",
  bank_ofx: "OFX",
  ynab_csv: "YNAB file",
  ynab_api: "YNAB",
  actual: "Actual Budget",
};

export function BankImportHistory({ batches }: { batches: Batch[] }) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const [busy, setBusy] = useState<string | null>(null);
  const [confirm, setConfirm] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const undo = (id: string) =>
    start(async () => {
      setBusy(id);
      setError(null);
      const res = await fetch("/api/import/bank/revert", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ batchId: id }),
      });
      const json = (await res.json().catch(() => ({}))) as { error?: string };
      if (!res.ok || json.error) setError(json.error ?? "Couldn't undo that import.");
      setBusy(null);
      setConfirm(null);
      router.refresh();
    });

  return (
    <Card className="p-6">
      <p className="eyebrow">Import history</p>
      <ul className="mt-4 divide-y divide-line/60">
        {batches.map((b) => {
          const reverted = b.status === "reverted";
          return (
            <li key={b.id} className="flex flex-wrap items-center justify-between gap-3 py-3 text-sm">
              <div className={reverted ? "text-[var(--faint)] line-through" : ""}>
                <span className="font-medium">{b.fileName ?? "Import"}</span>
                <span className="text-[var(--muted)]">
                  {" "}
                  · {SOURCE[b.source] ?? b.source} · {b.rowsImported.toLocaleString()} transactions
                  {b.dateStart ? ` · ${b.dateStart} to ${b.dateEnd ?? "?"}` : ""}
                </span>
              </div>
              {reverted ? (
                <span className="text-xs text-[var(--faint)]">undone</span>
              ) : confirm === b.id ? (
                <span className="flex items-center gap-3 text-xs">
                  <span className="text-[var(--muted)]">Remove these {b.rowsImported.toLocaleString()} transactions?</span>
                  <button className="text-[var(--coral)]" disabled={pending} onClick={() => undo(b.id)}>
                    {busy === b.id ? <Loader2 size={13} className="animate-spin" /> : "Remove"}
                  </button>
                  <button className="text-[var(--muted)]" disabled={pending} onClick={() => setConfirm(null)}>
                    Keep
                  </button>
                </span>
              ) : (
                <button
                  className="inline-flex items-center gap-1.5 text-xs text-[var(--muted)] transition hover:text-[var(--coral)] disabled:opacity-50"
                  disabled={pending}
                  onClick={() => setConfirm(b.id)}
                >
                  <RotateCcw size={13} /> Undo
                </button>
              )}
            </li>
          );
        })}
      </ul>
      {error && <p className="mt-2 text-sm text-[var(--coral)]">{error}</p>}
    </Card>
  );
}
