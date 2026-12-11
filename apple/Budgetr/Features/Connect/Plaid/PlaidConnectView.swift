import SwiftUI

/// Connect a bank through Plaid with the user's own keys: save the keys once,
/// then "Connect a bank" opens Plaid Hosted Link. On success the app switches
/// to standalone mode and reloads, exactly like the SimpleFIN screen.
struct PlaidConnectView: View {
    @EnvironmentObject private var connect: ConnectModel
    @EnvironmentObject private var companion: CompanionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    @StateObject private var flow = PlaidLinkFlow()
    @State private var keys: PlaidKeys?
    @State private var editingKeys = false

    private let plaid = BankRegistration.plaid

    var body: some View {
        BScreen("Connect with Plaid", eyebrow: "Plaid") {
            if let plaid {
                content(plaid)
            } else {
                Text(ConnectModel.unavailableMessage)
                    .font(F.body(13.5)).foregroundStyle(T.muted).rise(0)
            }
        }
        .onAppear { keys = plaid?.keys() }
        .animation(M.settle, value: flow.step)
        .animation(M.settle, value: editingKeys)
    }

    @ViewBuilder private func content(_ plaid: PlaidConnector) -> some View {
        if keys == nil || editingKeys {
            Card(padding: 18) {
                PlaidKeysForm(plaid: plaid) { saved in
                    keys = saved
                    editingKeys = false
                }
            }
            .rise(0)
        } else if let keys {
            PlaidKeysSummary(keys: keys) { editingKeys = true }.rise(0)
            if let error = flow.error {
                PlaidErrorLine(text: error).transition(.opacity)
            }
            PillButton(title: flow.working ? "Connecting…" : "Connect a bank",
                       systemImage: flow.working ? nil : "link", role: .primary) { start(plaid) }
                .disabled(flow.working)
                .opacity(flow.working ? 0.45 : 1)
                .rise(1)
            if flow.working { PlaidWorkingLine(step: flow.step).transition(.opacity) }
            PlaidPrivacyNote().rise(2)
        }
    }

    private func start(_ plaid: PlaidConnector) {
        Haptics.tap()
        Task {
            let connected = await flow.run(plaid: plaid, connect: connect, auth: webAuthenticationSession)
            guard connected else {
                if flow.error != nil { Haptics.error() }
                return
            }
            Haptics.success()
            AppMode.standalone.save()
            await companion.reloadMode()
            dismiss()
        }
    }
}

/// The saved keys, briefly, with a way to change them.
private struct PlaidKeysSummary: View {
    let keys: PlaidKeys
    let onEdit: () -> Void

    private var maskedClientId: String {
        let id = keys.clientId
        return id.count > 6 ? "••••" + id.suffix(4) : "••••"
    }

    var body: some View {
        Card(padding: 16) {
            HStack(spacing: 12) {
                Image(systemName: "key")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(T.jade)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(T.jade.opacity(0.12)))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Your Plaid keys").font(F.semibold(15)).foregroundStyle(T.paper)
                    Text("\(keys.environment.label) · client \(maskedClientId)")
                        .font(F.mono(11.5)).foregroundStyle(T.muted)
                }
                Spacer()
                Button("Change", action: onEdit)
                    .font(F.semibold(13))
                    .foregroundStyle(T.jade)
                    .buttonStyle(.plain)
            }
        }
    }
}

private struct PlaidWorkingLine: View {
    let step: PlaidLinkFlow.Step

    private var text: String {
        switch step {
        case .opening: return "Opening Plaid…"
        case .finishing: return "Checking with Plaid…"
        case .connecting, .idle: return "Connecting and fetching accounts…"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().tint(T.jade).controlSize(.small)
            Text(text).font(F.body(12.5)).foregroundStyle(T.muted)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct PlaidErrorLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(T.coral)
            Text(text).font(F.body(13)).foregroundStyle(T.coral).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PlaidPrivacyNote: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield").foregroundStyle(T.jade).font(.system(size: 14, weight: .medium))
            Text("Plaid's access token for each bank stays in this iPhone's Keychain. Plaid bills your Plaid account for Production connections; budgetr doesn't.")
                .font(F.body(12))
                .foregroundStyle(T.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#Preview {
    NavigationStack { PlaidConnectView() }
        .environmentObject(ConnectModel.preview([]))
        .environmentObject(CompanionStore())
        .preferredColorScheme(.dark)
}
