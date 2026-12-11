import Foundation

/// Remembers when each SimpleFIN connection last hit the server, across
/// launches, so the hourly throttle survives an app restart. Backed by
/// UserDefaults (inject a suite in tests). Stores only connection ids and times.
final class SimpleFINFetchThrottle: @unchecked Sendable {
    static let keyPrefix = "budgetr.simplefin.lastFetch."
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func lastFetch(connectionId: String) -> Date? {
        let t = defaults.double(forKey: Self.keyPrefix + connectionId)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    func recordFetch(connectionId: String, at date: Date) {
        defaults.set(date.timeIntervalSince1970, forKey: Self.keyPrefix + connectionId)
    }

    func clear(connectionId: String) {
        defaults.removeObject(forKey: Self.keyPrefix + connectionId)
    }
}

/// One SimpleFIN connection (one Access URL), able to fetch its accounts.
///
/// Window (unix seconds, from `lastSuccessfulFetch`): first sync = 90 days
/// ending now + 1 day, asked for in two 45-day requests; later = last fetch − 5 days, never earlier than 90 days
/// before the end. Throttle: at most one request an hour per connection, judged
/// from the later of the persisted last request time and `lastSuccessfulFetch`;
/// `force` skips it. The throttle is stamped whenever the server answered (any
/// HTTP status), since that spends quota; not on a transport failure.
struct SimpleFINSource: BankSource {
    let kind: BankProviderKind = .simplefin
    /// SimpleFIN rows arrive uncategorised and without recurring streams; some
    /// servers send brokerage positions, which are mapped when present.
    let capabilities: BankCapabilities = [.holdings]
    let connectionId: String

    private let accessURL: String
    private let client: SimpleFINClient
    private let throttle: SimpleFINFetchThrottle
    private let clock: @Sendable () -> Date

    init(
        connectionId: String,
        accessURL: String,
        transport: SimpleFINTransport,
        throttle: SimpleFINFetchThrottle,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.connectionId = connectionId
        self.accessURL = accessURL
        self.client = SimpleFINClient(transport: transport)
        self.throttle = throttle
        self.clock = clock
    }

    func fetch(since lastSuccessfulFetch: Date?, force: Bool) async throws -> BankSnapshot {
        let start = clock()
        let nowSec = Self.seconds(start)

        if !force {
            let last = [throttle.lastFetch(connectionId: connectionId), lastSuccessfulFetch].compactMap { $0 }.max()
            if let last, !SimpleFINMapping.fetchDue(lastFetchedAt: Self.seconds(last), now: nowSec) {
                throw BankSourceError.rateLimited(
                    retryAfter: last.addingTimeInterval(TimeInterval(SimpleFINMapping.minFetchIntervalSeconds)))
            }
        }

        let window = SimpleFINMapping.syncWindow(lastFetchedAt: lastSuccessfulFetch.map(Self.seconds), now: nowSec)
        // All parts or nothing: a failed part throws, so a half-fetched window
        // never reaches the ledger (which reads a missing pending row as gone).
        var snapshot: BankSnapshot?
        for part in SimpleFINMapping.requestWindows(window) {
            let body = try await client.fetchAccountSet(accessURL: accessURL, window: part, now: start) {
                throttle.recordFetch(connectionId: connectionId, at: clock())
            }
            let answer = try SimpleFINMapping.snapshot(from: body, window: window, fetchedAt: clock())
            snapshot = snapshot.map { SimpleFINMapping.merge($0, answer) } ?? answer
        }
        guard let snapshot else { throw BankSourceError.badResponse }
        return snapshot
    }

    private static func seconds(_ d: Date) -> Int { Int(d.timeIntervalSince1970.rounded(.down)) }
}
