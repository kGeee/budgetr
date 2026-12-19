"use client";

/**
 * Paste-a-setup-token connect form for SimpleFIN — the "no developer account"
 * way to bring banks into budgetr. Used by the onboarding wizard and by
 * Settings → Connections. The token is sent once to the server action, which
 * claims it (it's single-use) and stores the resulting Access URL encrypted;
 * the token itself is never stored or shown again.
 */

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { AlertTriangle, CheckCircle2, Link2, Loader2, XCircle } from "lucide-react";
import { Button } from "@/components/ui/button";
import { connectSimplefinToken, type ConnectSimplefinActionResult } from "@/lib/actions-simplefin";

export const SIMPLEFIN_CREATE_URL = "https://bridge.simplefin.org/simplefin/create";
export const SIMPLEFIN_HOME_URL = "https://bridge.simplefin.org/";

export function SimplefinConnect({
  onConnected,
  submitLabel = "Connect",
}: {
  /** Called after a successful connect (the wizard advances). */
  onConnected?: () => void;
  submitLabel?: string;
}) {
  const router = useRouter();
  const [token, setToken] = useState("");
  const [result, setResult] = useState<ConnectSimplefinActionResult | null>(null);
  const [pending, startTransition] = useTransition();

  const submit = () =>
    startTransition(async () => {
      if (!token.trim()) {
        setResult({ ok: false, error: "Paste your SimpleFIN setup token first." });
        return;
      }
      try {
        const r = await connectSimplefinToken(token);
        setResult(r);
        if (r.ok) {
          setToken("");
          router.refresh();
          onConnected?.();
        }
      } catch {
        setResult({ ok: false, error: "Something went wrong connecting SimpleFIN. Please try again." });
      }
    });

  return (
    <div className="space-y-3">
      <label className="block">
        <span className="eyebrow mb-1.5 block">SimpleFIN setup token</span>
        <textarea
          value={token}
          onChange={(e) => setToken(e.target.value)}
          rows={3}
          placeholder="Paste the setup token from SimpleFIN"
          autoComplete="off"
          autoCorrect="off"
          autoCapitalize="off"
          spellCheck={false}
          className="mono w-full resize-none break-all rounded-lg border border-line bg-[var(--panel)] px-3 py-2 text-xs text-[var(--paper)] outline-none focus:border-[var(--brass-dim)]"
        />
      </label>

      {result && !result.ok && (
        <p className="flex items-start gap-2 rounded-lg border border-[color-mix(in_srgb,var(--coral)_40%,transparent)] bg-[color-mix(in_srgb,var(--coral)_8%,transparent)] px-3 py-2 text-sm text-[var(--coral)]">
          <XCircle size={15} className="mt-0.5 shrink-0" />
          {result.error}
        </p>
      )}

      {result?.ok && (
        <div className="space-y-2">
          <p className="flex items-start gap-2 rounded-lg border border-[color-mix(in_srgb,var(--jade)_40%,transparent)] bg-[color-mix(in_srgb,var(--jade)_8%,transparent)] px-3 py-2 text-sm text-[var(--jade)]">
            <CheckCircle2 size={15} className="mt-0.5 shrink-0" />
            {result.syncError
              ? `SimpleFIN is connected, but the first sync didn't finish (${result.syncError}). budgetr will try again on the next sync.`
              : `Connected ${result.institution}: ${result.accounts} ${
                  result.accounts === 1 ? "account" : "accounts"
                } and ${result.added} ${result.added === 1 ? "transaction" : "transactions"} from the last 90 days.`}
          </p>
          {/* SimpleFIN asks apps to always show its errors to the user. */}
          {result.warnings.length > 0 && (
            <div className="rounded-lg border border-[var(--brass-dim)] px-3 py-2 text-sm">
              <p className="flex items-center gap-2 font-medium">
                <AlertTriangle size={15} className="text-[var(--brass)]" /> SimpleFIN reported:
              </p>
              <ul className="mt-1 list-disc pl-6 text-[var(--muted)]">
                {result.warnings.map((w) => (
                  <li key={w}>{w}</li>
                ))}
              </ul>
            </div>
          )}
        </div>
      )}

      <div className="flex flex-wrap items-center gap-3">
        <Button variant="primary" onClick={submit} disabled={pending}>
          {pending ? <Loader2 size={15} className="animate-spin" /> : <Link2 size={15} />}
          {pending ? "Connecting…" : submitLabel}
        </Button>
        <span className="text-[13px] text-[var(--muted)]">
          The token works once. budgetr stores the access it unlocks encrypted on this device.
        </span>
      </div>
    </div>
  );
}
