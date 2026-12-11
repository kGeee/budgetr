import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Connect a bank through SimpleFIN: get a setup token on SimpleFIN's site,
/// paste it, connect. Errors are shown verbatim (`BankSourceError.userMessage`).
///
/// On success the app switches to standalone mode and reloads the companion
/// store, so the next screen is the normal app.
struct SimpleFINConnectView: View {
    @EnvironmentObject private var connect: ConnectModel
    @EnvironmentObject private var companion: CompanionStore
    @Environment(\.dismiss) private var dismiss

    @State private var token = ""
    @State private var working = false
    @State private var error: String?

    static let createTokenURL = URL(string: "https://bridge.simplefin.org/simplefin/create")!

    private var trimmed: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSubmit: Bool { !trimmed.isEmpty && !working }

    var body: some View {
        BScreen("Connect your bank", eyebrow: "SimpleFIN") {
            explainer.rise(0)
            tokenField.rise(1)
            if let error {
                ErrorLine(text: error).transition(.opacity)
            }
            connectButton.rise(2)
            if working {
                WorkingLine().transition(.opacity)
            }
            privacyNote.rise(3)
        }
        .animation(M.settle, value: error)
        .animation(M.settle, value: working)
    }

    // ── Pieces ───────────────────────────────────────────────────────

    private var explainer: some View {
        Card(padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Bring your banks to this iPhone.")
                    .font(F.display(22))
                    .foregroundStyle(T.paper)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Connect your banks on SimpleFIN's site, then paste the one-time setup token here.")
                    .font(F.body(13.5))
                    .foregroundStyle(T.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Text("SimpleFIN is a paid service you subscribe to directly; budgetr doesn't sell it.")
                    .font(F.body(13.5))
                    .foregroundStyle(T.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Link(destination: Self.createTokenURL) {
                    HStack(spacing: 6) {
                        Text("Get a setup token").font(F.semibold(14))
                        Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(T.jade)
                }
                .padding(.top, 2)
            }
        }
    }

    private var tokenField: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("SimpleFIN setup token")
            HStack(alignment: .top, spacing: 8) {
                field
                PasteChip { pasted in
                    token = pasted
                    error = nil
                }
            }
        }
    }

    private var field: some View {
        TextField("Paste the setup token from SimpleFIN", text: $token, axis: .vertical)
            .font(F.mono(13))
            .foregroundStyle(T.paper)
            .lineLimit(1...4)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(T.panel))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(T.line, lineWidth: 0.75))
            .disabled(working)
    }

    private var connectButton: some View {
        PillButton(title: working ? "Connecting…" : "Connect", systemImage: working ? nil : "link", role: .primary) {
            submit()
        }
        .disabled(!canSubmit)
        .opacity(canSubmit ? 1 : 0.45)
    }

    private var privacyNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield")
                .foregroundStyle(T.jade)
                .font(.system(size: 14, weight: .medium))
            Text("The access key SimpleFIN returns stays in this iPhone's Keychain. budgetr talks to SimpleFIN directly — no budgetr server in between.")
                .font(F.body(12))
                .foregroundStyle(T.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // ── Action ───────────────────────────────────────────────────────

    private func submit() {
        guard canSubmit else { return }
        let value = trimmed
        working = true
        error = nil
        Task {
            let result = await connect.connect(setupToken: value, provider: .simplefin)
            switch result {
            case .failed(let why):
                working = false
                error = why
                Haptics.error()
            case .connected:
                Haptics.success()
                AppMode.standalone.save()
                await companion.reloadMode()
                working = false
                token = ""
                dismiss()
            }
        }
    }
}

/// Fills the field from the clipboard.
private struct PasteChip: View {
    let onPaste: (String) -> Void

    var body: some View {
        Button {
            Haptics.tap()
            if let text = Self.clipboard(), !text.isEmpty { onPaste(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        } label: {
            Text("Paste")
                .font(F.semibold(13.5))
                .foregroundStyle(T.paper)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(T.panel2))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(T.line, lineWidth: 0.75))
        }
        .buttonStyle(.pressScale)
        .accessibilityLabel("Paste setup token")
    }

    private static func clipboard() -> String? {
        #if canImport(UIKit)
        return UIPasteboard.general.string
        #elseif canImport(AppKit)
        return NSPasteboard.general.string(forType: .string)
        #else
        return nil
        #endif
    }
}

private struct ErrorLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(T.coral)
            Text(text)
                .font(F.body(13))
                .foregroundStyle(T.coral)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WorkingLine: View {
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().tint(T.jade).controlSize(.small)
            Text("Claiming your token and fetching accounts…")
                .font(F.body(12.5))
                .foregroundStyle(T.muted)
        }
        .frame(maxWidth: .infinity)
    }
}

#Preview {
    NavigationStack { SimpleFINConnectView() }
        .environmentObject(ConnectModel.preview([]))
        .environmentObject(CompanionStore())
        .preferredColorScheme(.dark)
}
