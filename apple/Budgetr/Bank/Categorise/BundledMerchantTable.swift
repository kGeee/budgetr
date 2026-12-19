import Foundation

/// Common US merchants → Plaid primary key, shipped in the app as
/// `BundledMerchants.json` (next to this file; a resource of both the app and
/// the test bundle). Loaded lazily on first lookup, then held in memory.
///
/// Every entry is normalised with `PayeeNormalizer.normalize`, so table and
/// payee keys speak the same dialect. `lookup` matches the longest entry that
/// equals the payee key or is a whole-token prefix of it ("uber eats" beats
/// "uber"; "blue bottle" matches "blue bottle coffee").
final class BundledMerchantTable: @unchecked Sendable {
    struct Match: Equatable {
        let categoryKey: String
        /// The table entry that matched.
        let entry: String
        /// True when the entry equals the whole key; false for a prefix match.
        let exact: Bool
    }

    static let resourceName = "BundledMerchants"

    /// The table in the bundle this class was compiled into (the app, or the
    /// test bundle under test).
    static let shared = BundledMerchantTable(loader: {
        guard let url = Bundle(for: BundledMerchantTable.self).url(forResource: resourceName, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? BundledMerchantTable.parse(data)) ?? [:]
    })

    private let loader: () -> [String: String]
    private var storage: [String: String]?
    private let lock = NSLock()

    init(loader: @escaping () -> [String: String]) { self.loader = loader }

    /// A table over an explicit `entry → categoryKey` map (entries are normalised).
    convenience init(entries: [String: String]) {
        self.init(loader: {
            var out: [String: String] = [:]
            for (name, key) in entries {
                if let n = PayeeNormalizer.normalize(name), CategoryVocabulary.isValid(key) { out[n] = key }
            }
            return out
        })
    }

    /// The normalised entries, loading them on first use.
    var entries: [String: String] {
        lock.lock(); defer { lock.unlock() }
        if let storage { return storage }
        let loaded = loader()
        storage = loaded
        return loaded
    }

    var isLoaded: Bool { lock.lock(); defer { lock.unlock() }; return storage != nil }

    func lookup(key: String) -> Match? {
        let table = entries
        for (i, prefix) in PayeeNormalizer.tokenPrefixes(of: key).enumerated() {
            if let category = table[prefix] { return Match(categoryKey: category, entry: prefix, exact: i == 0) }
        }
        return nil
    }

    // ── Parsing ───────────────────────────────────────────────────────

    struct File: Decodable {
        let version: Int
        let merchants: [String: [String]]
    }

    enum ParseError: Error, Equatable {
        case unknownCategory(String)
        /// One normalised entry listed under two categories.
        case conflict(entry: String, first: String, second: String)
    }

    /// Parses the JSON resource into `normalisedEntry → categoryKey`. Strict:
    /// an unknown category or a conflicting duplicate is an error (pinned by tests).
    /// Entries that normalise to nothing are skipped.
    static func parse(_ data: Data) throws -> [String: String] {
        let file = try JSONDecoder().decode(File.self, from: data)
        var out: [String: String] = [:]
        for category in file.merchants.keys.sorted() {
            guard CategoryVocabulary.isValid(category) else { throw ParseError.unknownCategory(category) }
            for name in file.merchants[category] ?? [] {
                guard let n = PayeeNormalizer.normalize(name) else { continue }
                if let existing = out[n], existing != category {
                    throw ParseError.conflict(entry: n, first: existing, second: category)
                }
                out[n] = category
            }
        }
        return out
    }
}
