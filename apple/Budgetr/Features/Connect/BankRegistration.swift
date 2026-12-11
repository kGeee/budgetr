import Foundation

/// The one place the real bank stack is plugged into the app.
///
/// `registerLive()` runs once from `BudgetrApp.init`, before the shell creates
/// `CompanionRuntime.store` and the `ConnectModel`. With nothing registered
/// (a build without the SimpleFIN client and ledger sync) the connect screens
/// still show, and connecting says it isn't available in this build.
@MainActor
enum BankRegistration {
    /// What the connect / settings screens drive. nil = no bank stack.
    private(set) static var manager: BankConnectionManaging?
    /// Plaid's keys and Hosted Link steps, for the Plaid screens. nil = no Plaid.
    private(set) static var plaid: PlaidConnector?

    /// The real stack: SimpleFIN (URLSession, Keychain, UserDefaults throttle),
    /// Plaid with the user's own keys (same), ledger sync and connection
    /// records over the shared Core Data container (each writes on its own
    /// background context). Each sync also seeds default categories into an
    /// empty ledger, categorises what it can (user rules, then estimates), and
    /// refreshes recurring-bill detection.
    static func registerLive() {
        let persistence = PersistenceController.shared
        let plaid = PlaidConnector()
        self.plaid = plaid
        install(BankRefreshCoordinator(
            connectors: [SimpleFINConnector(), plaid],
            // After each landed sync: seed the default categories into an empty
            // ledger (so bank categories resolve), apply the user's category
            // rules and estimates, then re-detect recurring bills.
            ledger: RecurringDetectingLedger(
                AutoCategorisingLedger(
                    CategorySeedingLedger(LedgerSync(persistence: persistence), persistence: persistence),
                    container: persistence.container,
                    categoriser: CategoriseRuntime.makeAutoCategoriser(persistence: persistence)
                ),
                persistence: persistence
            ),
            store: CoreDataConnectionStore(persistence: persistence)
        ))
    }

    /// Makes `coordinator` the app's bank stack: the screens' manager and the
    /// standalone refresher `CompanionStore.refresh()` calls before rebuilding.
    static func install(_ coordinator: BankRefreshCoordinator) {
        manager = coordinator
        CompanionStore.standaloneRefresher = coordinator
    }
}
