import SwiftUI

/// Step 5: what arrived, what happens next, and the way into the app.
///
/// Accounts can be left out here (`LedgerEditing.setAccountExcluded`): out of
/// net worth and the account list, as on the web; transactions still count.
struct ConnectedStep: View {
    let connectionId: String
    let firstSyncMessage: String?
    let finishTitle: String
    let finishing: Bool
    let onFinish: () -> Void

    @EnvironmentObject private var connect: ConnectModel
    @State private var inventory: ConnectionInventory = .empty
    @State private var loaded = false
    @State private var excludeError: String?

    private var editor: LedgerEditing? { CompanionStore.standaloneLedgerEditor }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(title: OnboardingStep.connected.title,
                       lede: inventory.institutionName.map { "budgetr is reading \($0) through SimpleFIN." }
                           ?? "budgetr is reading your banks through SimpleFIN.")
            if let firstSyncMessage {
                NoteRow(symbol: "exclamationmark.triangle", text: firstSyncMessage, tint: T.brass)
            }
            if loaded { AccountsCard(inventory: inventory, canExclude: editor != nil, toggle: toggle) }
            if let excludeError {
                ErrorBlock(message: excludeError)
            }
            Text(ConnectedCopy.history(inventory))
                .font(F.mono(12.5))
                .foregroundStyle(T.muted)
                .fixedSize(horizontal: false, vertical: true)
                .opacity(loaded ? 1 : 0)
            nextUp
            PillButton(title: finishing ? "Opening…" : finishTitle, systemImage: finishing ? nil : "arrow.right", role: .primary, action: onFinish)
                .disabled(finishing)
        }
        .task(id: connectionId) {
            inventory = connect.inventory(connectionId)
            loaded = true
        }
    }

    private var nextUp: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "What happens next")
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    NoteRow(symbol: "sunrise", text: "SimpleFIN refreshes your banks about once a day. budgetr picks that up when you open it, and in the background when iOS allows.")
                    NoteRow(symbol: "arrow.down", text: "Pull down on any screen to check now.")
                    NoteRow(symbol: "hourglass", text: "budgetr asks SimpleFIN at most once an hour per connection, to stay inside SimpleFIN's daily limit.", tint: T.muted)
                    NoteRow(symbol: "plus.circle", text: "Add more banks on SimpleFIN Bridge any time; they appear here after the next refresh.", tint: T.muted)
                }
            }
        }
    }

    private func toggle(_ account: ConnectionInventory.Account, include: Bool) {
        guard let editor else { return }
        do {
            try editor.setAccountExcluded(accountId: account.id, !include)
            if let i = inventory.accounts.firstIndex(where: { $0.id == account.id }) {
                inventory.accounts[i].excluded = !include
            }
            excludeError = nil
            Haptics.tap()
        } catch {
            excludeError = "Couldn't change \(account.name) on this device."
            Haptics.error()
        }
    }
}

/// The accounts found, each with its balance and an include switch.
private struct AccountsCard: View {
    let inventory: ConnectionInventory
    let canExclude: Bool
    let toggle: (ConnectionInventory.Account, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: ConnectedCopy.accountCount(inventory))
            if inventory.accounts.isEmpty {
                EmptyState(symbol: "building.columns", title: "No accounts yet",
                           message: "SimpleFIN didn't send any accounts. Check that your banks show as connected on SimpleFIN Bridge, then pull to refresh later.")
            } else {
                Card(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(inventory.accounts) { account in
                            AccountLine(account: account, canExclude: canExclude) { toggle(account, $0) }
                        }
                    }
                }
                if canExclude {
                    Text("Switch off an account to leave it out of your net worth and account list. Its transactions stay on this iPhone and still count toward spending.")
                        .font(F.body(12))
                        .foregroundStyle(T.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct AccountLine: View {
    let account: ConnectionInventory.Account
    let canExclude: Bool
    let onChange: (Bool) -> Void

    private var balance: String {
        guard let b = account.balance else { return "No balance" }
        let shown = (account.isLiability ? -b : b).money(account.isoCurrencyCode ?? "USD")
        return account.isLiability ? "\(shown) owed" : shown
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(account.name)
                    .font(F.medium(14.5))
                    .foregroundStyle(account.excluded ? T.muted : T.paper)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(ConnectedCopy.typeLabel(account.type)) · \(balance)")
                    .font(F.mono(12))
                    .foregroundStyle(T.muted)
            }
            Spacer(minLength: 8)
            if canExclude {
                Toggle("Include", isOn: Binding(get: { !account.excluded }, set: onChange))
                    .labelsHidden()
                    .tint(T.jade)
                    .accessibilityLabel("Include \(account.name)")
                    .accessibilityValue(account.excluded ? "Left out" : "Included")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { Hairline() }
        .accessibilityElement(children: canExclude ? .contain : .combine)
    }
}
