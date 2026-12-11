import Foundation

/// One payee's answer from the categorize server.
struct RemoteCategoryResult: Codable, Equatable, Sendable {
    /// A `CategoryVocabulary` key, or nil when the server doesn't know.
    let categoryKey: String?
    let confidence: Double
    /// Where the server got it: "cache", "model" or "search".
    let source: String
}

/// Asks the shared payee → category service. Only payee keys
/// (`PayeeNormalizer` output) are ever passed in — no amounts, dates, accounts
/// or ids — and the caller has already removed person-to-person payees.
protocol CategoryLookupClient: Sendable {
    /// Never throws: a payee missing from the result is "unknown, try again
    /// later" (network failure, server error, malformed reply).
    func categorize(_ payees: [String]) async -> [String: RemoteCategoryResult]
}

/// Sends one request. Injectable so tests never touch the network.
protocol CategoryLookupTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// The wire format of `POST /v1/categorize`, pinned by
/// services/categorize/contract/wire-example.json (shared with the server's tests).
enum CategoryLookupWire {
    static let path = "v1/categorize"
    static let maxPayeesPerRequest = 50
    static let maxPayeeLength = 80

    struct Request: Codable, Equatable { let payees: [String] }

    struct Result: Codable, Equatable {
        let payee: String
        let categoryKey: String?
        let confidence: Double
        let source: String
    }

    struct Response: Codable, Equatable { let results: [Result] }
}

/// Where the categorize server lives. Resolution order:
/// 1. `UserDefaults` string at `defaultsKey` (a debug / settings override);
/// 2. the `BudgetrCategorizeURL` key in the app's Info.plist;
/// 3. none — the remote step is skipped.
enum CategoryLookupConfig {
    static let defaultsKey = "budgetr.categoryLookup.baseURL"
    static let infoPlistKey = "BudgetrCategorizeURL"

    static func baseURL(defaults: UserDefaults = .standard, bundle: Bundle = .main) -> URL? {
        let candidates = [defaults.string(forKey: defaultsKey), bundle.object(forInfoDictionaryKey: infoPlistKey) as? String]
        for raw in candidates {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
                  let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http", url.host != nil else { continue }
            return url
        }
        return nil
    }
}

/// `CategoryLookupClient` over HTTP: batches of ≤ 50, each request with a
/// timeout, batches sent one after another. Any failure for a batch leaves its
/// payees out of the result.
struct HTTPCategoryLookupClient: CategoryLookupClient {
    let baseURL: URL
    let transport: CategoryLookupTransport
    let timeout: TimeInterval

    init(baseURL: URL, transport: CategoryLookupTransport = URLSessionCategoryLookupTransport(), timeout: TimeInterval = 20) {
        self.baseURL = baseURL
        self.transport = transport
        self.timeout = timeout
    }

    var endpoint: URL { baseURL.appendingPathComponent(CategoryLookupWire.path) }

    func categorize(_ payees: [String]) async -> [String: RemoteCategoryResult] {
        // Dedupe, keep order, and drop what the server would reject.
        var seen = Set<String>()
        let valid = payees.filter { p in
            !p.isEmpty && p.count <= CategoryLookupWire.maxPayeeLength && seen.insert(p).inserted
        }
        var out: [String: RemoteCategoryResult] = [:]
        var start = 0
        while start < valid.count {
            let batch = Array(valid[start..<min(start + CategoryLookupWire.maxPayeesPerRequest, valid.count)])
            start += batch.count
            for (payee, result) in await send(batch) { out[payee] = result }
        }
        return out
    }

    private func send(_ batch: [String]) async -> [String: RemoteCategoryResult] {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let body = try? JSONEncoder().encode(CategoryLookupWire.Request(payees: batch)) else { return [:] }
        request.httpBody = body

        guard let reply = try? await transport.send(request),
              reply.1.statusCode == 200,
              let decoded = try? JSONDecoder().decode(CategoryLookupWire.Response.self, from: reply.0) else { return [:] }

        let asked = Set(batch)
        var out: [String: RemoteCategoryResult] = [:]
        for r in decoded.results where asked.contains(r.payee) {
            // A key outside the vocabulary is treated as "unknown"; confidence is clamped.
            let key = r.categoryKey.flatMap { CategoryVocabulary.isValid($0) ? $0 : nil }
            let confidence = key == nil ? 0 : min(max(r.confidence.isFinite ? r.confidence : 0, 0), 1)
            out[r.payee] = RemoteCategoryResult(categoryKey: key, confidence: confidence, source: r.source)
        }
        return out
    }
}

/// Production transport: ephemeral session (nothing cached to disk), no cookies.
final class URLSessionCategoryLookupTransport: CategoryLookupTransport, @unchecked Sendable {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}
