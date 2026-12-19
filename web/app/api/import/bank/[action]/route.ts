import { NextRequest, NextResponse } from "next/server";
import { revalidatePath } from "next/cache";
import { bankCsvToDataset, mappingIsUsable, type BankCsvMapping } from "@/lib/import/bank/bank-csv";
import {
  commitBankImport,
  listBankBatches,
  listBankDestinations,
  listCategoryOptions,
  previewBankImport,
  revertBankBatch,
  suggestPlan,
  type ImportPlan,
} from "@/lib/import/bank/commit";
import { detectImport } from "@/lib/import/bank/detect";
import { findBankProfile, saveBankProfile } from "@/lib/import/bank/profiles";
import { createSession, dropSession, getSession, type ImportSession } from "@/lib/import/bank/session";
import { fetchYnabPlan, listYnabPlans, YnabApiError } from "@/lib/import/bank/ynab";
import type { ImportDataset } from "@/lib/import/bank/types";

export const dynamic = "force-dynamic";

/**
 * Bank / budget-app import API (POST /api/import/bank/<action>).
 *
 * Route handlers rather than Server Actions because exports can be tens of MB
 * and Server Actions cap request bodies at 1 MB by default. Flow:
 *   upload | ynab-fetch → (map) → preview → commit
 * The parsed data stays in a short-lived server session between steps; a YNAB
 * token is used for the one request and never stored.
 */
export async function POST(req: NextRequest, { params }: { params: Promise<{ action: string }> }) {
  if (process.env.DEMO_DB) {
    return NextResponse.json({ error: "Importing is turned off in the web demo." }, { status: 403 });
  }
  const { action } = await params;
  try {
    switch (action) {
      case "upload":
        return await upload(req);
      case "ynab-plans": {
        const { token } = (await req.json()) as { token?: string };
        if (!token?.trim()) return bad("Paste a YNAB personal access token first.");
        return NextResponse.json({ plans: await listYnabPlans(token.trim()) });
      }
      case "ynab-fetch": {
        const body = (await req.json()) as { token?: string; planId?: string; planName?: string; sinceDate?: string };
        if (!body.token?.trim() || !body.planId) return bad("Choose a YNAB plan first.");
        const since = body.sinceDate && /^\d{4}-\d{2}-\d{2}$/.test(body.sinceDate) ? body.sinceDate : undefined;
        const dataset = await fetchYnabPlan(body.token.trim(), { id: body.planId, name: body.planName || "YNAB" }, { sinceDate: since });
        const s = createSession({ fileName: dataset.label, fileHash: null, table: null, fingerprint: null, dataset });
        return NextResponse.json(review(s, dataset));
      }
      case "map": {
        const body = (await req.json()) as { sessionId: string; mapping: BankCsvMapping; saveAs?: string | null };
        const s = need(body.sessionId);
        if (!s.table) return bad("This import doesn't need a column matching.");
        if (!mappingIsUsable(body.mapping)) return bad("Match a date column, a description column and an amount (or debit and credit) first.");
        const dataset = bankCsvToDataset(s.table, body.mapping, { label: s.fileName, fileHash: s.fileHash });
        if (dataset.transactions.length === 0) return bad("No rows could be read with that matching. Check the date and amount columns.");
        if (body.saveAs != null && s.fingerprint) saveBankProfile(s.fingerprint ?? "", body.saveAs, body.mapping);
        s.dataset = dataset;
        return NextResponse.json(review(s, dataset));
      }
      case "preview": {
        const body = (await req.json()) as { sessionId: string; plan: ImportPlan };
        const s = need(body.sessionId);
        if (!s.dataset) return bad("Match the columns first.");
        return NextResponse.json({ preview: previewBankImport(s.dataset, body.plan) });
      }
      case "commit": {
        const body = (await req.json()) as { sessionId: string; plan: ImportPlan };
        const s = need(body.sessionId);
        if (!s.dataset) return bad("Match the columns first.");
        const result = commitBankImport(s.dataset, body.plan);
        dropSession(s.id);
        revalidatePath("/", "layout");
        return NextResponse.json({ result });
      }
      case "revert": {
        const { batchId } = (await req.json()) as { batchId?: string };
        if (!batchId) return bad("Missing import.");
        const result = revertBankBatch(batchId);
        revalidatePath("/", "layout");
        return NextResponse.json({ result });
      }
      case "history":
        return NextResponse.json({ batches: listBankBatches() });
      default:
        return NextResponse.json({ error: "Unknown import step." }, { status: 404 });
    }
  } catch (err) {
    if (err instanceof SessionGone) return bad(err.message, 410);
    if (err instanceof YnabApiError) return bad(err.message, err.status === 401 ? 400 : 502);
    console.error("bank import failed:", err);
    return bad(err instanceof Error ? err.message : "The import failed.");
  }
}

class SessionGone extends Error {}

function need(id: string): ImportSession {
  const s = id ? getSession(id) : null;
  if (!s) throw new SessionGone("This import timed out. Choose the file again to start over.");
  return s;
}

function bad(error: string, status = 400) {
  return NextResponse.json({ error }, { status });
}

async function upload(req: NextRequest) {
  const form = await req.formData();
  const file = form.get("file");
  if (!(file instanceof File)) return bad("Choose a file to import.");
  const buf = Buffer.from(await file.arrayBuffer());
  const detected = detectImport(buf, file.name);

  if (detected.kind === "dataset") {
    const s = createSession({ fileName: detected.dataset.label, fileHash: detected.dataset.fileHash, table: null, fingerprint: null, dataset: detected.dataset });
    return NextResponse.json(review(s, detected.dataset));
  }

  const label = file.name.replace(/\.[a-z0-9]+$/i, "") || "Bank CSV";
  const s = createSession({
    fileName: label,
    fileHash: detected.fileHash,
    table: detected.table,
    fingerprint: detected.fingerprint,
    dataset: null,
  });
  const saved = findBankProfile(detected.fingerprint);
  const mapping = saved?.mapping ?? detected.guess.mapping;

  // A saved matching for this exact header layout, or a confident guess with an
  // unambiguous date order, goes straight to review; the user can still go back.
  const skipMapping = Boolean(saved) || (detected.guess.confident && !detected.guess.dateAmbiguous);
  const mapScreen = {
    sessionId: s.id,
    stage: "map" as const,
    fileName: label,
    headers: detected.table.headers,
    headerless: detected.table.headerless,
    sample: detected.table.rows.slice(0, 12),
    rowCount: detected.table.rows.length,
    mapping,
    savedProfile: saved?.name ?? null,
    dateAmbiguous: detected.guess.dateAmbiguous,
  };
  if (skipMapping && mappingIsUsable(mapping)) {
    const dataset = bankCsvToDataset(detected.table, mapping, { label, fileHash: detected.fileHash });
    if (dataset.transactions.length > 0) {
      s.dataset = dataset;
      return NextResponse.json({ ...review(s, dataset), mapScreen });
    }
  }
  return NextResponse.json(mapScreen);
}

/** Everything the review screen needs for one dataset. */
function review(s: ImportSession, dataset: ImportDataset) {
  const plan = suggestPlan(dataset);
  const counts = new Map<string, number>();
  for (const t of dataset.transactions) counts.set(t.accountKey, (counts.get(t.accountKey) ?? 0) + 1);
  const catCounts = new Map<string, number>();
  for (const t of dataset.transactions) {
    const labels = t.splits.length ? t.splits.map((x) => x.category) : [t.category];
    for (const l of labels) if (l) catCounts.set(l, (catCounts.get(l) ?? 0) + 1);
  }
  return {
    sessionId: s.id,
    stage: "review" as const,
    source: dataset.source,
    label: dataset.label,
    accounts: dataset.accounts.map((a) => ({ ...a, count: counts.get(a.key) ?? 0 })),
    categories: dataset.categories.map((c) => ({ label: c, count: catCounts.get(c) ?? 0 })),
    warnings: dataset.warnings,
    plan,
    destinations: listBankDestinations(),
    categoryOptions: listCategoryOptions().filter((c) => !c.archived),
    preview: previewBankImport(dataset, plan),
  };
}
