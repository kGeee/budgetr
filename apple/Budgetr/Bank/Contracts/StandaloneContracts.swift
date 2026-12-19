import Foundation

/// Where the phone's `Summary` comes from.
///
/// `.paired` (the default, so existing installs see no change): fetched from the
/// relay a paired Mac publishes to — today's path, untouched.
/// `.standalone`: built on this device from the Core Data ledger, which bank
/// sync fills. Takes effect only once a `SummaryProviding` is registered (see
/// `CompanionStore.standaloneSummaryProvider`); until then the store behaves
/// exactly as in `.paired`.
///
/// Persisted in UserDefaults. Phase 3 owns the UI that switches it; after a
/// switch call `CompanionStore.reloadMode()`.
enum AppMode: String, Codable, CaseIterable, Sendable {
    case paired
    case standalone

    static let defaultsKey = "budgetr.appMode"

    static func load(from defaults: UserDefaults = .standard) -> AppMode {
        defaults.string(forKey: defaultsKey).flatMap(AppMode.init(rawValue:)) ?? .paired
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// Builds the phone's `Summary` from the on-device ledger.
///
/// Implemented by phase 4 (`Budgetr/Bank/Summary/`), parity-tested against
/// apple/Tests/Fixtures/ledger.json → summary.json (built by the web's real
/// pipeline, `buildReadModel` → `@budgetr/core` `buildSummary`). Registered at
/// launch via `CompanionStore.standaloneSummaryProvider`; `CompanionStore`
/// calls it on the main actor during `refresh()` in standalone mode.
protocol SummaryProviding {
    /// - Parameter asOf: the clock — `Summary.asOf`, the budget month, the
    ///   two-month `ledger` window and every day bucket derive from it (UTC).
    func buildSummary(asOf: Date) throws -> Summary
}

/// Pulls fresh bank data into the ledger before the summary is rebuilt.
///
/// Implemented by phase 3 (refresh coordinator: for each connection,
/// `BankConnecting.source` → `BankSource.fetch` → `LedgerSyncing.apply`, failures
/// to `BankConnectionStore.recordFailure`). Registered at launch via
/// `CompanionStore.standaloneRefresher`; called at the start of every standalone
/// `refresh()` (foreground, pull-to-refresh, background task). Throttling is the
/// sources' job, so calling this often is cheap.
protocol StandaloneRefreshing {
    /// - Parameter manual: the user asked (pull-to-refresh).
    /// - Returns: a sentence for the sync banner when something needs the user's
    ///   attention, or nil when every connection is healthy / merely throttled.
    func refreshBanks(manual: Bool) async -> String?
}
