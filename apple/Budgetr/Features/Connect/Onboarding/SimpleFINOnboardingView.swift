import SwiftUI

/// Connecting a bank through SimpleFIN, as five guided steps (see
/// `OnboardingStep`). One screen whose content changes per step, so back is
/// "previous step" until the first, where it leaves the flow.
///
/// Resumable: the step (never the token) is saved on every change, so leaving
/// for SimpleFIN's site in Safari — or the app being killed meanwhile — comes
/// back to the same step. The connect itself is `ConnectModel.connect`; on
/// finishing, the app switches to standalone mode and reloads the companion
/// store, which is when the shell swaps this flow for Today.
struct SimpleFINOnboardingView: View {
    let entry: OnboardingEntry

    @EnvironmentObject private var connect: ConnectModel
    @EnvironmentObject private var companion: CompanionStore
    @Environment(\.dismiss) private var dismiss

    @State private var progress: OnboardingProgress
    @State private var token = ""
    @State private var firstSyncMessage: String?
    @State private var browser: BrowserPage?
    @State private var finishing = false

    init(entry: OnboardingEntry) {
        self.entry = entry
        _progress = State(initialValue: OnboardingProgress.load(entry) ?? OnboardingProgress(entry: entry))
    }

    var body: some View {
        BScreen(entry == .addBank ? "Add a bank" : "Connect your bank", eyebrow: eyebrow) {
            ProgressDots(index: progress.position.index, count: progress.position.count)
            stepContent
                .id(progress.step)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
        }
        .animation(M.settle, value: progress.step)
        .navigationBarBackButtonHidden(true)
        .toolbar { backButton }
        .browserSheet($browser)
        .onChange(of: progress) { _, next in next.save() }
        .interactiveDismissDisabled(progress.step == .connected)
    }

    private var eyebrow: String {
        let p = progress.position
        return "SimpleFIN · Step \(p.index + 1) of \(p.count)"
    }

    @ViewBuilder
    private var stepContent: some View {
        switch progress.step {
        case .intro:
            IntroStep(openSite: { open(SimpleFINLinks.bridge) }, onContinue: advance)
        case .account:
            AccountStep(openSite: { open(SimpleFINLinks.bridge) }, onContinue: advance)
        case .token:
            TokenStep(openSite: { open(SimpleFINLinks.createToken) }, onContinue: advance)
        case .paste:
            PasteTokenStep(token: $token, onNewToken: { go(.token) }, onConnected: connected)
        case .connected:
            ConnectedStep(
                connectionId: progress.connectionId ?? "",
                firstSyncMessage: firstSyncMessage,
                finishTitle: entry == .firstRun ? "Go to Today" : "Done",
                finishing: finishing,
                onFinish: finish
            )
        }
    }

    @ToolbarContentBuilder
    private var backButton: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            if progress.step != .connected {
                Button {
                    Haptics.tap()
                    back()
                } label: {
                    Label(progress.previous == nil ? (entry == .addBank ? "Cancel" : "Back") : "Back",
                          systemImage: "chevron.left")
                        .labelStyle(.titleAndIcon)
                        .font(F.medium(15))
                }
                .accessibilityLabel(progress.previous.map { "Back to \($0.title)" } ?? "Leave bank setup")
            }
        }
    }

    // ── Navigation ───────────────────────────────────────────────────

    private func open(_ url: URL) {
        Haptics.tap()
        browser = BrowserPage(url: url)
    }

    private func advance() {
        guard let next = progress.next else { return }
        Haptics.tap()
        go(next)
    }

    private func go(_ step: OnboardingStep) {
        progress.step = step
    }

    private func back() {
        if let previous = progress.previous {
            go(previous)
        } else {
            OnboardingProgress.clear(entry)
            dismiss()
        }
    }

    private func connected(_ connectionId: String, _ message: String?) {
        token = ""
        firstSyncMessage = message
        progress.connectionId = connectionId
        progress.step = .connected
    }

    /// Standalone from here on; reloading the store rebuilds the summary from
    /// what the first sync brought in (the bank fetch inside is throttled, so it
    /// doesn't ask SimpleFIN again).
    private func finish() {
        guard !finishing else { return }
        finishing = true
        Haptics.success()
        Task {
            AppMode.standalone.save()
            await companion.reloadMode()
            // Cleared only now: until the store is standalone, the shell keeps
            // showing this flow rather than the ledger screens underneath.
            OnboardingProgress.clear(entry)
            connect.reload()
            finishing = false
            dismiss()
        }
    }
}

#Preview {
    NavigationStack { SimpleFINOnboardingView(entry: .firstRun) }
        .environmentObject(ConnectModel.preview([]))
        .environmentObject(CompanionStore())
        .preferredColorScheme(.dark)
}
