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

    /// The real stack: SimpleFIN (URLSession, Keychain, UserDefaults throttle),
    /// ledger sync and connection records over the shared Core Data container
    /// (each writes on its own background context).
    static func registerLive() {
        let persistence = PersistenceController.shared
        install(BankRefreshCoordinator(
            connectors: [SimpleFINConnector()],
            ledger: LedgerSync(persistence: persistence),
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
