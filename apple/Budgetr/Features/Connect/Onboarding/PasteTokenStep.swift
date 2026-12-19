import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Step 4: paste the token and connect.
///
/// The clipboard is never read silently. `hasStrings` (which iOS answers
/// without the paste prompt) only decides whether to point at the Paste
/// control; the text itself arrives through the system `PasteButton`, which
/// the user taps. A token that obviously isn't one is caught before any network
/// call (`TokenCheck`); SimpleFIN's own errors are shown verbatim, with what to
/// do next (`ConnectRecovery`).
struct PasteTokenStep: View {
    @Binding var token: String
    let onNewToken: () -> Void
    let onConnected: (_ connectionId: String, _ firstSyncMessage: String?) -> Void

    @EnvironmentObject private var connect: ConnectModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var stage: BankConnectStage?
    @State private var error: String?
    @State private var failure: BankSourceError?
    @State private var clipboardHasText = false
    @State private var checked = false
    @FocusState private var fieldFocused: Bool

    private var check: TokenCheck { TokenCheck.evaluate(token) }
    private var working: Bool { stage != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(title: OnboardingStep.paste.title,
                       lede: "Paste the setup token you copied from SimpleFIN Bridge, then connect.")
            fieldRow
            if clipboardHasText && token.isEmpty && !working {
                NoteRow(symbol: "doc.on.clipboard", text: "There's text on your clipboard. Tap Paste to use it.", tint: T.brass)
            }
            validation
            if let error {
                ErrorBlock(message: error, advice: ConnectRecovery.advice(for: failure))
                if ConnectRecovery.needsNewToken(failure) {
                    PillButton(title: "Make a new token", systemImage: "arrow.uturn.backward", action: onNewToken)
                }
            }
            connectButton
            if let stage { StageLine(stage: stage) }
            NoteRow(symbol: "lock.shield", text: "The access key SimpleFIN returns is saved in this iPhone's Keychain. budgetr talks to SimpleFIN directly.")
        }
        .animation(M.settle, value: error)
        .animation(M.settle, value: stage)
        .onAppear(perform: lookAtClipboard)
        .onChange(of: scenePhase) { _, phase in if phase == .active { lookAtClipboard() } }
        .onChange(of: token) { _, _ in
            checked = false
            if !working { error = nil; failure = nil }
        }
    }

    // ── Pieces ───────────────────────────────────────────────────────

    private var fieldRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("SimpleFIN setup token")
            HStack(alignment: .top, spacing: 8) {
                field
                PasteButton(payloadType: String.self) { strings in
                    guard let first = strings.first else { return }
                    token = first.trimmingCharacters(in: .whitespacesAndNewlines)
                    Haptics.tap()
                }
                .labelStyle(.titleOnly)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .tint(T.panel2)
                .disabled(working)
                .accessibilityLabel("Paste setup token")
            }
        }
    }

    private var field: some View {
        TextField("Setup token", text: $token, axis: .vertical)
            .font(F.mono(13))
            .foregroundStyle(T.paper)
            .lineLimit(1...4)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .focused($fieldFocused)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(T.panel))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(T.line, lineWidth: 0.75))
            .disabled(working)
            .accessibilityLabel("SimpleFIN setup token")
            .accessibilityHint("Paste the token from SimpleFIN Bridge.")
            .onSubmit(submit)
    }

    @ViewBuilder
    private var validation: some View {
        if case .invalid(let why) = check, checked || token.count > 12, error == nil {
            NoteRow(symbol: "exclamationmark.triangle", text: why, tint: T.brass)
        } else if check == .looksValid, error == nil, !working {
            NoteRow(symbol: "checkmark.circle", text: "That looks like a setup token.")
        }
    }

    private var connectButton: some View {
        PillButton(title: working ? "Connecting…" : "Connect", systemImage: working ? nil : "link", role: .primary, action: submit)
            .disabled(working || check == .empty)
            .opacity(working || check == .empty ? 0.45 : 1)
            .accessibilityHint(working ? "Connecting to SimpleFIN." : "Claims the token and fetches your accounts.")
    }

    // ── Actions ──────────────────────────────────────────────────────

    private func lookAtClipboard() {
        #if canImport(UIKit)
        clipboardHasText = UIPasteboard.general.hasStrings
        #endif
    }

    private func submit() {
        guard !working else { return }
        checked = true
        guard check == .looksValid else {
            Haptics.warning()
            return
        }
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        fieldFocused = false
        error = nil
        failure = nil
        stage = .claiming
        Task {
            let result = await connect.connect(setupToken: value, provider: .simplefin) { stage = $0 }
            stage = nil
            switch result {
            case .failed(let why):
                error = why
                failure = connect.lastFailure
                Haptics.error()
            case .connected(let id, let message):
                Haptics.success()
                onConnected(id, message)
            }
        }
    }
}

/// "Claiming token…" and so on, with a spinner.
private struct StageLine: View {
    let stage: BankConnectStage

    static func text(_ stage: BankConnectStage) -> String {
        switch stage {
        case .claiming: return "Claiming token…"
        case .saving: return "Saving key…"
        case .fetching: return "Fetching 90 days…"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().tint(T.jade).controlSize(.small)
            Text(Self.text(stage))
                .font(F.body(13))
                .foregroundStyle(T.muted)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.text(stage))
        .accessibilityAddTraits(.updatesFrequently)
    }
}
