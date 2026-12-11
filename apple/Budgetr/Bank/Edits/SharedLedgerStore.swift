import Foundation

/// People, shared expenses and settlements on a standalone iPhone — the web's
/// `people` / `shared_expenses` / `expense_shares` / `settlements` tables, plus
/// the applied-op log (`companion.appliedOpIds`) and phone-id aliases.
///
/// The Core Data model has no entities for these, and editing the model is
/// out of this phase's lane, so they live in one small JSON file in
/// Application Support. DEVICE-LOCAL: not in Core Data and not iCloud-synced;
/// excluded from backup like the summary cache. Deleting the app loses them.
/// The reporting overlay a split writes (CDTransactionSplit rows and the
/// Reimbursable category) does live in Core Data, because spend reads it.
///
/// Array order stands in for SQLite's rowid order (insertion order).
struct SharedLedgerState: Codable, Equatable {
    struct Person: Codable, Equatable {
        var id: String
        var name: String
        var handle: String?
        var color: String?
        var archived: Bool = false
        /// Unix seconds.
        var createdAt: Int
    }

    struct Share: Codable, Equatable {
        var id: String
        var personId: String
        /// Signed like the transaction (positive = they owe you for money out).
        var amount: Double
    }

    struct Expense: Codable, Equatable {
        var id: String
        var transactionId: String
        /// Your slice, signed like the transaction.
        var myShare: Double
        var note: String?
        var itemsJson: String?
        var createdAt: Int
        var shares: [Share]
    }

    struct Settlement: Codable, Equatable {
        var id: String
        var personId: String
        var transactionId: String?
        /// Positive: what they paid you.
        var amount: Double
        /// YYYY-MM-DD (UTC).
        var date: String
        var createdAt: Int
    }

    var people: [Person] = []
    var expenses: [Expense] = []
    var settlements: [Settlement] = []
    /// Newest last, capped at `appliedCap` (the web keeps 500).
    var appliedOpIds: [String] = []
    /// Phone-minted person id → the person it resolved to (same name).
    var personAliases: [String: String] = [:]

    static let appliedCap = 500

    var isEmpty: Bool { people.isEmpty && expenses.isEmpty && settlements.isEmpty }
}

/// Where `SharedLedgerState` is kept.
protocol SharedLedgerStoring: AnyObject {
    func load() -> SharedLedgerState
    func save(_ state: SharedLedgerState) throws
}

/// For tests and previews.
final class InMemorySharedLedgerStore: SharedLedgerStoring {
    private var state: SharedLedgerState
    init(_ state: SharedLedgerState = .init()) { self.state = state }
    func load() -> SharedLedgerState { state }
    func save(_ state: SharedLedgerState) throws { self.state = state }
}

/// `Application Support/standalone-shared.json`: written atomically, excluded
/// from backup, and file-protected on iOS (unreadable while locked).
final class FileSharedLedgerStore: SharedLedgerStoring {
    private let url: URL?
    private var cached: SharedLedgerState?

    init(fileName: String = "standalone-shared.json", directory: URL? = nil) {
        if let directory {
            url = directory.appendingPathComponent(fileName)
        } else {
            url = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))?.appendingPathComponent(fileName)
        }
    }

    func load() -> SharedLedgerState {
        if let cached { return cached }
        guard let url, let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(SharedLedgerState.self, from: data) else { return .init() }
        cached = state
        return state
    }

    func save(_ state: SharedLedgerState) throws {
        guard var url else { return }
        let data = try JSONEncoder().encode(state)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        cached = state
    }
}
