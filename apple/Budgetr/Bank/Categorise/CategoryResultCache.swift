import Foundation

/// The on-device memory of remote answers, keyed by payee key. Holds "unknown"
/// answers too (with a shorter life) so the phone doesn't re-ask about the same
/// obscure payee on every refresh.
protocol CategoryResultCaching: AnyObject {
    func entry(for key: String) -> CategoryResultCacheEntry?
    func store(_ entries: [String: CategoryResultCacheEntry])
    func removeAll()
}

struct CategoryResultCacheEntry: Codable, Equatable {
    /// nil = the server didn't know.
    let categoryKey: String?
    let confidence: Double
    let storedAt: Date

    /// Known answers live 90 days, unknown ones 7.
    static let knownTTL: TimeInterval = 90 * 86_400
    static let unknownTTL: TimeInterval = 7 * 86_400

    func isFresh(at now: Date) -> Bool {
        now.timeIntervalSince(storedAt) < (categoryKey == nil ? Self.unknownTTL : Self.knownTTL)
    }
}

final class InMemoryCategoryResultCache: CategoryResultCaching {
    private var map: [String: CategoryResultCacheEntry] = [:]
    private let lock = NSLock()

    init(_ initial: [String: CategoryResultCacheEntry] = [:]) { map = initial }

    func entry(for key: String) -> CategoryResultCacheEntry? { lock.lock(); defer { lock.unlock() }; return map[key] }
    func store(_ entries: [String: CategoryResultCacheEntry]) {
        lock.lock(); map.merge(entries) { _, new in new }; lock.unlock()
    }
    func removeAll() { lock.lock(); map.removeAll(); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return map.count }
}

/// A JSON file (default: Caches/budgetr-category-cache.json). Losing it only
/// costs repeat lookups, so Caches is the right home. Read once, rewritten
/// atomically on each `store`, capped at `maxEntries` (oldest dropped).
final class FileCategoryResultCache: CategoryResultCaching {
    let url: URL
    let maxEntries: Int
    private var map: [String: CategoryResultCacheEntry]?
    private let lock = NSLock()

    static var defaultURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("budgetr-category-cache.json")
    }

    init(url: URL = FileCategoryResultCache.defaultURL, maxEntries: Int = 5_000) {
        self.url = url
        self.maxEntries = maxEntries
    }

    private func loaded() -> [String: CategoryResultCacheEntry] {
        if let map { return map }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let m = (try? Data(contentsOf: url)).flatMap { try? decoder.decode([String: CategoryResultCacheEntry].self, from: $0) } ?? [:]
        map = m
        return m
    }

    func entry(for key: String) -> CategoryResultCacheEntry? {
        lock.lock(); defer { lock.unlock() }
        return loaded()[key]
    }

    func store(_ entries: [String: CategoryResultCacheEntry]) {
        lock.lock(); defer { lock.unlock() }
        var m = loaded()
        m.merge(entries) { _, new in new }
        if m.count > maxEntries {
            let keep = m.sorted { $0.value.storedAt > $1.value.storedAt }.prefix(maxEntries)
            m = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        map = m
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(m) { try? data.write(to: url, options: .atomic) }
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        map = [:]
        try? FileManager.default.removeItem(at: url)
    }
}
