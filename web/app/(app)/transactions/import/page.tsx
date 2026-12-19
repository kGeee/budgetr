import { PageHead } from "@/components/page-head";
import { BankImport } from "@/components/import/bank-import";
import { BankImportHistory } from "@/components/import/bank-import-history";
import { listBankBatches } from "@/lib/import/bank/commit";

export const dynamic = "force-dynamic";

export const metadata = {
  title: "Import transactions — budgetr",
};

export default function ImportTransactionsPage() {
  const batches = listBankBatches();
  return (
    <div className="mx-auto max-w-3xl space-y-6 px-5 py-8 sm:px-8">
      <PageHead title="Import transactions" />
      <BankImport />
      {batches.length > 0 && <BankImportHistory batches={batches} />}
    </div>
  );
}
