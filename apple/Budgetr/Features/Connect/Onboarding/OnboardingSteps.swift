import SwiftUI

// Steps 1–3: what SimpleFIN is, setting it up on its site, making a token.
// Facts are kept to what SimpleFIN states on its own site; for anything more
// the steps link there.

/// Step 1, first run only.
struct IntroStep: View {
    let openSite: () -> Void
    let onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(
                title: OnboardingStep.intro.title,
                lede: "budgetr can sync your banks straight to this iPhone through SimpleFIN Bridge. No Mac needed."
            )
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    NoteRow(symbol: "creditcard", text: Copy.cost, tint: T.brass)
                    NoteRow(symbol: "eye", text: Copy.sees)
                    NoteRow(symbol: "eye.slash", text: Copy.neverSees)
                    NoteRow(symbol: "lock.iphone", text: Copy.stays)
                    NoteRow(symbol: "clock", text: Copy.cadence, tint: T.muted)
                }
            }
            PillButton(title: "Continue", systemImage: "arrow.right", role: .primary, action: onContinue)
            Button("Read about SimpleFIN Bridge", action: openSite)
                .font(F.medium(13.5))
                .foregroundStyle(T.jade)
                .frame(maxWidth: .infinity)
                .accessibilityHint("Opens SimpleFIN Bridge in a browser inside budgetr.")
        }
    }

    enum Copy {
        static let cost = "SimpleFIN Bridge is a separate, paid service. You subscribe to it directly (about $1.50 a month or $15 a year); budgetr doesn't sell it."
        static let sees = "budgetr reads the accounts, balances and transactions SimpleFIN shares. Read-only: it can't move money."
        static let neverSees = "budgetr never sees your bank passwords. You sign in to your banks on SimpleFIN's site."
        static let stays = "The access key stays in this iPhone's Keychain and your data stays on this iPhone. There's no budgetr server in between."
        static let cadence = "SimpleFIN refreshes about once a day. How much history arrives depends on your bank."
    }
}

/// Step 2: SimpleFIN account, subscription, banks.
struct AccountStep: View {
    let openSite: () -> Void
    let onContinue: () -> Void

    static let instructions = [
        "Open SimpleFIN Bridge and create an account, or sign in if you already have one.",
        "Start your subscription there. SimpleFIN bills you directly.",
        "Connect each bank you want in budgetr. You sign in to your bank on SimpleFIN's site, never in budgetr.",
        "When your banks show as connected, close the browser to come back here.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(
                title: OnboardingStep.account.title,
                lede: "This happens on SimpleFIN's site. budgetr stays open underneath."
            )
            NumberedSteps(items: Self.instructions)
            OpenSiteButton(title: "Open SimpleFIN Bridge", action: openSite)
            PillButton(title: "My banks are connected", systemImage: "arrow.right", role: .primary, action: onContinue)
            NoteRow(symbol: "info.circle", text: "Already set up on SimpleFIN? Skip ahead with the button above.", tint: T.muted)
        }
    }
}

/// Step 3: the one-time setup token.
struct TokenStep: View {
    let openSite: () -> Void
    let onContinue: () -> Void

    static let instructions = [
        "Open SimpleFIN Bridge's setup-token page (the button below goes straight there).",
        "Create a new setup token and copy it. It's one long line of letters and numbers.",
        "Close the browser and paste the token on the next step.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(
                title: OnboardingStep.token.title,
                lede: "The setup token is how budgetr gets read access to the banks you connected."
            )
            NumberedSteps(items: Self.instructions)
            OpenSiteButton(title: "Open the setup-token page", action: openSite)
            PillButton(title: "I've copied my token", systemImage: "arrow.right", role: .primary, action: onContinue)
            VStack(alignment: .leading, spacing: 10) {
                NoteRow(symbol: "1.circle", text: "A setup token can be claimed only once. If budgetr says it was already used, create a new one. That's normal.", tint: T.brass)
                NoteRow(symbol: "hand.raised", text: "Treat the token like a password until it's used: anyone who claims it first can read those accounts.", tint: T.muted)
            }
        }
    }
}
