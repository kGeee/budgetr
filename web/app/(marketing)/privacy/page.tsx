import type { Metadata } from "next";
import { SITE } from "@/lib/site";

export const metadata: Metadata = {
  title: "Privacy Policy — budgetr",
  description: "What budgetr keeps on your device, what leaves it, and where it goes.",
};

// The App Store listing's Privacy Policy URL points here, so this page has to
// stay true to apple/Budgetr/Support/PrivacyInfo.xcprivacy and the app's own
// Data & privacy screen. Change one, check the others. Bump UPDATED with any
// change to the text.
const UPDATED = "December 12, 2026";

const SECTIONS: { title: string; body: (string | string[])[] }[] = [
  {
    title: "The short version",
    body: [
      "budgetr does not collect your financial data. There is no budgetr account, and the apps contain no advertising and no tracking. Your accounts, transactions and budgets are stored on your own device.",
    ],
  },
  {
    title: "What stays on your device",
    body: [
      "On iPhone and iPad, your accounts, transactions, categories, budgets and shared expenses are stored in a database on the device. Bank access keys (SimpleFIN access URLs, Plaid tokens and your Plaid keys) are stored in the device Keychain and are not synced to iCloud.",
      "On the Mac, everything is stored in a local database on your machine. Your Plaid keys are stored encrypted on your Mac.",
    ],
  },
  {
    title: "What leaves your device, and where it goes",
    body: [
      "Data leaves your device only to reach a service acting on your request:",
      [
        "Your bank service. When you connect a bank, the app talks directly to the service you chose (SimpleFIN Bridge, or Plaid with your own keys) to fetch your accounts and transactions. There is no budgetr server in between. Those services hold your data under their own terms and privacy policies.",
        "Market data. If you hold investments, ticker symbols are sent to market-data providers such as Yahoo Finance to fetch public prices. They receive the symbols, not your balances. If you add your own key for a provider such as Alpaca or Finnhub, requests are made under your account with that provider.",
        "Pairing an iPhone with your Mac. A summary of your finances passes through a relay server so the phone can show the same numbers. It is end-to-end encrypted between your devices, and the relay cannot read it.",
      ],
    ],
  },
  {
    title: "Camera",
    body: [
      "On iPhone, the camera is used to scan your Mac's pairing code and to photograph receipts for splitting a bill. Photos are read on the device and are not uploaded.",
    ],
  },
  {
    title: "This website",
    body: [
      "This site uses Vercel Web Analytics to count page views. It sets no cookies and does not identify individual visitors. Like any web host, ours processes your IP address to serve the page.",
      "Purchases are handled by Whop, our payment provider. Whop collects your payment details and email address under its own privacy policy; we receive your email address and order details so we can issue your license and answer support requests. We never see your card number.",
    ],
  },
  {
    title: "Deleting your data",
    body: [
      "On iPhone and iPad, More → Data & privacy disconnects every bank, removes the saved keys and deletes all budgetr data from the device. On the Mac, your data is a file on your own machine, and you can erase it from Settings.",
      "Disconnecting in budgetr does not close your SimpleFIN or Plaid account. To do that, contact that service.",
    ],
  },
  {
    title: "Children",
    body: ["budgetr is not directed at children under 13, and we do not knowingly collect information from them."],
  },
  {
    title: "Changes",
    body: ["If this policy changes, the new version will be posted on this page with a new date."],
  },
];

export default function PrivacyPage() {
  return (
    <main className="mx-auto max-w-3xl px-5 py-16 sm:px-8">
      <p className="eyebrow">Privacy</p>
      <h1 className="display-1 mt-3 font-display text-4xl sm:text-5xl">Privacy Policy</h1>
      <p className="mt-4 text-sm text-[var(--muted)]">
        Last updated {UPDATED}. Covers the budgetr apps for iPhone, iPad and Mac, and this website.
      </p>

      <div className="mt-10 space-y-10">
        {SECTIONS.map((section) => (
          <section key={section.title}>
            <h2 className="font-display text-2xl">{section.title}</h2>
            <div className="mt-3 space-y-3 text-[15px] leading-relaxed text-[var(--paper)]/85">
              {section.body.map((block, i) =>
                Array.isArray(block) ? (
                  <ul key={i} className="list-disc space-y-2 pl-5 marker:text-[var(--brass)]">
                    {block.map((item) => (
                      <li key={item}>{item}</li>
                    ))}
                  </ul>
                ) : (
                  <p key={i}>{block}</p>
                ),
              )}
            </div>
          </section>
        ))}

        <section>
          <h2 className="font-display text-2xl">Contact</h2>
          <p className="mt-3 text-[15px] leading-relaxed text-[var(--paper)]/85">
            Questions about this policy:{" "}
            <a href={`mailto:${SITE.supportEmail}`} className="text-[var(--brass)] hover:underline">
              {SITE.supportEmail}
            </a>
            .
          </p>
        </section>
      </div>
    </main>
  );
}
