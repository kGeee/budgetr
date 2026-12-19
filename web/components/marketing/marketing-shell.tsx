import Link from "next/link";
import { ArrowUpRight } from "lucide-react";
import { BrandMark } from "@/components/brand-mark";
import { SITE, primaryCtaHref } from "@/lib/site";

/**
 * Public marketing chrome — a translucent top nav + footer wrapping every
 * marketing page (and the landing at /). On-brand with the app: the `b.` mark, the
 * Fraunces wordmark, jade primary CTA. No sidebar, no DB — fully public/static.
 */
export function MarketingShell({ children }: { children: React.ReactNode }) {
  return (
    <div className="min-h-dvh">
      <header className="material sticky top-0 z-30 border-b border-line">
        <div className="mx-auto flex max-w-6xl items-center gap-4 px-5 py-3.5 sm:px-8">
          <Link href="/" className="flex items-center gap-2.5">
            <BrandMark size={32} />
            <span className="font-display text-xl tracking-tight">budgetr</span>
          </Link>
          <nav className="ml-auto hidden items-center gap-6 text-sm text-[var(--muted)] sm:flex">
            <Link href="/#features" className="hover:text-[var(--paper)]">
              Features
            </Link>
            <Link href="/#screens" className="hover:text-[var(--paper)]">
              The app
            </Link>
            <Link href="/getting-started" className="hover:text-[var(--paper)]">
              Getting started
            </Link>
          </nav>
          <DownloadLink className="ml-auto sm:ml-0" />
        </div>
      </header>

      {children}

      <footer className="border-t border-line">
        <div className="mx-auto flex max-w-6xl flex-col gap-4 px-5 py-8 text-sm text-[var(--muted)] sm:flex-row sm:items-center sm:justify-between sm:px-8">
          <div className="flex items-center gap-2.5">
            <BrandMark size={28} />
            <span>Read-only · data stays on your machine.</span>
          </div>
          <div className="flex flex-wrap items-center gap-5">
            <Link href="/getting-started" className="hover:text-[var(--paper)]">
              Getting Started
            </Link>
            <Link href="/pricing" className="hover:text-[var(--paper)]">
              Pricing &amp; FAQ
            </Link>
            <Link href="/support" className="hover:text-[var(--paper)]">
              Support
            </Link>
            <Link href="/privacy" className="hover:text-[var(--paper)]">
              Privacy
            </Link>
            <a href={SITE.repoUrl} className="hover:text-[var(--paper)]" target="_blank" rel="noopener noreferrer">
              GitHub
            </a>
          </div>
        </div>
      </footer>
    </div>
  );
}

/**
 * The primary marketing CTA: download the app.
 *
 * This used to read "Buy · $29" and open checkout, which asked for money before the
 * visitor had seen the app run on their own data. Every marketing surface now
 * hands over the build; the purchase is asked for by the in-app licence gate
 * when the 14-day trial ends. External link (GitHub Releases) so it downloads
 * directly.
 */
export function DownloadLink({ className = "", label }: { className?: string; label?: string }) {
  const text = label ?? "Download for macOS";
  return (
    <a
      href={primaryCtaHref()}
      target="_blank"
      rel="noopener noreferrer"
      className={`inline-flex items-center gap-1.5 rounded-full bg-[var(--jade)] px-4 py-2 text-sm font-medium text-[var(--on-jade)] transition hover:brightness-105 ${className}`}
    >
      {text}
      <ArrowUpRight size={15} />
    </a>
  );
}
