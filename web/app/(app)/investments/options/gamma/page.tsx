import { PageHead } from "@/components/page-head";
import { Card } from "@/components/ui/card";
import { OptionsToolTabs } from "@/components/investments-tabs";
import { TickerSwitcher } from "@/components/ticker-switcher";
import { GammaDeskView, type HeldStrike } from "@/components/options/gamma-desk-view";
import { getHoldings } from "@/lib/queries";
import { parseOccSymbol } from "@/lib/options";
import { getBars } from "@/lib/yahoo";
import {
  BUCKET_MS,
  GAMMA_SCOPES,
  bucketOf,
  captureGammaSnapshot,
  gammaState,
  ladderChange,
  latestGammaSnapshot,
  loadGammaChain,
  loadGammaSession,
  marketDate,
  snapshotNear,
  watchGamma,
  yahooSymbol,
  type GammaScope,
  type GammaSnapshot,
  type GammaState,
} from "@/lib/gamma-desk";

export const dynamic = "force-dynamic";
// The chain and bar fetches set their own short revalidate; let them use it.
export const fetchCache = "default-cache";

/** Shares per contract: `holdings.quantity` is share-equivalent for options. */
const CONTRACT_SIZE = 100;

/**
 * Options › Gamma — dealer gamma exposure for one symbol, read the way a 0DTE
 * desk reads it: levels over the session's candles, the net figure through the
 * day, and the per-strike ladder.
 *
 * Each visit records a snapshot and starts a watcher for the rest of the
 * session, which is where the intraday line and the 15m / 1h columns come
 * from. When no chain source answers, the desk falls back to the last snapshot
 * it recorded rather than going blank.
 */
export default async function GammaDeskPage({
  searchParams,
}: {
  searchParams: Promise<{ ticker?: string; scope?: string }>;
}) {
  const { ticker: rawTicker, scope: rawScope } = await searchParams;
  const ticker = (rawTicker ?? "").trim().toUpperCase() || "SPX";
  const scope: GammaScope = (GAMMA_SCOPES as string[]).includes(rawScope ?? "")
    ? (rawScope as GammaScope)
    : "0dte";

  const now = new Date();
  const [chain, series] = await Promise.all([
    loadGammaChain(ticker),
    getBars(yahooSymbol(ticker), "5d", "5m"),
  ]);

  let state: GammaState | null = null;
  let asOf = now.getTime();
  let date = marketDate(now);

  if (chain) {
    state = gammaState(chain.contracts, scope, chain.underlyingPrice, now);
    captureGammaSnapshot(ticker, chain, now);
    watchGamma(ticker);
  }
  const live = state != null;
  if (!state) {
    const stored: GammaSnapshot | null = latestGammaSnapshot(ticker, scope);
    if (stored) {
      state = stored;
      asOf = stored.bucket;
      date = stored.date;
    }
  }

  const head = (
    <>
      <OptionsToolTabs ticker={ticker} />
      <PageHead
        title={`${ticker} gamma`}
        action={<TickerSwitcher action="/investments/options/gamma" ticker={ticker} />}
      />
    </>
  );

  if (!state) {
    return (
      <div className="space-y-7">
        {head}
        <Card className="space-y-2 p-6 text-sm text-[var(--muted)]">
          <p className="text-[var(--paper)]">
            No option chain with gamma and open interest came back for{" "}
            <span className="mono">{ticker}</span>.
          </p>
          <p>
            The desk reads Cboe&rsquo;s delayed chain. When that feed refuses the request there is
            nothing to compute from, and no earlier snapshot has been recorded for this symbol to
            fall back on. Check the symbol, or try again shortly.
          </p>
        </Card>
      </div>
    );
  }

  const session = loadGammaSession(ticker, scope, date);
  const ref = bucketOf(asOf);
  const changeFrom = (agoMs: number) => {
    const then = snapshotNear(session, ref - agoMs, BUCKET_MS);
    return then ? Object.fromEntries(ladderChange(state.rows, then.rows)) : null;
  };

  // The session's bars: the state's own date when Yahoo has it, otherwise the
  // most recent session it returned (a weekend visit shows Friday's candles).
  const dated = series.bars.map((b) => ({ ...b, day: marketDate(new Date(b.t)) }));
  const day = dated.some((b) => b.day === date) ? date : dated[dated.length - 1]?.day;
  const bars = dated
    .filter((b) => b.day === day && b.t <= asOf + BUCKET_MS)
    .map(({ t, open, high, low, close }) => ({ t, open, high, low, close }));

  // Legs you hold on this underlying inside the scope's expiries. An index's
  // weeklies list under a W-suffixed root (SPXW), so both roots count.
  const roots = new Set([ticker, `${ticker}W`]);
  const expiries = new Set(state.expiries);
  const held: HeldStrike[] = getHoldings().flatMap((h) => {
    const p = parseOccSymbol(h.ticker);
    if (!p || !roots.has(p.underlying) || !expiries.has(p.expiry)) return [];
    return [{ strike: p.strike, right: p.right, contracts: (h.quantity ?? 0) / CONTRACT_SIZE, expiry: p.expiry }];
  });

  return (
    <div className="space-y-7">
      {head}
      <GammaDeskView
        ticker={ticker}
        scope={scope}
        state={state}
        asOf={asOf}
        live={live}
        bars={bars}
        session={session.map((s) => ({ t: s.bucket, net: s.net }))}
        change15={changeFrom(15 * 60_000)}
        change1h={changeFrom(60 * 60_000)}
        held={held}
      />
    </div>
  );
}
