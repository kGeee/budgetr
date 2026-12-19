import XCTest

/// A scripted `CategoryLookupTransport`.
final class FakeCategoryTransport: CategoryLookupTransport, @unchecked Sendable {
    enum Reply {
        case http(Int, Data)
        case fail(Error)
        /// Answer every payee in the request with this category.
        case echo(String?, Double, String)
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    var requestCount: Int { lock.lock(); defer { lock.unlock() }; return requests.count }

    func sentPayees() throws -> [[String]] {
        try requests.map { try JSONDecoder().decode(CategoryLookupWire.Request.self, from: XCTUnwrap($0.httpBody)).payees }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        requests.append(request)
        let reply = replies.isEmpty ? .http(500, Data()) : replies.removeFirst()
        lock.unlock()
        let ok = { (status: Int) in HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)! }
        switch reply {
        case .fail(let e): throw e
        case .http(let status, let body): return (body, ok(status))
        case .echo(let cat, let conf, let source):
            let payees = try JSONDecoder().decode(CategoryLookupWire.Request.self, from: request.httpBody ?? Data()).payees
            let body = try JSONEncoder().encode(CategoryLookupWire.Response(results: payees.map {
                .init(payee: $0, categoryKey: cat, confidence: conf, source: source)
            }))
            return (body, ok(200))
        }
    }
}

enum WireFixture {
    static let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()      // Tests
        .deletingLastPathComponent()      // apple
        .deletingLastPathComponent()      // repo
        .appendingPathComponent("services/categorize/contract/wire-example.json")

    static func json() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    static func section(_ name: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: XCTUnwrap(json()[name]))
    }
}

final class CategoriseTableTests: XCTestCase {

    func testBundledTableLoadsLazilyAndIsLarge() {
        let table = BundledMerchantTable(loader: { BundledMerchantTable.shared.entries })
        XCTAssertFalse(table.isLoaded)
        XCTAssertGreaterThan(table.entries.count, 300)
        XCTAssertTrue(table.isLoaded)
    }

    func testResourceParsesStrictly() throws {
        let url = try XCTUnwrap(Bundle(for: BundledMerchantTable.self).url(forResource: "BundledMerchants", withExtension: "json"),
                                "BundledMerchants.json must be a resource of the bundle")
        // Throws on an unknown category or an entry filed under two categories.
        let entries = try BundledMerchantTable.parse(Data(contentsOf: url))
        XCTAssertEqual(Set(entries.values).subtracting(CategoryVocabulary.keySet), [])
    }

    func testParseRejectsConflictsAndUnknownCategories() {
        let conflict = #"{"version":1,"merchants":{"TRAVEL":["Acme"],"MEDICAL":["ACME"]}}"#
        XCTAssertThrowsError(try BundledMerchantTable.parse(Data(conflict.utf8)))
        let unknown = #"{"version":1,"merchants":{"SNACKS":["Acme"]}}"#
        XCTAssertThrowsError(try BundledMerchantTable.parse(Data(unknown.utf8)))
    }

    func testLookupsOnRealDescriptors() {
        let t = BundledMerchantTable.shared
        func cat(_ raw: String) -> String? { PayeeNormalizer.key(name: raw).flatMap { t.lookup(key: $0)?.categoryKey } }
        XCTAssertEqual(cat("SQ *BLUE BOTTLE #123 SF"), "FOOD_AND_DRINK")
        XCTAssertEqual(cat("Blue Bottle Coffee"), "FOOD_AND_DRINK")
        XCTAssertEqual(cat("UBER *EATS PENDING"), "FOOD_AND_DRINK")
        XCTAssertEqual(cat("UBER *TRIP HELP.UBER.COM"), "TRANSPORTATION")
        XCTAssertEqual(cat("NETFLIX.COM"), "ENTERTAINMENT")
        XCTAssertEqual(cat("SHELL OIL 57444212 HOUSTON TX"), "TRANSPORTATION")
        XCTAssertEqual(cat("THE HOME DEPOT #0621"), "HOME_IMPROVEMENT")
        XCTAssertEqual(cat("TRADER JOE S #552"), nil)   // a split apostrophe is a different key
        XCTAssertEqual(cat("Trader Joe's"), "FOOD_AND_DRINK")
        XCTAssertEqual(cat("DELTA AIR LINES 0062"), "TRAVEL")
        XCTAssertNil(cat("DELTA DENTAL OF CA"))
        XCTAssertEqual(cat("COMCAST CABLE COMM"), "RENT_AND_UTILITIES")
        XCTAssertEqual(cat("CHASE CREDIT CRD DES:AUTOPAY ID:12345"), "LOAN_PAYMENTS")
    }

    func testExactVersusPrefixMatch() {
        let t = BundledMerchantTable(entries: ["Uber": "TRANSPORTATION", "Uber Eats": "FOOD_AND_DRINK"])
        XCTAssertEqual(t.lookup(key: "uber eats"), .init(categoryKey: "FOOD_AND_DRINK", entry: "uber eats", exact: true))
        XCTAssertEqual(t.lookup(key: "uber trip"), .init(categoryKey: "TRANSPORTATION", entry: "uber", exact: false))
        XCTAssertNil(t.lookup(key: "ubers"))
    }

    func testVocabularyMatchesWireContract() throws {
        XCTAssertEqual(try WireFixture.json()["vocabulary"] as? [String], CategoryVocabulary.keys)
    }
}

final class CategoriseClientTests: XCTestCase {
    private let base = URL(string: "https://categorize.example.test")!

    func testRequestShapeAndSharedWireExample() async throws {
        let response = try WireFixture.section("response")
        let t = FakeCategoryTransport([.http(200, response)])
        let request = try JSONDecoder().decode(CategoryLookupWire.Request.self, from: WireFixture.section("request"))
        let out = await HTTPCategoryLookupClient(baseURL: base, transport: t).categorize(request.payees)

        let sent = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(sent.httpMethod, "POST")
        XCTAssertEqual(sent.url?.absoluteString, "https://categorize.example.test/v1/categorize")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertGreaterThan(sent.timeoutInterval, 0)
        // The body is exactly `{ payees: [...] }` — nothing else leaves the phone.
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sent.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["payees"])
        XCTAssertEqual(body["payees"] as? [String], request.payees)

        XCTAssertEqual(out["blue bottle"], RemoteCategoryResult(categoryKey: "FOOD_AND_DRINK", confidence: 0.97, source: "cache"))
        XCTAssertEqual(out["acme widgets"]?.source, "search")
        XCTAssertEqual(out["zzqx holdings"], RemoteCategoryResult(categoryKey: nil, confidence: 0, source: "search"))
        XCTAssertEqual(out.count, 4)
    }

    func testBatchesOfFifty() async throws {
        let payees = (0..<120).map { "merchant \(String(UnicodeScalar(97 + $0 % 26)!)) \($0)" }
        let t = FakeCategoryTransport([.echo("TRAVEL", 0.9, "model"), .echo("TRAVEL", 0.9, "model"), .echo("TRAVEL", 0.9, "model")])
        let out = await HTTPCategoryLookupClient(baseURL: base, transport: t).categorize(payees)
        XCTAssertEqual(try t.sentPayees().map(\.count), [50, 50, 20])
        XCTAssertEqual(out.count, 120)
    }

    func testFailuresReturnUnknownWithoutThrowing() async {
        let t = FakeCategoryTransport([.fail(URLError(.timedOut)), .http(500, Data()), .http(200, Data("not json".utf8))])
        let client = HTTPCategoryLookupClient(baseURL: base, transport: t)
        for _ in 0..<3 {
            let out = await client.categorize(["netflix"])
            XCTAssertEqual(out, [:])
        }
        XCTAssertEqual(t.requestCount, 3)
    }

    func testDropsInvalidPayeesAndSanitisesAnswers() async throws {
        let body = #"{"results":[{"payee":"a","categoryKey":"SNACKS","confidence":0.9,"source":"model"},{"payee":"b","categoryKey":"TRAVEL","confidence":7,"source":"model"},{"payee":"intruder","categoryKey":"TRAVEL","confidence":1,"source":"model"}]}"#
        let t = FakeCategoryTransport([.http(200, Data(body.utf8))])
        let out = await HTTPCategoryLookupClient(baseURL: base, transport: t)
            .categorize(["a", "b", "b", "", String(repeating: "x", count: 81)])
        XCTAssertEqual(try t.sentPayees(), [["a", "b"]])
        XCTAssertEqual(out["a"]?.categoryKey, nil)
        XCTAssertEqual(out["b"]?.confidence, 1)
        XCTAssertNil(out["intruder"])
    }

    func testEmptyInputSendsNothing() async {
        let t = FakeCategoryTransport([])
        _ = await HTTPCategoryLookupClient(baseURL: base, transport: t).categorize([])
        XCTAssertEqual(t.requestCount, 0)
    }

    func testBaseURLResolution() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "cat-config-\(UUID().uuidString)"))
        XCTAssertNil(CategoryLookupConfig.baseURL(defaults: d, bundle: Bundle(for: CategoriseClientTests.self)))
        d.set("ftp://nope", forKey: CategoryLookupConfig.defaultsKey)
        XCTAssertNil(CategoryLookupConfig.baseURL(defaults: d, bundle: Bundle(for: CategoriseClientTests.self)))
        d.set("https://cat.example.test", forKey: CategoryLookupConfig.defaultsKey)
        XCTAssertEqual(CategoryLookupConfig.baseURL(defaults: d, bundle: Bundle(for: CategoriseClientTests.self))?.host, "cat.example.test")
    }
}

final class CategoriseEstimatorTests: XCTestCase {
    private var defaults: UserDefaults!
    private let base = URL(string: "https://categorize.example.test")!

    override func setUp() {
        defaults = UserDefaults(suiteName: "cat-est-\(UUID().uuidString)")
    }

    private struct Rules: UserRuleMatching {
        let map: [String: String]
        func categoryKey(for payee: PayeeQuery, key: String?) -> String? { key.flatMap { map[$0] } }
    }

    private func estimator(_ t: FakeCategoryTransport?, rules: UserRuleMatching = NoUserRules(),
                           cache: CategoryResultCaching = InMemoryCategoryResultCache(),
                           now: Date = Date(timeIntervalSince1970: 1_000_000)) -> CategoryEstimator {
        CategoryEstimator(rules: rules, table: .shared, cache: cache,
                          client: t.map { HTTPCategoryLookupClient(baseURL: base, transport: $0) },
                          defaults: defaults, now: { now })
    }

    func testOptInDefaultsOff() {
        XCTAssertFalse(CategoryEstimator.isRemoteLookupOptedIn(defaults: defaults))
        let e = estimator(FakeCategoryTransport([]))
        XCTAssertFalse(e.isRemoteLookupEnabled)
        CategoryEstimator.setRemoteLookupOptedIn(true, defaults: defaults)
        XCTAssertTrue(e.isRemoteLookupEnabled)
        XCTAssertFalse(estimator(nil).isRemoteLookupEnabled, "no server configured")
    }

    func testRulesWinThenBundled() {
        let e = estimator(nil, rules: Rules(map: ["netflix": "GENERAL_SERVICES", "blue bottle": "NOT_A_KEY"]))
        XCTAssertEqual(e.estimateLocally(PayeeQuery(name: "NETFLIX.COM")),
                       CategoryEstimate(categoryKey: "GENERAL_SERVICES", confidence: 1, source: .rule))
        // An invalid rule key is ignored; the bundled table answers.
        XCTAssertEqual(e.estimateLocally(PayeeQuery(name: "SQ *BLUE BOTTLE #123 SF")),
                       CategoryEstimate(categoryKey: "FOOD_AND_DRINK", confidence: 0.95, source: .bundled))
        XCTAssertEqual(e.estimateLocally(PayeeQuery(name: "Blue Bottle Coffee"))?.confidence, 0.85)
    }

    func testRemoteDisabledNeverCallsTheServer() async {
        let t = FakeCategoryTransport([.echo("TRAVEL", 0.9, "model")])
        let out = await estimator(t).estimate([PayeeQuery(name: "TARTINE BAKERY")])
        XCTAssertEqual(out, [:])
        XCTAssertEqual(t.requestCount, 0)
    }

    func testRemoteStepSendsOnlyUnresolvedNonP2PKeysThenCaches() async throws {
        CategoryEstimator.setRemoteLookupOptedIn(true, defaults: defaults)
        let cache = InMemoryCategoryResultCache()
        let t = FakeCategoryTransport([.echo("FOOD_AND_DRINK", 0.9, "model")])
        let e = estimator(t, cache: cache)
        let queries = [
            PayeeQuery(name: "PURCHASE 0412 SQ *TARTINE BAKERY SAN FRANCISCO CA"),
            PayeeQuery(name: "TARTINE BAKERY #2"),                // same key, asked once
            PayeeQuery(name: "NETFLIX.COM"),                      // bundled
            PayeeQuery(name: "VENMO PAYMENT JOHN SMITH 1234"),    // never sent
            PayeeQuery(name: "Zelle payment to JANE DOE"),        // never sent
        ]
        let out = await e.estimate(queries)

        XCTAssertEqual(try t.sentPayees(), [["tartine bakery"]])
        XCTAssertEqual(out[queries[0]], CategoryEstimate(categoryKey: "FOOD_AND_DRINK", confidence: 0.9, source: .remote))
        XCTAssertEqual(out[queries[1]]?.source, .remote)
        XCTAssertEqual(out[queries[2]]?.source, .bundled)
        XCTAssertNil(out[queries[3]])
        XCTAssertNil(out[queries[4]])

        // Next time the cache answers, with no request.
        let again = await e.estimate([queries[0]])
        XCTAssertEqual(again[queries[0]], CategoryEstimate(categoryKey: "FOOD_AND_DRINK", confidence: 0.9, source: .cache))
        XCTAssertEqual(t.requestCount, 1)
    }

    func testUnknownIsCachedBrieflyAndFailuresNotAtAll() async throws {
        CategoryEstimator.setRemoteLookupOptedIn(true, defaults: defaults)
        let cache = InMemoryCategoryResultCache()
        let q = PayeeQuery(name: "ZZQX HOLDINGS")

        // A network failure caches nothing.
        let failing = FakeCategoryTransport([.fail(URLError(.notConnectedToInternet))])
        _ = await estimator(failing, cache: cache).estimate([q])
        XCTAssertEqual(cache.count, 0)

        // An "unknown" answer is cached and suppresses re-asking for 7 days.
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let unknown = FakeCategoryTransport([.echo(nil, 0, "search")])
        let first = await estimator(unknown, cache: cache, now: t0).estimate([q])
        XCTAssertEqual(first, [:])
        XCTAssertEqual(cache.entry(for: "zzqx holdings")?.categoryKey, nil)
        XCTAssertNotNil(cache.entry(for: "zzqx holdings"))

        let quiet = FakeCategoryTransport([.echo("TRAVEL", 0.9, "model")])
        _ = await estimator(quiet, cache: cache, now: t0.addingTimeInterval(6 * 86_400)).estimate([q])
        XCTAssertEqual(quiet.requestCount, 0)

        let later = await estimator(quiet, cache: cache, now: t0.addingTimeInterval(8 * 86_400)).estimate([q])
        XCTAssertEqual(quiet.requestCount, 1)
        XCTAssertEqual(later[q]?.categoryKey, "TRAVEL")
    }

    func testFileCacheRoundTrips() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cat-cache-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        FileCategoryResultCache(url: url).store(["a": .init(categoryKey: "TRAVEL", confidence: 0.8, storedAt: stamp),
                                                 "b": .init(categoryKey: nil, confidence: 0, storedAt: stamp)])
        let reread = FileCategoryResultCache(url: url)
        XCTAssertEqual(reread.entry(for: "a"), .init(categoryKey: "TRAVEL", confidence: 0.8, storedAt: stamp))
        XCTAssertEqual(reread.entry(for: "b")?.categoryKey, nil)
        reread.removeAll()
        XCTAssertNil(FileCategoryResultCache(url: url).entry(for: "a"))
    }

    func testFileCacheCapsEntries() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cat-cache-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = FileCategoryResultCache(url: url, maxEntries: 2)
        for i in 0..<3 {
            cache.store(["k\(i)": .init(categoryKey: "TRAVEL", confidence: 1, storedAt: Date(timeIntervalSince1970: Double(i)))])
        }
        XCTAssertNil(cache.entry(for: "k0"))
        XCTAssertNotNil(cache.entry(for: "k2"))
    }
}
