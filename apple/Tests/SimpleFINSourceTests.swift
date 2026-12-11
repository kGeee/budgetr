import XCTest

/// A settable clock shared between the test and the code under test.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ seconds: Int) { value = Date(timeIntervalSince1970: TimeInterval(seconds)) }
    var now: Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: Int) { lock.lock(); value.addTimeInterval(TimeInterval(seconds)); lock.unlock() }
}

final class SimpleFINSourceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "SimpleFINSourceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private let okBody = #"{"accounts":[{"id":"A","name":"Checking","currency":"USD","balance":"10","balance-date":1765000000,"transactions":[{"id":"t","posted":0,"amount":"-1","description":"X"}]}],"errlist":[{"code":"gen","msg":"Heads up."}]}"#

    private func makeSource(_ t: FakeSimpleFINTransport, _ clock: TestClock, defaults: UserDefaults? = nil) -> SimpleFINSource {
        SimpleFINSource(
            connectionId: "sfin_test", accessURL: SFTest.access, transport: t,
            throttle: SimpleFINFetchThrottle(defaults: defaults ?? self.defaults), clock: { clock.now })
    }

    private func query(_ req: URLRequest) -> [String: String] {
        let items = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    /// SimpleFIN Bridge asks for at most 45 days a request, so the 90-day first
    /// sync is two requests, oldest half first, merged into one snapshot.
    func testFirstFetchAsksFor90DaysInTwo45DayRequestsAndBuildsOneSnapshot() async throws {
        let clock = TestClock(SFTest.now)
        let t = FakeSimpleFINTransport([.http(200, okBody), .http(200, okBody)])
        let snap = try await makeSource(t, clock).fetch(since: nil)
        XCTAssertEqual(t.requestCount, 2)
        let q = query(t.requests[0]), q2 = query(t.requests[1])
        XCTAssertEqual(q["start-date"], String(SFTest.now + SFTest.day - 90 * SFTest.day))
        XCTAssertEqual(q["end-date"], String(SFTest.now + SFTest.day - 45 * SFTest.day))
        XCTAssertEqual(q2["start-date"], q["end-date"])
        XCTAssertEqual(q2["end-date"], String(SFTest.now + SFTest.day))
        XCTAssertEqual(q["pending"], "1")
        XCTAssertEqual(snap.accounts.count, 1)
        XCTAssertEqual(snap.accounts.first?.transactions.count, 1, "a row both halves carry is kept once")
        XCTAssertEqual(snap.windowStart, Date(timeIntervalSince1970: TimeInterval(SFTest.now + SFTest.day - 90 * SFTest.day)))
        XCTAssertEqual(snap.accounts.first?.transactions.first?.pending, true)
        XCTAssertEqual(snap.messages.map(\.text), ["Heads up."])
        XCTAssertEqual(snap.institutionName, "SimpleFIN")
        XCTAssertEqual(snap.windowEnd, Date(timeIntervalSince1970: TimeInterval(SFTest.now + SFTest.day)))
    }

    func testTheTwoHalvesAreMergedLatestBalancesAllTransactions() async throws {
        let older = #"{"accounts":[{"id":"A","name":"Checking","currency":"USD","balance":"10","balance-date":1765000000,"transactions":[{"id":"old","posted":1,"amount":"-1","description":"X"}]},{"id":"B","name":"Closed","currency":"USD","balance":"0","balance-date":1765000000,"transactions":[]}]}"#
        let newer = #"{"accounts":[{"id":"A","name":"Checking","currency":"USD","balance":"25","balance-date":1765000000,"transactions":[{"id":"new","posted":1,"amount":"-2","description":"Y"}]}]}"#
        let t = FakeSimpleFINTransport([.http(200, older), .http(200, newer)])
        let snap = try await makeSource(t, TestClock(SFTest.now)).fetch(since: nil)
        let a = try XCTUnwrap(snap.accounts.first { $0.id == "sfin:A" })
        XCTAssertEqual(a.currentBalance, 25, "the later answer's balance")
        XCTAssertEqual(Set(a.transactions.map(\.id)), ["sfin:A:old", "sfin:A:new"])
        XCTAssertNotNil(snap.accounts.first { $0.id == "sfin:B" }, "an account only the older half listed is kept")
    }

    func testAFailedHalfFailsTheWholeFetch() async {
        let t = FakeSimpleFINTransport([.http(200, okBody), .http(500, "")])
        do {
            _ = try await makeSource(t, TestClock(SFTest.now)).fetch(since: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? BankSourceError)?.code, "SIMPLEFIN_HTTP_500")
        }
    }

    func testRequestWindows() {
        let day = SimpleFINMapping.daySeconds
        XCTAssertEqual(SimpleFINMapping.requestWindows((0, 45 * day)).map(\.end), [45 * day])
        XCTAssertEqual(SimpleFINMapping.requestWindows((0, 6 * day)).count, 1)
        let three = SimpleFINMapping.requestWindows((0, 100 * day))
        XCTAssertEqual(three.map(\.start), [0, 45 * day, 90 * day])
        XCTAssertEqual(three.map(\.end), [45 * day, 90 * day, 100 * day])
    }

    func testLaterFetchOverlapsByFiveDays() async throws {
        let clock = TestClock(SFTest.now)
        let t = FakeSimpleFINTransport([.http(200, okBody)])
        let last = Date(timeIntervalSince1970: TimeInterval(SFTest.now - 2 * SFTest.day))
        _ = try await makeSource(t, clock).fetch(since: last)
        XCTAssertEqual(query(t.requests[0])["start-date"], String(SFTest.now - 7 * SFTest.day))
    }

    func testThrottleBlocksASecondFetchWithinTheHourUnlessForced() async throws {
        let clock = TestClock(SFTest.now)
        // `since: nil` is a full 90-day fetch: two requests each time.
        let t = FakeSimpleFINTransport(Array(repeating: .http(200, okBody), count: 6))
        let source = makeSource(t, clock)
        _ = try await source.fetch(since: nil, force: true)

        clock.advance(30 * 60)
        do {
            _ = try await source.fetch(since: nil)
            XCTFail("expected rateLimited")
        } catch BankSourceError.rateLimited(let retry) {
            XCTAssertEqual(retry, Date(timeIntervalSince1970: TimeInterval(SFTest.now + 3600)))
        }
        XCTAssertEqual(t.requestCount, 2, "throttled fetch sends nothing")

        _ = try await source.fetch(since: nil, force: true)
        XCTAssertEqual(t.requestCount, 4, "force skips the throttle")

        clock.advance(60 * 60)
        _ = try await source.fetch(since: nil)
        XCTAssertEqual(t.requestCount, 6, "due again after an hour")
    }

    func testThrottleUsesLastSuccessfulFetchToo() async {
        let clock = TestClock(SFTest.now)
        let t = FakeSimpleFINTransport([.http(200, okBody)])
        do {
            _ = try await makeSource(t, clock).fetch(since: Date(timeIntervalSince1970: TimeInterval(SFTest.now - 60)))
            XCTFail("expected rateLimited")
        } catch {
            XCTAssertEqual((error as? BankSourceError)?.code, "RATE_LIMITED")
        }
        XCTAssertEqual(t.requestCount, 0)
    }

    func testThrottlePersistsAcrossLaunches() async throws {
        let clock = TestClock(SFTest.now)
        let t = FakeSimpleFINTransport([.http(200, okBody), .http(200, okBody)])
        _ = try await makeSource(t, clock).fetch(since: nil)

        // A fresh source + throttle over the same defaults = a relaunch.
        clock.advance(10 * 60)
        let relaunched = makeSource(t, clock, defaults: UserDefaults(suiteName: suiteName)!)
        do {
            _ = try await relaunched.fetch(since: nil)
            XCTFail("expected rateLimited")
        } catch {
            XCTAssertEqual((error as? BankSourceError)?.code, "RATE_LIMITED")
        }
        XCTAssertEqual(t.requestCount, 2, "only the first fetch's two requests")
    }

    func testServerErrorsStampTheThrottleButTransportFailuresDoNot() async throws {
        let clock = TestClock(SFTest.now)
        let t = FakeSimpleFINTransport([.fail(URLError(.timedOut)), .http(500, ""), .http(200, okBody)])
        let source = makeSource(t, clock)
        do { _ = try await source.fetch(since: nil); XCTFail() } catch {
            XCTAssertEqual((error as? BankSourceError)?.code, "SIMPLEFIN_UNREACHABLE")
        }
        do { _ = try await source.fetch(since: nil); XCTFail() } catch {
            XCTAssertEqual((error as? BankSourceError)?.code, "SIMPLEFIN_HTTP_500")
        }
        do { _ = try await source.fetch(since: nil); XCTFail() } catch {
            XCTAssertEqual((error as? BankSourceError)?.code, "RATE_LIMITED")
        }
        XCTAssertEqual(t.requestCount, 2)
    }

    // ── connector ──────────────────────────────────────────────────────

    func testConnectClaimsStoresAndReturnsTheConnectionId() async throws {
        let clock = TestClock(SFTest.now)
        let store = InMemorySimpleFINCredentialStore()
        let t = FakeSimpleFINTransport([.http(200, "\(SFTest.access)\n"), .http(200, okBody), .http(200, okBody)])
        let connector = SimpleFINConnector(transport: t, credentials: store, defaults: defaults, clock: { clock.now })

        let id = try await connector.connect(setupToken: SFTest.b64(SFTest.claim))
        XCTAssertEqual(id, SimpleFINSetup.connectionId(forAccessURL: SFTest.access))
        XCTAssertEqual(try store.accessURL(forConnection: id), SFTest.access)

        let source = try connector.source(forConnection: id)
        XCTAssertEqual(source.connectionId, id)
        XCTAssertEqual(source.kind, .simplefin)
        _ = try await source.fetch(since: nil, force: true)
        XCTAssertEqual(t.requests.last?.value(forHTTPHeaderField: "Authorization"), "Basic \(SFTest.b64("user1:p@ss"))")

        try connector.forget(connectionId: id)
        try connector.forget(connectionId: id) // idempotent
        XCTAssertNil(try store.accessURL(forConnection: id))
        XCTAssertNil(defaults.object(forKey: SimpleFINFetchThrottle.keyPrefix + id))
        XCTAssertThrowsError(try connector.source(forConnection: id)) {
            XCTAssertEqual($0 as? BankSourceError, .authRevoked)
        }
    }

    func testConnectStoresNothingWhenTheClaimFails() async {
        let store = InMemorySimpleFINCredentialStore()
        let t = FakeSimpleFINTransport([.http(403, "")])
        let connector = SimpleFINConnector(transport: t, credentials: store, defaults: defaults)
        do {
            _ = try await connector.connect(setupToken: SFTest.b64(SFTest.claim))
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? BankSourceError, .setupTokenAlreadyUsed)
        }
        XCTAssertNil(try store.accessURL(forConnection: SimpleFINSetup.connectionId(forAccessURL: SFTest.access)))
    }
}
