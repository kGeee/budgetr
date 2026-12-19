import Link from "next/link";
import { DeskNote } from "@/components/options/desk-ui";
import type { ChainIssue } from "@/lib/option-chain";

/** Says why an option chain is missing, and what to do about it. */
export function ChainIssueNote({ issue, ticker }: { issue: ChainIssue; ticker?: string }) {
  const settings = (
    <Link href="/settings#alpaca" className="text-[var(--brass)] hover:underline">
      Settings
    </Link>
  );
  const symbol = ticker ? <span className="mono text-[var(--paper)]">{ticker}</span> : "these symbols";
  return (
    <DeskNote>
      {issue === "no-key" && (
        <>Option chains come from Alpaca, on your own free API key. Add one in {settings} to load them.</>
      )}
      {issue === "unauthorized" && (
        <>Alpaca did not accept your API key. It may have been regenerated. Update it in {settings}.</>
      )}
      {issue === "rate-limited" && (
        <>Alpaca&rsquo;s limit on requests per minute was reached. Try again in a minute.</>
      )}
      {issue === "not-listed" && (
        <>
          Alpaca returned no option contracts for {symbol}. Check the symbol. If it is an index,
          try the ETF that tracks it, such as SPY for the S&amp;P 500.
        </>
      )}
      {issue === "unreachable" && <>Alpaca could not be reached. Try again shortly.</>}
    </DeskNote>
  );
}
