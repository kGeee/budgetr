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

    /// MERGE POINT: build the real dependencies here and call `install`.
    ///
    ///     let context = PersistenceController.shared.container.viewContext
    ///     let store = <phase 2 BankConnectionStore>(context: context)
    ///     install(BankRefreshCoordinator(
    ///         connectors: [<phase 1 SimpleFIN BankConnecting>()],
    ///         ledger: <phase 2 LedgerSyncing>(context: context),
    ///         store: store
    ///     ))
    static func registerLive() {
    }

    /// Makes `coordinator` the app's bank stack: the screens' manager and the
    /// standalone refresher `CompanionStore.refresh()` calls before rebuilding.
    static func install(_ coordinator: BankRefreshCoordinator) {
        manager = coordinator
        CompanionStore.standaloneRefresher = coordinator
    }
}
