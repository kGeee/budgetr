import Link from "next/link";
import { RecapStory } from "@/components/recap/recap-story";
import { RecapWeb } from "@/components/recap/recap-web";
import { buildRecapData } from "@/lib/recap";

export const dynamic = "force-dynamic";

export const metadata = { title: "Recap" };

/**
 * Year / quarter in review, told as a deck of story cards. `?period=2026` is a
 * year, `?period=2026-Q4` a quarter; a bare /recap opens the current year.
 */
export default async function RecapPage({
  searchParams,
}: {
  searchParams: Promise<{ period?: string }>;
}) {
  const { period } = await searchParams;
  const data = await buildRecapData(period);

  return (
    <div className="space-y-7">
      <div className="flex flex-wrap items-end justify-between gap-4 border-b border-line pb-5">
        <div>
          <p className="eyebrow">{data.period.kind === "year" ? "Year in review" : "Quarter in review"}</p>
          <h1 className="display-2 mt-1.5 font-display text-3xl sm:text-4xl">{data.period.label} recap</h1>
        </div>
        {data.periods.length > 0 && (
          <nav aria-label="Recap period" className="flex flex-wrap items-center gap-1.5">
            {data.periods.map((p) => {
              const active = p.key === data.period.key;
              return (
                <Link
                  key={p.key}
                  href={`/recap?period=${p.key}`}
                  aria-current={active ? "page" : undefined}
                  className={`rounded-full border px-3 py-1.5 text-sm transition-colors ${
                    active
                      ? "border-[var(--brass-dim)] bg-[var(--panel-2)] text-[var(--paper)]"
                      : "border-line text-[var(--muted)] hover:border-[var(--brass-dim)] hover:text-[var(--paper)]"
                  }`}
                >
                  {p.label}
                </Link>
              );
            })}
          </nav>
        )}
      </div>
      {/* Phones get the story deck; anything wider gets the full page, which has
          room for the detail the cards leave out. Keyed by period so switching
          resets the deck to its first card. */}
      <div className="md:hidden">
        <RecapStory key={data.period.key} data={data} />
      </div>
      <div className="hidden md:block">
        <RecapWeb data={data} />
      </div>
    </div>
  );
}
