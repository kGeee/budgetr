"use client";

/**
 * Settings → Connections: the user's own Alpaca key pair, which the options desk
 * loads chains with. The pair is checked against Alpaca before it is saved, and
 * the secret is write-only.
 */

import { useState, useTransition } from "react";
import { Loader2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import { removeAlpacaKeys, saveAlpacaKeys } from "@/lib/actions-onboarding";

const INPUT =
  "w-full rounded-lg border border-line bg-[var(--panel)] px-3 py-2 text-sm text-[var(--paper)] outline-none focus:border-[var(--brass-dim)]";

export function AlpacaKeysForm({ keyIdHint }: { keyIdHint: string | null }) {
  const [keyId, setKeyId] = useState("");
  const [secret, setSecret] = useState("");
  const [status, setStatus] = useState<{ ok: boolean; msg: string } | null>(null);
  const [pending, startTransition] = useTransition();

  const run = (action: () => Promise<{ ok: boolean; error?: string }>, done: string) =>
    startTransition(async () => {
      try {
        const r = await action();
        setStatus({ ok: r.ok, msg: r.ok ? done : (r.error ?? "That didn’t work. Please try again.") });
        if (r.ok) {
          setKeyId("");
          setSecret("");
        }
      } catch {
        setStatus({ ok: false, msg: "Couldn’t reach the server. Please try again." });
      }
    });

  return (
    <form
      className="space-y-2"
      onSubmit={(e) => {
        e.preventDefault();
        run(() => saveAlpacaKeys({ keyId, secret }), "Key checked and saved.");
      }}
    >
      <input
        type="text"
        aria-label="Alpaca API key ID"
        value={keyId}
        onChange={(e) => setKeyId(e.target.value)}
        placeholder={keyIdHint ? `saved · ${keyIdHint}` : "API key ID"}
        autoComplete="off"
        spellCheck={false}
        className={INPUT}
      />
      <input
        type="password"
        aria-label="Alpaca secret key"
        value={secret}
        onChange={(e) => setSecret(e.target.value)}
        placeholder={keyIdHint ? "saved · enter both to replace" : "Secret key"}
        autoComplete="off"
        spellCheck={false}
        className={INPUT}
      />
      <div className="flex flex-wrap gap-2 pt-1">
        <Button type="submit" variant="secondary" disabled={pending || !keyId.trim() || !secret.trim()}>
          {pending && <Loader2 size={15} className="animate-spin" />}
          Check and save
        </Button>
        {keyIdHint && (
          <Button
            type="button"
            variant="outline"
            disabled={pending}
            onClick={() => run(removeAlpacaKeys, "Key removed.")}
          >
            Remove
          </Button>
        )}
      </div>
      {status && (
        <p role="status" className={`text-[13px] ${status.ok ? "text-[var(--jade)]" : "text-[var(--coral)]"}`}>
          {status.msg}
        </p>
      )}
    </form>
  );
}
