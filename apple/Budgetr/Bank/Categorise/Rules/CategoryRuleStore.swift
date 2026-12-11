import Foundation

/// "Always categorise <payee> as <category>" — a rule the user made from the
/// learning prompt (or the rules screen).
///
/// `payeeKey` is a `CategoryRuleKey` (a `PayeeNormalizer` key, sometimes cut
/// back to a known merchant name). A rule matches a transaction whose key
/// equals it or starts with it on a whole-token boundary, so `blue bottle`
/// matches `blue bottle coffee` but not `blue bottles`.
struct CategoryRule: Codable, Equatable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable {
        /// From the prompt after the user categorised a transaction.
        case learned
        /// Created or edited on the rules screen.
        case manual
    }

    var id: String { payeeKey }
    var payeeKey: String
    /// A `CDCategory.id` — any category, the user's own included.
    var categoryId: String
    var createdAt: Date
    var source: Source
}

/// A category the auto-categoriser estimated for a transaction (written into
/// the transaction's empty provider-category field), remembered so the app can
/// show it as "Suggested" rather than as the bank's or the user's choice.
struct EstimatedCategory: Codable, Equatable, Sendable {
    /// The `CategoryVocabulary` key written to `CDTransaction.category`.
    var categoryKey: String
    var confidence: Double
    var source: CategoryEstimateSource
}

/// Everything the learning categoriser keeps outside Core Data.
struct CategoryRuleState: Codable, Equatable, Sendable {
    /// One per payee key, newest last.
    var rules: [CategoryRule] = []
    /// Transaction id → the estimate written into it. An entry is only
    /// authoritative while the transaction still has no user category and its
    /// provider category still equals `categoryKey` (see `CategoryLearning`).
    var estimates: [String: EstimatedCategory] = [:]
}

/// Where `CategoryRuleState` is kept. Implementations are thread-safe: sync
/// writes from a background thread, the screens from the main thread.
protocol CategoryRuleStoring: AnyObject {
    func load() -> CategoryRuleState
    func save(_ state: CategoryRuleState) throws
    /// Read-modify-write under one lock.
    func update<R>(_ body: (inout CategoryRuleState) throws -> R) throws -> R
}

extension CategoryRuleStoring {
    var rules: [CategoryRule] { load().rules }
}

/// For tests and previews.
final class InMemoryCategoryRuleStore: CategoryRuleStoring {
    private var state: CategoryRuleState
    private let lock = NSRecursiveLock()

    init(_ state: CategoryRuleState = .init()) { self.state = state }

    func load() -> CategoryRuleState { lock.lock(); defer { lock.unlock() }; return state }
    func save(_ state: CategoryRuleState) throws { lock.lock(); self.state = state; lock.unlock() }

    func update<R>(_ body: (inout CategoryRuleState) throws -> R) throws -> R {
        lock.lock(); defer { lock.unlock() }
        var s = state
        let r = try body(&s)
        state = s
        return r
    }
}

/// `Application Support/category-rules.json`. DEVICE-LOCAL like the shared
/// expenses store: not in Core Data, not iCloud-synced, excluded from backup,
/// file-protected on iOS. Losing it loses the rules and the "Suggested"
/// markers; the categories already written to transactions stay.
final class FileCategoryRuleStore: CategoryRuleStoring {
    static let fileName = "category-rules.json"

    private let url: URL?
    private var cached: CategoryRuleState?
    private let lock = NSRecursiveLock()

    init(fileName: String = FileCategoryRuleStore.fileName, directory: URL? = nil) {
        if let directory {
            url = directory.appendingPathComponent(fileName)
        } else {
            url = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))?.appendingPathComponent(fileName)
        }
    }

    func load() -> CategoryRuleState {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        guard let url, let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(CategoryRuleState.self, from: data) else { return .init() }
        cached = state
        return state
    }

    func save(_ state: CategoryRuleState) throws {
        lock.lock(); defer { lock.unlock() }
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

    func update<R>(_ body: (inout CategoryRuleState) throws -> R) throws -> R {
        lock.lock(); defer { lock.unlock() }
        var s = load()
        let r = try body(&s)
        if s != load() { try save(s) }
        return r
    }
}
