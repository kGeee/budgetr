import Foundation

/// Where an estimate came from, cheapest first.
enum CategoryEstimateSource: String, Codable, Sendable {
    case rule, bundled, cache, remote
}

/// A guess at a transaction's category. `categoryKey` is a `CategoryVocabulary`
/// key, i.e. a `CDCategory.plaidPrimary` value.
struct CategoryEstimate: Codable, Equatable, Sendable {
    let categoryKey: String
    /// 0…1. Rules 1.0; bundled table 0.95 exact / 0.85 prefix; cache and remote
    /// carry the server's confidence.
    let confidence: Double
    let source: CategoryEstimateSource
}

/// What the estimator is asked about: a transaction's descriptor and, when the
/// bank supplied one, its merchant name. Nothing else about the transaction.
struct PayeeQuery: Hashable, Sendable {
    let name: String
    let merchantName: String?

    init(name: String, merchantName: String? = nil) {
        self.name = name
        self.merchantName = merchantName
    }

    /// The normalised payee key (nil when nothing meaningful is left).
    var key: String? { PayeeNormalizer.key(name: name, merchantName: merchantName) }

    var isPersonToPerson: Bool { PersonToPersonFilter.isPersonToPerson(name: name, merchantName: merchantName) }
}

/// The user's own categorisation rules — consulted first, for every payee
/// (person-to-person ones included). Supplied by phase 6; `NoUserRules` until then.
protocol UserRuleMatching {
    /// - Parameters:
    ///   - payee: the raw query.
    ///   - key: its `PayeeNormalizer` key, if any.
    /// - Returns: a `CategoryVocabulary` key, or nil when no rule applies.
    ///   A key outside the vocabulary is ignored.
    func categoryKey(for payee: PayeeQuery, key: String?) -> String?
}

struct NoUserRules: UserRuleMatching {
    init() {}
    func categoryKey(for payee: PayeeQuery, key: String?) -> String? { nil }
}

/// Estimates categories for uncategorised transactions:
/// user rules → bundled merchant table → on-device result cache → remote lookup
/// (only when `isRemoteLookupEnabled`, and never for person-to-person payees).
///
/// Writes nothing to Core Data — phase 6 decides what to apply. The only side
/// effect is the result cache, which remembers remote answers (known for 90
/// days, unknown for 7). A failed remote call caches nothing, so the payee is
/// asked about again next time.
final class CategoryEstimator {
    /// Opt-in for the remote step (UserDefaults Bool, default false).
    static let remoteLookupEnabledKey = "budgetr.categoryLookup.remoteEnabled"

    static func isRemoteLookupOptedIn(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: remoteLookupEnabledKey)
    }

    static func setRemoteLookupOptedIn(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: remoteLookupEnabledKey)
    }

    let rules: UserRuleMatching
    let table: BundledMerchantTable
    let cache: CategoryResultCaching
    let client: CategoryLookupClient?
    private let defaults: UserDefaults
    private let now: () -> Date

    init(rules: UserRuleMatching = NoUserRules(),
         table: BundledMerchantTable = .shared,
         cache: CategoryResultCaching = FileCategoryResultCache(),
         client: CategoryLookupClient? = nil,
         defaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init) {
        self.rules = rules
        self.table = table
        self.cache = cache
        self.client = client
        self.defaults = defaults
        self.now = now
    }

    /// The production wiring: file cache in Caches, and an HTTP client when a
    /// server URL is configured (`CategoryLookupConfig`).
    static func live(rules: UserRuleMatching = NoUserRules(),
                     defaults: UserDefaults = .standard,
                     bundle: Bundle = .main) -> CategoryEstimator {
        let client = CategoryLookupConfig.baseURL(defaults: defaults, bundle: bundle).map { HTTPCategoryLookupClient(baseURL: $0) }
        return CategoryEstimator(rules: rules, client: client, defaults: defaults)
    }

    /// True when the user opted in AND a server is configured.
    var isRemoteLookupEnabled: Bool { client != nil && Self.isRemoteLookupOptedIn(defaults: defaults) }

    // ── Synchronous steps ─────────────────────────────────────────────

    /// Rules → bundled table → cache. Never touches the network.
    func estimateLocally(_ query: PayeeQuery) -> CategoryEstimate? {
        local(query, key: query.key).estimate
    }

    /// Batch form of `estimateLocally`.
    func estimateLocally(_ queries: [PayeeQuery]) -> [PayeeQuery: CategoryEstimate] {
        var out: [PayeeQuery: CategoryEstimate] = [:]
        for q in Set(queries) { if let e = estimateLocally(q) { out[q] = e } }
        return out
    }

    private struct LocalOutcome {
        var estimate: CategoryEstimate?
        /// A fresh "unknown" in the cache: don't ask the server again yet.
        var knownUnknown = false
    }

    private func local(_ query: PayeeQuery, key: String?) -> LocalOutcome {
        if let ruleKey = rules.categoryKey(for: query, key: key), CategoryVocabulary.isValid(ruleKey) {
            return LocalOutcome(estimate: CategoryEstimate(categoryKey: ruleKey, confidence: 1, source: .rule))
        }
        guard let key else { return LocalOutcome() }
        if let match = table.lookup(key: key) {
            return LocalOutcome(estimate: CategoryEstimate(categoryKey: match.categoryKey,
                                                           confidence: match.exact ? 0.95 : 0.85,
                                                           source: .bundled))
        }
        if let entry = cache.entry(for: key), entry.isFresh(at: now()) {
            guard let cat = entry.categoryKey, CategoryVocabulary.isValid(cat) else { return LocalOutcome(knownUnknown: true) }
            return LocalOutcome(estimate: CategoryEstimate(categoryKey: cat, confidence: entry.confidence, source: .cache))
        }
        return LocalOutcome()
    }

    // ── Full pipeline ─────────────────────────────────────────────────

    /// Every step, the remote one included when enabled. Payees with no
    /// estimate are absent from the result.
    func estimate(_ queries: [PayeeQuery]) async -> [PayeeQuery: CategoryEstimate] {
        var out: [PayeeQuery: CategoryEstimate] = [:]
        var pending: [String: [PayeeQuery]] = [:]   // key → queries awaiting the server
        var order: [String] = []

        for q in Set(queries) {
            let key = q.key
            let outcome = local(q, key: key)
            if let e = outcome.estimate { out[q] = e; continue }
            guard isRemoteLookupEnabled, !outcome.knownUnknown, let key, !q.isPersonToPerson else { continue }
            if pending[key] == nil { order.append(key) }
            pending[key, default: []].append(q)
        }

        guard let client, !order.isEmpty else { return out }
        order.sort()   // deterministic batches
        let answers = await client.categorize(order)

        var toCache: [String: CategoryResultCacheEntry] = [:]
        let stamp = now()
        for (key, result) in answers where pending[key] != nil {
            let cat = result.categoryKey.flatMap { CategoryVocabulary.isValid($0) ? $0 : nil }
            let confidence = min(max(result.confidence, 0), 1)
            toCache[key] = CategoryResultCacheEntry(categoryKey: cat, confidence: confidence, storedAt: stamp)
            guard let cat else { continue }
            for q in pending[key] ?? [] {
                out[q] = CategoryEstimate(categoryKey: cat, confidence: confidence, source: .remote)
            }
        }
        if !toCache.isEmpty { cache.store(toCache) }
        return out
    }
}
