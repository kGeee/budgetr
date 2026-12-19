"use client";

/**
 * Bank & budget-app import: pick a source → (match columns) → review → import.
 *
 * Sources: a bank's CSV / OFX / QFX download, a YNAB export or YNAB personal
 * access token, or an Actual Budget export zip. Nothing is written until the
 * user presses Import on the review screen, and every import can be undone
 * from the history below it.
 */

import { useCallback, useEffect, useMemo, useRef, useState, useTransition } from "react";
import {
  AlertTriangle,
  ArrowLeft,
  ArrowRight,
  CheckCircle2,
  FileUp,
  KeyRound,
  Loader2,
  RotateCcw,
  Wand2,
} from "lucide-react";
import { useRouter } from "next/navigation";
import { Card } from "@/components/ui/card";
import { mappingIsUsable, rowAmount, type BankCsvMapping, type BankField } from "@/lib/import/bank/bank-csv";
import { parseDateValue, type DateOrder } from "@/lib/import/bank/values";
import type { CategoryChoice } from "@/lib/import/bank/category-map";
import type { AccountChoice, BankCommitResult, ImportPlan, ImportPreview } from "@/lib/import/bank/commit";
import type { BankAccountType, ImportedAccount, ImportWarning } from "@/lib/import/bank/types";

// ── API payloads ───────────────────────────────────────────────────────────────

type MapScreen = {
  sessionId: string;
  stage: "map";
  fileName: string;
  headers: string[];
  headerless: boolean;
  sample: Record<string, string>[];
  rowCount: number;
  mapping: BankCsvMapping;
  savedProfile: string | null;
  dateAmbiguous: boolean;
};

type Review = {
  sessionId: string;
  stage: "review";
  source: ImportPreview["source"];
  label: string;
  accounts: (ImportedAccount & { count: number })[];
  categories: { label: string; count: number }[];
  warnings: ImportWarning[];
  plan: ImportPlan;
  destinations: { id: string; name: string; type: string; source: string; mask: string | null }[];
  categoryOptions: { id: string; name: string; group: string }[];
  preview: ImportPreview;
  mapScreen?: MapScreen;
};

type YnabPlan = { id: string; name: string; lastModified: string | null };

async function call<T>(action: string, body: unknown): Promise<T> {
  const res = await fetch(`/api/import/bank/${action}`, {
    method: "POST",
    headers: body instanceof FormData ? undefined : { "Content-Type": "application/json" },
    body: body instanceof FormData ? body : JSON.stringify(body),
  });
  const json = (await res.json().catch(() => ({ error: "The import didn't respond. Try again." }))) as T & {
    error?: string;
  };
  if (!res.ok || json.error) throw new Error(json.error ?? `The import failed (${res.status}).`);
  return json;
}

// ── styles (match the trade importer) ───────────────────────────────────────────

const jade =
  "inline-flex items-center gap-1.5 rounded-full bg-[var(--jade)] px-4 py-2 text-sm font-medium text-[var(--on-jade)] transition hover:brightness-105 active:scale-[0.98] disabled:opacity-50";
const ghost =
  "inline-flex items-center gap-1.5 rounded-full border border-line px-4 py-2 text-sm text-[var(--paper)] transition hover:border-[var(--brass-dim)] disabled:opacity-50";
const field = "rounded-lg border border-line bg-[var(--ink)] px-3 py-2 text-sm";

const SOURCE_LABEL: Record<ImportPreview["source"], string> = {
  bank_csv: "Bank CSV",
  bank_ofx: "Bank OFX / QFX",
  ynab_csv: "YNAB export",
  ynab_api: "YNAB",
  actual: "Actual Budget",
};

const TYPE_LABEL: Record<Exclude<BankAccountType, "investment">, string> = {
  depository: "Checking / savings / cash",
  credit: "Credit card",
  loan: "Loan",
  other: "Other",
};

function money(n: number): string {
  return Math.abs(n).toLocaleString(undefined, { style: "currency", currency: "USD" });
}

// ── root ───────────────────────────────────────────────────────────────────────

type Phase = "choose" | "map" | "review" | "done";

export function BankImport() {
  const router = useRouter();
  const [phase, setPhase] = useState<Phase>("choose");
  const [mapScreen, setMapScreen] = useState<MapScreen | null>(null);
  const [review, setReview] = useState<Review | null>(null);
  const [result, setResult] = useState<BankCommitResult | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [pending, start] = useTransition();

  const reset = () => {
    setPhase("choose");
    setMapScreen(null);
    setReview(null);
    setResult(null);
    setError(null);
  };

  const onLoaded = (r: MapScreen | Review) => {
    setError(null);
    if (r.stage === "map") {
      setMapScreen(r);
      setPhase("map");
    } else {
      setMapScreen(r.mapScreen ?? null);
      setReview(r);
      setPhase("review");
    }
  };

  if (phase === "done" && result) return <Done result={result} onAgain={reset} />;

  if (phase === "map" && mapScreen) {
    return (
      <MapColumns
        screen={mapScreen}
        onBack={reset}
        onMapped={(r) => {
          setReview(r);
          setPhase("review");
        }}
      />
    );
  }

  if (phase === "review" && review) {
    return (
      <ReviewImport
        review={review}
        onBackToMapping={mapScreen ? () => setPhase("map") : null}
        onStartOver={reset}
        onDone={(r) => {
          setResult(r);
          setPhase("done");
          router.refresh(); // show the new batch in the history below
        }}
      />
    );
  }

  return (
    <ChooseSource
      pending={pending}
      error={error}
      onFile={(file) => {
        setError(null);
        const form = new FormData();
        form.append("file", file);
        start(async () => {
          try {
            onLoaded(await call<MapScreen | Review>("upload", form));
          } catch (e) {
            setError((e as Error).message);
          }
        });
      }}
      onYnab={onLoaded}
    />
  );
}

// ── choose ─────────────────────────────────────────────────────────────────────

function ChooseSource({
  pending,
  error,
  onFile,
  onYnab,
}: {
  pending: boolean;
  error: string | null;
  onFile: (f: File) => void;
  onYnab: (r: Review) => void;
}) {
  const input = useRef<HTMLInputElement>(null);
  const [dragging, setDragging] = useState(false);
  return (
    <div className="space-y-6">
      <Card className="p-6 sm:p-8">
        <p className="eyebrow">Import transactions</p>
        <h3 className="mt-2 font-display text-2xl">Bring in your history without linking a bank</h3>
        <p className="mt-1 max-w-xl text-sm text-[var(--muted)]">
          Choose a file and budgetr works out what it is. You&apos;ll see what will be added, and what
          is already here, before anything is saved.
        </p>
        <ul className="mt-4 space-y-1.5 text-sm text-[var(--paper)]/90">
          <li>
            <b>Your bank or card:</b> the CSV, OFX or QFX from its &ldquo;Download transactions&rdquo;
            page.
          </li>
          <li>
            <b>YNAB:</b> the zip from Export Plan in YNAB on the web, or use a token below.
          </li>
          <li>
            <b>Actual Budget:</b> the zip from Settings → Export data.
          </li>
        </ul>

        <div
          className={`mt-6 rounded-xl border border-dashed p-6 text-center transition ${
            dragging ? "border-[var(--jade)] bg-[var(--jade)]/5" : "border-line"
          }`}
          onDragOver={(e) => {
            e.preventDefault();
            setDragging(true);
          }}
          onDragLeave={() => setDragging(false)}
          onDrop={(e) => {
            e.preventDefault();
            setDragging(false);
            const f = e.dataTransfer.files?.[0];
            if (f) onFile(f);
          }}
        >
          <input
            ref={input}
            type="file"
            accept=".csv,.tsv,.txt,.ofx,.qfx,.qbo,.zip,.sqlite,text/csv,text/plain,application/zip"
            className="hidden"
            onChange={(e) => {
              const f = e.target.files?.[0];
              if (f) onFile(f);
              e.target.value = "";
            }}
          />
          <button className={jade} onClick={() => input.current?.click()} disabled={pending}>
            {pending ? <Loader2 size={15} className="animate-spin" /> : <FileUp size={15} />}
            Choose a file
          </button>
          <p className="mt-2 text-xs text-[var(--muted)]">or drop it here</p>
        </div>
        {error && <p className="mt-4 text-sm text-[var(--coral)]">{error}</p>}
      </Card>

      <YnabToken onLoaded={onYnab} />
    </div>
  );
}

function YnabToken({ onLoaded }: { onLoaded: (r: Review) => void }) {
  const [token, setToken] = useState("");
  const [plans, setPlans] = useState<YnabPlan[] | null>(null);
  const [planId, setPlanId] = useState("");
  const [since, setSince] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [pending, start] = useTransition();

  const connect = () =>
    start(async () => {
      setError(null);
      try {
        const r = await call<{ plans: YnabPlan[] }>("ynab-plans", { token });
        setPlans(r.plans);
        setPlanId(r.plans[0]?.id ?? "");
        if (r.plans.length === 0) setError("That YNAB account has no plans.");
      } catch (e) {
        setError((e as Error).message);
      }
    });

  const load = () =>
    start(async () => {
      setError(null);
      const plan = plans?.find((p) => p.id === planId);
      try {
        onLoaded(await call<Review>("ynab-fetch", { token, planId, planName: plan?.name, sinceDate: since || undefined }));
      } catch (e) {
        setError((e as Error).message);
      }
    });

  return (
    <Card className="p-6 sm:p-8">
      <p className="flex items-center gap-2 eyebrow">
        <KeyRound size={13} className="text-[var(--brass)]" /> YNAB without a file
      </p>
      <p className="mt-2 max-w-xl text-sm text-[var(--muted)]">
        In YNAB, open Account Settings → Developer Settings and make a personal access token, then
        paste it here. budgetr uses it once to download your plan and doesn&apos;t save it.
      </p>
      <div className="mt-4 flex flex-wrap items-center gap-3">
        <input
          type="password"
          autoComplete="off"
          value={token}
          onChange={(e) => {
            setToken(e.target.value);
            setPlans(null);
          }}
          placeholder="Personal access token"
          className={`${field} min-w-[18rem] flex-1`}
        />
        {!plans && (
          <button className={ghost} onClick={connect} disabled={pending || !token.trim()}>
            {pending ? <Loader2 size={15} className="animate-spin" /> : null}
            Find my plans
          </button>
        )}
      </div>
      {plans && plans.length > 0 && (
        <div className="mt-4 flex flex-wrap items-end gap-3">
          <label className="text-sm">
            <span className="text-[var(--muted)]">Plan</span>
            <select value={planId} onChange={(e) => setPlanId(e.target.value)} className={`${field} mt-1 block`}>
              {plans.map((p) => (
                <option key={p.id} value={p.id}>
                  {p.name}
                </option>
              ))}
            </select>
          </label>
          <label className="text-sm">
            <span className="text-[var(--muted)]">From (optional)</span>
            <input type="date" value={since} onChange={(e) => setSince(e.target.value)} className={`${field} mt-1 block`} />
          </label>
          <button className={jade} onClick={load} disabled={pending || !planId}>
            {pending ? <Loader2 size={15} className="animate-spin" /> : <ArrowRight size={15} />}
            Download and review
          </button>
        </div>
      )}
      {error && <p className="mt-3 text-sm text-[var(--coral)]">{error}</p>}
    </Card>
  );
}

// ── column matching ────────────────────────────────────────────────────────────

const FIELDS: { key: BankField; label: string; hint?: string }[] = [
  { key: "date", label: "Date" },
  { key: "description", label: "Description / payee" },
  { key: "memo", label: "Memo / notes" },
  { key: "category", label: "Category", hint: "becomes your budgetr category" },
  { key: "account", label: "Account", hint: "only if one file holds several accounts" },
];

function MapColumns({
  screen,
  onBack,
  onMapped,
}: {
  screen: MapScreen;
  onBack: () => void;
  onMapped: (r: Review) => void;
}) {
  const [m, setM] = useState<BankCsvMapping>(screen.mapping);
  const [mode, setMode] = useState<"single" | "split">(
    screen.mapping.columns.debit && screen.mapping.columns.credit && !screen.mapping.columns.amount ? "split" : "single",
  );
  const [save, setSave] = useState(true);
  const [profileName, setProfileName] = useState(screen.savedProfile ?? screen.fileName);
  const [error, setError] = useState<string | null>(null);
  const [pending, start] = useTransition();

  const setCol = (k: BankField, v: string) =>
    setM((p) => {
      const columns = { ...p.columns };
      if (v) columns[k] = v;
      else delete columns[k];
      return { ...p, columns };
    });

  // What the importer will actually see, given the current choices.
  const effective: BankCsvMapping = useMemo(() => {
    const columns = { ...m.columns };
    if (mode === "single") {
      delete columns.debit;
      delete columns.credit;
    } else {
      delete columns.amount;
      delete columns.direction;
    }
    return { ...m, columns };
  }, [m, mode]);

  const rows = screen.sample.slice(0, 6).map((r) => ({
    date: effective.columns.date ? parseDateValue(r[effective.columns.date], effective.dateOrder) : null,
    name: effective.columns.description ? r[effective.columns.description] : "",
    amount: rowAmount(r, effective),
  }));

  const submit = () =>
    start(async () => {
      setError(null);
      try {
        onMapped(
          await call<Review>("map", { sessionId: screen.sessionId, mapping: effective, saveAs: save ? profileName : null }),
        );
      } catch (e) {
        setError((e as Error).message);
      }
    });

  const colSelect = (k: BankField) => (
    <select value={m.columns[k] ?? ""} onChange={(e) => setCol(k, e.target.value)} className={`${field} mt-1 w-full`}>
      <option value="">None</option>
      {screen.headers.map((h) => (
        <option key={h} value={h}>
          {h}
        </option>
      ))}
    </select>
  );

  return (
    <Card className="p-6 sm:p-8">
      <p className="flex items-center gap-2 eyebrow">
        <Wand2 size={13} className="text-[var(--brass)]" /> Match your columns
      </p>
      <h3 className="mt-2 font-display text-xl">{screen.fileName}</h3>
      <p className="mt-1 text-sm text-[var(--muted)]">
        {screen.rowCount.toLocaleString()} rows.{" "}
        {screen.savedProfile
          ? `Using the matching you saved as “${screen.savedProfile}”.`
          : "budgetr guessed which column is which. Check the preview on the right."}
      </p>

      <div className="mt-6 grid gap-6 lg:grid-cols-[1fr_1fr]">
        <div className="space-y-3">
          {FIELDS.slice(0, 2).map((f) => (
            <label key={f.key} className="block text-sm">
              <span className="text-[var(--muted)]">
                {f.label}
                <span className="text-[var(--coral)]"> *</span>
              </span>
              {colSelect(f.key)}
            </label>
          ))}

          <fieldset className="text-sm">
            <legend className="text-[var(--muted)]">
              Amount<span className="text-[var(--coral)]"> *</span>
            </legend>
            <div className="mt-1 flex gap-4">
              <label className="flex items-center gap-1.5">
                <input type="radio" checked={mode === "single"} onChange={() => setMode("single")} /> One column
              </label>
              <label className="flex items-center gap-1.5">
                <input type="radio" checked={mode === "split"} onChange={() => setMode("split")} /> Separate money
                out and money in
              </label>
            </div>
            {mode === "single" ? (
              <div className="mt-2 space-y-2">
                {colSelect("amount")}
                <label className="block">
                  <span className="text-[var(--muted)]">Debit / credit column (if amounts have no minus sign)</span>
                  {colSelect("direction")}
                </label>
                {!m.columns.direction && (
                  <select
                    value={m.amountSign}
                    onChange={(e) => setM((p) => ({ ...p, amountSign: e.target.value as BankCsvMapping["amountSign"] }))}
                    className={`${field} w-full`}
                  >
                    <option value="negativeIsOutflow">Negative amounts are spending</option>
                    <option value="positiveIsOutflow">Positive amounts are spending (most card files)</option>
                  </select>
                )}
              </div>
            ) : (
              <div className="mt-2 grid grid-cols-2 gap-3">
                <label>
                  <span className="text-[var(--muted)]">Money out</span>
                  {colSelect("debit")}
                </label>
                <label>
                  <span className="text-[var(--muted)]">Money in</span>
                  {colSelect("credit")}
                </label>
              </div>
            )}
          </fieldset>

          <div className="grid grid-cols-2 gap-3 text-sm">
            <label>
              <span className="text-[var(--muted)]">Date format</span>
              <select
                value={m.dateOrder}
                onChange={(e) => setM((p) => ({ ...p, dateOrder: e.target.value as DateOrder }))}
                className={`${field} mt-1 w-full`}
              >
                <option value="mdy">Month first (03/04 = Mar 4)</option>
                <option value="dmy">Day first (03/04 = 3 Apr)</option>
                <option value="ymd">Year first</option>
                <option value="auto">Work it out</option>
              </select>
            </label>
            <label>
              <span className="text-[var(--muted)]">Decimal mark</span>
              <select
                value={m.decimal}
                onChange={(e) => setM((p) => ({ ...p, decimal: e.target.value as "." | "," }))}
                className={`${field} mt-1 w-full`}
              >
                <option value=".">1,234.56</option>
                <option value=",">1.234,56</option>
              </select>
            </label>
          </div>
          {screen.dateAmbiguous && (
            <p className="text-xs text-[var(--brass)]">
              Every date in this file could be read either way, so check the date format.
            </p>
          )}

          {FIELDS.slice(2).map((f) => (
            <label key={f.key} className="block text-sm">
              <span className="text-[var(--muted)]">
                {f.label}
                {f.hint && <span className="text-[var(--faint)]"> · {f.hint}</span>}
              </span>
              {colSelect(f.key)}
            </label>
          ))}
        </div>

        <div>
          <p className="text-xs uppercase tracking-wide text-[var(--muted)]">Preview</p>
          <div className="mt-2 overflow-hidden rounded-xl border border-line">
            <table className="w-full text-sm tabular">
              <tbody>
                {rows.map((r, i) => (
                  <tr key={i} className="border-t border-line/60 first:border-t-0">
                    <td className="px-3 py-2 text-[var(--muted)]">{r.date ?? <Bad />}</td>
                    <td className="max-w-[14rem] truncate px-3 py-2">{r.name || <Bad />}</td>
                    <td className={`px-3 py-2 text-right ${r.amount != null && r.amount < 0 ? "text-[var(--jade)]" : ""}`}>
                      {r.amount == null ? <Bad /> : `${r.amount < 0 ? "+" : "−"}${money(r.amount)}`}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className="mt-2 text-xs text-[var(--muted)]">
            Spending shows with a minus sign, money in with a plus. If they&apos;re the wrong way round,
            change how amounts are read.
          </p>
        </div>
      </div>

      <label className="mt-6 flex flex-wrap items-center gap-2 text-sm text-[var(--muted)]">
        <input type="checkbox" checked={save} onChange={(e) => setSave(e.target.checked)} />
        Remember this matching for files like this as
        <input value={profileName} onChange={(e) => setProfileName(e.target.value)} className={`${field} py-1`} disabled={!save} />
      </label>

      {error && <p className="mt-3 text-sm text-[var(--coral)]">{error}</p>}
      <div className="mt-6 flex gap-3">
        <button className={jade} onClick={submit} disabled={pending || !mappingIsUsable(effective)}>
          {pending ? <Loader2 size={15} className="animate-spin" /> : <ArrowRight size={15} />}
          Review
        </button>
        <button className={ghost} onClick={onBack} disabled={pending}>
          Choose a different file
        </button>
      </div>
    </Card>
  );
}

function Bad() {
  return <span className="text-[var(--coral)]">can&apos;t read</span>;
}

// ── review ─────────────────────────────────────────────────────────────────────

function accountValue(c: AccountChoice | undefined): string {
  if (!c || c.action === "skip") return "skip";
  return c.action === "create" ? "create" : `existing:${c.accountId}`;
}

function categoryValue(c: CategoryChoice | undefined): string {
  if (!c || c.kind === "none") return "none";
  return c.kind === "create" ? "create" : `existing:${c.categoryId}`;
}

function ReviewImport({
  review,
  onBackToMapping,
  onStartOver,
  onDone,
}: {
  review: Review;
  onBackToMapping: (() => void) | null;
  onStartOver: () => void;
  onDone: (r: BankCommitResult) => void;
}) {
  const [plan, setPlan] = useState<ImportPlan>(review.plan);
  const [preview, setPreview] = useState<ImportPreview>(review.preview);
  const [refreshing, setRefreshing] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [pending, start] = useTransition();
  const [showCats, setShowCats] = useState(review.categories.length <= 12);
  const first = useRef(true);
  const demo = review.preview.demoMode;

  // Re-run the preview whenever the plan changes, so the counts are exact.
  const refresh = useCallback(
    async (p: ImportPlan) => {
      setRefreshing(true);
      try {
        const r = await call<{ preview: ImportPreview }>("preview", { sessionId: review.sessionId, plan: p });
        setPreview(r.preview);
        setError(null);
      } catch (e) {
        setError((e as Error).message);
      } finally {
        setRefreshing(false);
      }
    },
    [review.sessionId],
  );
  useEffect(() => {
    if (first.current) {
      first.current = false;
      return;
    }
    const t = setTimeout(() => void refresh(plan), 250);
    return () => clearTimeout(t);
  }, [plan, refresh]);

  const setAccount = (a: Review["accounts"][number], value: string) => {
    const prev = plan.accounts[a.key];
    const choice: AccountChoice =
      value === "skip"
        ? { action: "skip" }
        : value === "create"
          ? {
              action: "create",
              name: prev?.action === "create" ? prev.name : a.name,
              type: prev?.action === "create" ? prev.type : a.type === "investment" ? "other" : a.type,
            }
          : { action: "existing", accountId: value.slice("existing:".length) };
    setPlan((p) => ({ ...p, accounts: { ...p.accounts, [a.key]: choice } }));
  };

  const setCategory = (label: string, value: string) => {
    const prev = plan.categories[label];
    const leaf = label.includes(": ") ? label.slice(label.indexOf(": ") + 2) : label;
    const choice: CategoryChoice =
      value === "none"
        ? { kind: "none" }
        : value === "create"
          ? { kind: "create", name: prev?.kind === "create" ? prev.name : leaf, group: prev?.kind === "create" ? prev.group : "spending" }
          : { kind: "existing", categoryId: value.slice("existing:".length) };
    setPlan((p) => ({ ...p, categories: { ...p.categories, [label]: choice } }));
  };

  const commit = () =>
    start(async () => {
      setError(null);
      try {
        const r = await call<{ result: BankCommitResult }>("commit", { sessionId: review.sessionId, plan });
        onDone(r.result);
      } catch (e) {
        setError((e as Error).message);
      }
    });

  const warns = review.warnings.filter((w) => w.level === "warn");
  const infos = review.warnings.filter((w) => w.level === "info");
  const destinations = demo ? [] : review.destinations;
  const byGroup = useMemo(() => {
    const g = new Map<string, Review["categoryOptions"]>();
    for (const c of review.categoryOptions) g.set(c.group, [...(g.get(c.group) ?? []), c]);
    return [...g.entries()];
  }, [review.categoryOptions]);

  return (
    <Card className="p-6 sm:p-8">
      <p className="eyebrow">Review before importing · {SOURCE_LABEL[review.source]}</p>
      <h3 className="mt-2 font-display text-2xl">
        {preview.newRows.toLocaleString()} new transaction{preview.newRows === 1 ? "" : "s"}
      </h3>
      <p className="mt-1 text-sm text-[var(--muted)]">
        {review.label}
        {preview.dateStart ? ` · ${preview.dateStart} to ${preview.dateEnd}` : ""}
        {refreshing && <Loader2 size={13} className="ml-2 inline animate-spin" />}
      </p>

      {demo && (
        <div className="mt-5 rounded-xl border border-[var(--brass-dim)] bg-[var(--brass)]/8 p-4 text-sm">
          You&apos;re looking at sample data. Importing clears the sample data first, so budgetr shows
          only your own.
        </div>
      )}

      {(preview.duplicates > 0 || preview.alreadyImported > 0) && (
        <div className="mt-5 rounded-xl border border-line p-4 text-sm">
          {preview.alreadyImported > 0 && (
            <p>{preview.alreadyImported.toLocaleString()} were imported before and will be skipped.</p>
          )}
          {preview.duplicates > 0 && (
            <>
              <p>
                {preview.duplicates.toLocaleString()} look like transactions already in budgetr (same
                account and amount, within 3 days) and will be skipped.
              </p>
              <ul className="mt-2 space-y-0.5 text-xs text-[var(--muted)] tabular">
                {preview.duplicateExamples.map((d, i) => (
                  <li key={i}>
                    {d.date} · {d.name} · {money(d.amount)} matches “{d.matched}”
                  </li>
                ))}
              </ul>
            </>
          )}
        </div>
      )}

      {warns.length > 0 && (
        <div className="mt-5 rounded-xl border border-[var(--coral)]/40 bg-[var(--coral)]/8 p-4">
          <ul className="space-y-1 text-sm">
            {warns.map((w, i) => (
              <li key={i} className="flex gap-2">
                <AlertTriangle size={14} className="mt-0.5 shrink-0 text-[var(--coral)]" /> {w.message}
              </li>
            ))}
          </ul>
        </div>
      )}

      <p className="mt-6 text-xs uppercase tracking-wide text-[var(--muted)]">Accounts</p>
      <div className="mt-2 divide-y divide-line/60 rounded-xl border border-line">
        {review.accounts.map((a) => {
          const c = plan.accounts[a.key];
          const summary = preview.accounts.find((s) => s.key === a.key);
          return (
            <div key={a.key} className="flex flex-wrap items-center gap-3 px-4 py-3 text-sm">
              <div className="min-w-[10rem] flex-1">
                <p className="font-medium">
                  {a.name}
                  {a.closed && <span className="text-[var(--faint)]"> · closed</span>}
                </p>
                <p className="text-xs text-[var(--muted)]">
                  {summary
                    ? `${summary.newRows.toLocaleString()} new of ${a.count.toLocaleString()}`
                    : `${a.count.toLocaleString()} transactions`}
                  {a.balance != null ? ` · balance ${money(a.balance)}` : ""}
                </p>
              </div>
              <select value={accountValue(c)} onChange={(e) => setAccount(a, e.target.value)} className={field}>
                <option value="create">New account</option>
                {destinations.map((d) => (
                  <option key={d.id} value={`existing:${d.id}`}>
                    Add to {d.name}
                    {d.mask ? ` ••${d.mask}` : ""}
                  </option>
                ))}
                <option value="skip">Don&apos;t import</option>
              </select>
              {c?.action === "create" && (
                <>
                  <input
                    value={c.name}
                    onChange={(e) =>
                      setPlan((p) => ({ ...p, accounts: { ...p.accounts, [a.key]: { ...c, name: e.target.value } } }))
                    }
                    className={`${field} w-44`}
                  />
                  <select
                    value={c.type}
                    onChange={(e) =>
                      setPlan((p) => ({
                        ...p,
                        accounts: { ...p.accounts, [a.key]: { ...c, type: e.target.value as BankAccountType } },
                      }))
                    }
                    className={field}
                  >
                    {Object.entries(TYPE_LABEL).map(([k, v]) => (
                      <option key={k} value={k}>
                        {v}
                      </option>
                    ))}
                  </select>
                </>
              )}
            </div>
          );
        })}
      </div>

      {review.categories.length > 0 && (
        <>
          <div className="mt-6 flex items-center justify-between">
            <p className="text-xs uppercase tracking-wide text-[var(--muted)]">
              Categories · {review.categories.length}
            </p>
            {!showCats && (
              <button className="text-xs text-[var(--brass)]" onClick={() => setShowCats(true)}>
                Show all
              </button>
            )}
          </div>
          {showCats ? (
            <div className="mt-2 max-h-96 divide-y divide-line/60 overflow-y-auto rounded-xl border border-line">
              {review.categories.map(({ label, count }) => {
                const c = plan.categories[label];
                return (
                  <div key={label} className="flex flex-wrap items-center gap-3 px-4 py-2 text-sm">
                    <div className="min-w-[10rem] flex-1">
                      <p>{label}</p>
                      <p className="text-xs text-[var(--muted)]">{count.toLocaleString()} transactions</p>
                    </div>
                    <select value={categoryValue(c)} onChange={(e) => setCategory(label, e.target.value)} className={field}>
                      <option value="create">New category</option>
                      {byGroup.map(([group, opts]) => (
                        <optgroup key={group} label={group}>
                          {opts.map((o) => (
                            <option key={o.id} value={`existing:${o.id}`}>
                              {o.name}
                            </option>
                          ))}
                        </optgroup>
                      ))}
                      <option value="none">Leave uncategorized</option>
                    </select>
                    {c?.kind === "create" && (
                      <>
                        <input
                          value={c.name}
                          onChange={(e) =>
                            setPlan((p) => ({
                              ...p,
                              categories: { ...p.categories, [label]: { ...c, name: e.target.value } },
                            }))
                          }
                          className={`${field} w-40`}
                        />
                        <select
                          value={c.group}
                          onChange={(e) =>
                            setPlan((p) => ({
                              ...p,
                              categories: {
                                ...p.categories,
                                [label]: { ...c, group: e.target.value as "income" | "spending" | "transfer" },
                              },
                            }))
                          }
                          className={field}
                        >
                          <option value="spending">Spending</option>
                          <option value="income">Income</option>
                          <option value="transfer">Transfer</option>
                        </select>
                      </>
                    )}
                  </div>
                );
              })}
            </div>
          ) : (
            <p className="mt-2 text-sm text-[var(--muted)]">
              {preview.newCategories.length > 0
                ? `${preview.newCategories.length} will be added as new budgetr categories; the rest match ones you have.`
                : "All of them match budgetr categories you have."}
            </p>
          )}
        </>
      )}

      {infos.map((w, i) => (
        <p key={i} className="mt-3 text-xs text-[var(--muted)]">
          {w.message}
        </p>
      ))}

      {error && <p className="mt-4 text-sm text-[var(--coral)]">{error}</p>}
      <div className="mt-6 flex flex-wrap items-center gap-3">
        <button className={jade} onClick={commit} disabled={pending || refreshing || preview.newRows === 0}>
          {pending ? <Loader2 size={15} className="animate-spin" /> : <CheckCircle2 size={15} />}
          {preview.newRows === 0 ? "Nothing new to import" : `Import ${preview.newRows.toLocaleString()} transactions`}
        </button>
        {onBackToMapping && (
          <button className={ghost} onClick={onBackToMapping} disabled={pending}>
            <ArrowLeft size={14} /> Change column matching
          </button>
        )}
        <button className={ghost} onClick={onStartOver} disabled={pending}>
          Choose a different file
        </button>
      </div>
    </Card>
  );
}

// ── done ───────────────────────────────────────────────────────────────────────

function Done({ result, onAgain }: { result: BankCommitResult; onAgain: () => void }) {
  const skipped = result.duplicates + result.alreadyImported;
  return (
    <Card className="p-8 text-center">
      <div className="mx-auto grid h-12 w-12 place-items-center rounded-full bg-[var(--jade)]/12">
        <CheckCircle2 className="text-[var(--jade)]" size={26} />
      </div>
      <h3 className="mt-4 font-display text-2xl">
        Imported {result.imported.toLocaleString()} transaction{result.imported === 1 ? "" : "s"}
      </h3>
      <p className="mt-2 text-sm text-[var(--muted)]">
        {result.accountsCreated > 0 && `${result.accountsCreated} new account${result.accountsCreated === 1 ? "" : "s"}. `}
        {result.categoriesCreated > 0 &&
          `${result.categoriesCreated} new categor${result.categoriesCreated === 1 ? "y" : "ies"}. `}
        {skipped > 0 && `${skipped.toLocaleString()} already in budgetr were skipped. `}
        You can undo this import below.
      </p>
      <div className="mt-6 flex justify-center gap-3">
        <a href="/transactions" className={jade}>
          View transactions <ArrowRight size={15} />
        </a>
        <button className={ghost} onClick={onAgain}>
          <RotateCcw size={14} /> Import another
        </button>
      </div>
    </Card>
  );
}
