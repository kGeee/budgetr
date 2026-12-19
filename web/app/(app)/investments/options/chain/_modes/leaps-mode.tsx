import { ChainIssueNote } from "@/components/options/chain-issue-note";
import { DeskNote } from "@/components/options/desk-ui";
import { LeapsView } from "@/components/options/leaps-view";
import { loadOptionChain } from "@/lib/option-chain";
import { getQuotes, getBasicFinancials } from "@/lib/finnhub";
import { daysToExpiry } from "@/lib/options";
import { analyzeChainForLeaps, LEAPS_MIN_DTE } from "@/lib/quant/leaps";
import { RISK_FREE_RATE } from "@/lib/quant/greeks";

/**
 * A typical margin rate for a retail account. It's a comparison benchmark, not
 * a quote — the point is whether the option is financing the position cheaper
 * or dearer than a broker would, and being roughly right is enough to answer
 * that. Overridable per-request (`?margin=`) while there's no settings row for it.
 */
const DEFAULT_MARGIN_RATE = 0.09;

/** Chain › LEAPS — one long-dated call against 100 shares (was /options/leaps). */
export async function LeapsMode({ ticker, margin }: { ticker: string; margin?: string }) {
  // Whole chain (no expiry filter) — LEAPS live at the far end of it, so a
  // filtered fetch would be the one thing guaranteed to miss them.
  const { chain, issue } = await loadOptionChain(ticker);

  const [snapshot, financials] = await Promise.all([
    getQuotes([ticker]),
    getBasicFinancials([ticker]),
  ]);
  const spot = snapshot[ticker]?.price ?? chain?.underlyingPrice ?? null;

  // Finnhub quotes dividend yield in percent; the maths wants a decimal. Null
  // when there's no key configured, in which case the view says so rather than
  // quietly treating the stock as paying nothing — forgone dividends are a real
  // part of this tradeoff and a silent zero would flatter the option.
  const rawYield = financials[ticker]?.dividendYield ?? null;
  const dividendYield = rawYield == null ? null : rawYield / 100;

  const marginRate = (() => {
    const parsed = Number(margin);
    return Number.isFinite(parsed) && parsed > 0 && parsed < 1 ? parsed : DEFAULT_MARGIN_RATE;
  })();

  if (!chain) return <ChainIssueNote issue={issue} ticker={ticker} />;

  const candidates =
    spot != null
      ? analyzeChainForLeaps(chain.contracts, {
          spot,
          dteFor: (expiry) => daysToExpiry(expiry),
          dividendYield,
          rate: RISK_FREE_RATE,
          marginRate,
        })
      : [];

  if (spot == null) {
    return (
      <DeskNote>
        No live price for {ticker}, so there&rsquo;s nothing to compare the calls against. Check
        the symbol, or try again when the market data provider is reachable.
      </DeskNote>
    );
  }

  // Spot, the LEAPS cutoff and the two benchmark rates used to sit in a line
  // above the view; the view now prints them beside its expiry pills.
  return (
    <LeapsView
      ticker={ticker}
      spot={spot}
      candidates={candidates}
      dividendYield={dividendYield}
      rate={RISK_FREE_RATE}
      marginRate={marginRate}
      minDte={LEAPS_MIN_DTE}
    />
  );
}
