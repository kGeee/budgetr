import SwiftUI

/// Settings → Connections: each bank connection with its health and a manual
/// refresh, adding another, disconnecting; and the Standalone / Paired switch.
struct ConnectionsSection: View {
    @EnvironmentObject private var connect: ConnectModel
    @EnvironmentObject private var companion: CompanionStore

    @State private var adding = false
    @State private var addingPlaid = false
    @State private var pendingRemoval: BankConnection?
    @State private var removalError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            connectionsGroup
            ModeSwitchCard()
        }
        .onAppear { connect.reload() }
        // A refresh may have changed health and last-sync times.
        .onChange(of: companion.lastSyncAt) { _, _ in connect.reload() }
        .sheet(isPresented: $adding) {
            NavigationStack { SimpleFINOnboardingView(entry: connect.hasConnections ? .addBank : .firstRun) }
                .environmentObject(connect)
                .environmentObject(companion)
                .bSheet([.large])
        }
        .sheet(isPresented: $addingPlaid) {
            NavigationStack { PlaidConnectView() }
                .environmentObject(connect)
                .environmentObject(companion)
                .bSheet([.large])
        }
        .confirmationDialog(
            "Disconnect \(pendingRemoval?.displayName ?? "this bank")?",
            isPresented: removalBinding,
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { connection in
            Button("Disconnect", role: .destructive) { disconnect(connection) }
        } message: { connection in
            Text(Self.removalMessage(connection.provider))
        }
        .alert("Couldn't disconnect", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(removalError ?? "")
        }
    }

    private var connectionsGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Connections")
            Card(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(connect.connections) { connection in
                        ConnectionRow(
                            connection: connection,
                            note: connect.notes[connection.id],
                            refreshing: connect.refreshing.contains(connection.id),
                            onRefresh: { refresh(connection) },
                            onDisconnect: {
                                Haptics.warning()
                                pendingRemoval = connection
                            }
                        )
                    }
                    addRow
                    if BankRegistration.plaid != nil { addPlaidRow }
                }
            }
            if let note = footer {
                Text(note)
                    .font(F.body(11.5))
                    .foregroundStyle(connect.loadError == nil ? T.faint : T.coral)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: String? {
        if let loadError = connect.loadError { return loadError }
        if !connect.isAvailable { return ConnectModel.unavailableMessage }
        if connect.connections.isEmpty {
            return "No banks connected yet. Connect one through SimpleFIN Bridge to sync it straight to this iPhone."
        }
        return "Banks refresh when you open budgetr and in the background when iOS allows, at most once an hour per connection. SimpleFIN itself updates about once a day."
    }

    private var addRow: some View {
        addButton(connect.hasConnections ? "Add another bank" : "Connect your bank", symbol: "plus") { adding = true }
    }

    private var addPlaidRow: some View {
        addButton("Add a bank with Plaid", symbol: "key") { addingPlaid = true }
    }

    static func removalMessage(_ provider: BankProviderKind) -> String {
        switch provider {
        case .simplefin:
            return "This iPhone forgets the SimpleFIN access key and removes this connection's accounts and transactions from the device. Your SimpleFIN account isn't touched."
        case .plaid:
            return "This iPhone removes the bank from your Plaid account, forgets its access token, and removes its accounts and transactions from the device."
        }
    }

    private func addButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(T.jade)
                    .accessibilityHidden(true)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(T.jade.opacity(0.12)))
                Text(title)
                    .font(F.medium(14.5))
                    .foregroundStyle(T.paper)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(T.faint)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .accessibilityLabel(title)
    }

    private var removalBinding: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { removalError != nil }, set: { if !$0 { removalError = nil } })
    }

    private func refresh(_ connection: BankConnection) {
        Haptics.thud()
        Task {
            await connect.refresh(connection.id)
            // Rebuild the on-device summary from whatever landed. The bank
            // refresh inside is throttled, so this doesn't fetch twice.
            await companion.refresh()
        }
    }

    private func disconnect(_ connection: BankConnection) {
        pendingRemoval = nil
        if let failure = connect.disconnect(connection.id) {
            Haptics.error()
            removalError = failure
        } else {
            Haptics.success()
            Task { await companion.refresh() }
        }
    }
}

/// One connection: name, provider and accounts, health, last sync, actions.
private struct ConnectionRow: View {
    let connection: BankConnection
    let note: String?
    let refreshing: Bool
    let onRefresh: () -> Void
    let onDisconnect: () -> Void

    private var healthy: Bool { connection.status == .active }
    private var healthText: String {
        healthy ? "Healthy" : (BankConnection.describe(error: connection.lastError) ?? "Needs attention")
    }
    private var subtitle: String {
        let provider = BankRefreshCoordinator.providerName(connection.provider)
        let n = connection.accountCount
        return "\(provider) · \(n) \(n == 1 ? "account" : "accounts")"
    }
    private var lastSync: String { "Last sync \(CompanionFormat.ago(connection.lastSyncAt))" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            health
            if let note {
                Text(note)
                    .font(F.body(12))
                    .foregroundStyle(T.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
        .padding(14)
        .overlay(alignment: .bottom) { Hairline() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "building.columns")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(T.brass)
                .accessibilityHidden(true)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(T.brass.opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(connection.displayName)
                    .accessibilityAddTraits(.isHeader)
                    .font(F.medium(14.5))
                    .foregroundStyle(T.paper)
                    .lineLimit(1)
                Text(subtitle)
                    .font(F.mono(11.5))
                    .foregroundStyle(T.muted)
            }
            Spacer()
        }
    }

    private var health: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Circle()
                    .fill(healthy ? T.jade : T.coral)
                    .frame(width: 7, height: 7)
                    .padding(.top, 5)
                Text(healthText)
                    .font(F.body(12.5))
                    .foregroundStyle(healthy ? T.muted : T.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(lastSync)
                .font(F.mono(11.5))
                .foregroundStyle(T.faint)
                .padding(.leading, 13)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(healthy ? "Healthy" : "Needs attention: \(healthText)"). Last sync \(CompanionFormat.ago(connection.lastSyncAt)).")
    }

    private var actions: some View {
        HStack(spacing: 8) {
            chip(refreshing ? "Refreshing…" : "Refresh", symbol: "arrow.clockwise", tint: T.paper, action: onRefresh)
                .disabled(refreshing)
                .opacity(refreshing ? 0.6 : 1)
                .accessibilityLabel(refreshing ? "Refreshing \(connection.displayName)" : "Refresh \(connection.displayName)")
            chip("Disconnect", symbol: "xmark", tint: T.coral, action: onDisconnect)
                .accessibilityLabel("Disconnect \(connection.displayName)")
            Spacer()
        }
        .padding(.leading, 42)
    }

    private func chip(_ title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(.caption2, weight: .semibold)).accessibilityHidden(true)
                Text(title).font(F.semibold(12.5))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(T.panel2))
            .overlay(Capsule().strokeBorder(T.line, lineWidth: 0.75))
        }
        .buttonStyle(.pressScale)
    }
}

/// Standalone (this iPhone syncs banks itself) vs Paired (the Mac publishes).
struct ModeSwitchCard: View {
    @EnvironmentObject private var companion: CompanionStore
    @State private var mode: AppMode = AppMode.load()

    private static let options: [(label: String, value: AppMode)] = [
        (label: "Standalone", value: .standalone),
        (label: "Paired with Mac", value: .paired),
    ]

    private var explanation: String {
        switch mode {
        case .standalone:
            return "This iPhone syncs your banks itself and builds your numbers on the device. No Mac needed."
        case .paired:
            return "This iPhone shows the numbers budgetr on your Mac publishes, end-to-end encrypted. Bank connections here stay saved but aren't used."
        }
    }

    /// Standalone chosen, but this build can't build the summary on-device yet.
    private var notInEffect: Bool { mode == .standalone && !companion.isStandalone }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Mode")
            Card(padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Segmented(options: Self.options, selection: $mode)
                    Text(explanation)
                        .font(F.body(12.5))
                        .foregroundStyle(T.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if notInEffect {
                        Text("On-device summaries aren't in this build yet, so the app keeps showing your ledger as before.")
                            .font(F.body(12))
                            .foregroundStyle(T.brass)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .onAppear { mode = companion.mode }
        .onChange(of: mode) { _, next in
            guard next != companion.mode else { return }
            next.save()
            Task { await companion.reloadMode() }
        }
    }
}

#Preview {
    ScrollView {
        ConnectionsSection().padding(18)
    }
    .background(T.ink)
    .environmentObject(ConnectModel.preview())
    .environmentObject(CompanionStore())
    .preferredColorScheme(.dark)
}
