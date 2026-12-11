import SwiftUI

/// More → Data & privacy (standalone): what is kept where, and erasing it all.
struct DataPrivacySection: View {
    @EnvironmentObject private var connect: ConnectModel
    @EnvironmentObject private var companion: CompanionStore

    @State private var confirming = false
    @State private var erasing = false
    @State private var problems: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Data & privacy")
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Self.facts, id: \.text) { fact in
                        NoteRow(symbol: fact.symbol, text: fact.text, tint: fact.tint)
                    }
                }
            }
            PillButton(title: erasing ? "Erasing…" : "Disconnect all banks and erase data on this iPhone",
                       systemImage: erasing ? nil : "trash", role: .destructive) {
                Haptics.warning()
                confirming = true
            }
            .disabled(erasing)
            .accessibilityHint("Asks for confirmation first.")
            if !problems.isEmpty {
                ErrorBlock(message: "Erased, with problems:", advice: problems.joined(separator: " "))
            }
        }
        .confirmationDialog("Erase everything on this iPhone?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Disconnect and erase", role: .destructive, action: erase)
        } message: {
            Text("Every bank connection is disconnected and its saved key removed from the Keychain. Your accounts, transactions, categories, budgets and shared expenses are deleted from this iPhone, and budgetr goes back to its first screen. This can't be undone. Your SimpleFIN and Plaid accounts themselves aren't closed.")
        }
    }

    private struct Fact { let symbol: String; let text: String; var tint: Color = T.jade }

    private static let facts: [Fact] = [
        Fact(symbol: "key", text: "Bank access keys (SimpleFIN access URLs, Plaid tokens and your Plaid keys) are in this iPhone's Keychain, this device only. They aren't synced to iCloud or included in backups to other devices."),
        Fact(symbol: "internaldrive", text: "Your ledger (accounts, transactions, categories, budgets) is a database on this iPhone. Summaries and shared expenses are files beside it, unreadable while the phone is locked and left out of backups."),
        Fact(symbol: "arrow.left.arrow.right", text: "budgetr talks to your bank service (SimpleFIN or Plaid) directly. There's no budgetr server in between, and no analytics or tracking."),
        Fact(symbol: "building.columns", text: "Your bank service keeps its own copy under its own terms. Disconnecting here doesn't close your SimpleFIN or Plaid account.", tint: T.muted),
    ]

    private func erase() {
        erasing = true
        Haptics.error()
        let report = StandaloneDataEraser.live(manager: BankRegistration.manager).eraseAll()
        // Also forgets a Mac pairing, if one was ever made on this phone.
        companion.unpair()
        Task {
            await companion.reloadMode()
            connect.reload()
            problems = report.problems
            erasing = false
        }
    }
}

extension StandaloneDataEraser {
    /// The app's stores: every bank credential service in the Keychain, the
    /// shared Core Data container, the shared-expense file, and the caches.
    static func live(manager: BankConnectionManaging?) -> StandaloneDataEraser {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let files = [
            support?.appendingPathComponent("standalone-summary.json"),
            support?.appendingPathComponent("companion-summary.json"),
            support?.appendingPathComponent("standalone-shared.json"),
            caches?.appendingPathComponent("budgetr-category-cache.json"),
        ].compactMap { $0 }
        return StandaloneDataEraser(
            manager: manager,
            credentialSweeps: [
                { try KeychainSweep.deleteAll(service: KeychainSimpleFINCredentialStore.defaultService) },
                { try KeychainSweep.deleteAll(service: KeychainPlaidCredentialStore.itemService) },
                { try KeychainSweep.deleteAll(service: KeychainPlaidCredentialStore.keysService) },
            ],
            container: PersistenceController.shared.container,
            // The live instance the summary provider reads (it caches in
            // memory), so the rebuilt summary loses shared expenses at once.
            sharedStore: (CompanionStore.standaloneOpApplier as? StandaloneOpApplier)?.store ?? FileSharedLedgerStore(),
            // Category rules and "Suggested" markers (cached in memory too).
            storeResets: [{ try CategoriseRuntime.store.save(CategoryRuleState()) }],
            files: files)
    }
}
