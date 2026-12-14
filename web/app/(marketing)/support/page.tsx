import type { Metadata } from "next";
import Link from "next/link";
import { Mail } from "lucide-react";
import { Card } from "@/components/ui/card";
import { SITE } from "@/lib/site";

export const metadata: Metadata = {
  title: "Support — budgetr",
  description: "Get help with budgetr on iPhone, iPad and Mac.",
};

// The App Store listing's Support URL points here. Apple checks that the page
// offers a real way to reach someone, so the email stays at the top.
const FAQ = [
  {
    q: "How do I connect my bank on iPhone?",
    a: "Open budgetr and choose “Connect your bank”. The app walks you through SimpleFIN Bridge, a separate paid service you subscribe to directly: create an account there, add your banks, then paste the setup token it gives you into budgetr. If you have your own Plaid developer keys, choose “Use Plaid instead”.",
  },
  {
    q: "How do I pair my iPhone with budgetr on my Mac?",
    a: "On the iPhone choose “Pair with your Mac”, then scan the pairing code shown by budgetr on your Mac. The phone then shows the same numbers as the Mac, end-to-end encrypted.",
  },
  {
    q: "Can I try it without connecting a bank?",
    a: "Yes. On the iPhone, open “Pair with your Mac” and tap “Look around with sample data”. The sample data is clearly marked and can be removed in one tap.",
  },
  {
    q: "A bank stopped updating. What do I do?",
    a: "Banks occasionally ask you to sign in again. budgetr shows a notice when that happens; open it and follow the steps to reconnect through your bank service.",
  },
  {
    q: "How do I delete my data?",
    a: "On iPhone and iPad, go to More → Data & privacy and choose “Disconnect all banks and erase data on this iPhone”. This removes every connection, the saved keys and the ledger from the device. It does not close your SimpleFIN or Plaid account.",
  },
  {
    q: "I bought the Mac app. Where is my license key?",
    a: "It is in the receipt email from our payment provider. If you can't find it, email us from the address you purchased with.",
  },
];

export default function SupportPage() {
  return (
    <main className="mx-auto max-w-3xl px-5 py-16 sm:px-8">
      <div className="text-center">
        <p className="eyebrow">Support</p>
        <h1 className="display-1 mt-3 font-display text-4xl sm:text-5xl">How can we help?</h1>
        <p className="mx-auto mt-4 max-w-lg text-[var(--muted)]">
          Email us and a person will reply. Include the device you are on and what you were doing
          when it went wrong.
        </p>
      </div>

      <Card className="mx-auto mt-10 max-w-md p-6 text-center">
        <a
          href={`mailto:${SITE.supportEmail}`}
          className="mx-auto flex w-fit items-center gap-2 rounded-full bg-[var(--jade)] px-5 py-2.5 text-sm font-medium text-[var(--on-jade)] transition hover:brightness-105"
        >
          <Mail size={16} />
          {SITE.supportEmail}
        </a>
        <p className="mt-4 text-xs text-[var(--muted)]">
          Never send bank passwords, access keys or setup tokens by email. We will not ask for them.
        </p>
      </Card>

      <h2 className="mt-16 font-display text-2xl">Common questions</h2>
      <div className="mt-4 divide-y divide-[var(--line)] border-y border-line">
        {FAQ.map((item) => (
          <div key={item.q} className="py-5">
            <h3 className="font-medium text-[var(--paper)]">{item.q}</h3>
            <p className="mt-2 text-sm leading-relaxed text-[var(--muted)]">{item.a}</p>
          </div>
        ))}
      </div>

      <p className="mt-8 text-sm text-[var(--muted)]">
        Setting up the Mac app? See{" "}
        <Link href="/getting-started" className="text-[var(--brass)] hover:underline">
          Getting Started
        </Link>
        . How we handle your data:{" "}
        <Link href="/privacy" className="text-[var(--brass)] hover:underline">
          Privacy Policy
        </Link>
        .
      </p>
    </main>
  );
}
