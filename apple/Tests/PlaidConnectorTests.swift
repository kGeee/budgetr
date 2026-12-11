import XCTest

/// Collects `forget`'s background work so a test can await it.
final class BackgroundRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var work: [@Sendable () async -> Void] = []
    func run(_ w: @escaping @Sendable () async -> Void) { lock.lock(); work.append(w); lock.unlock() }
    func drain() async {
        lock.lock(); let all = work; work = []; lock.unlock()
        for w in all { await w() }
    }
}

final class PlaidConnectorTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    typealias S = PlaidSamples

    override func setUp() {
        super.setUp()
        suiteName = "PlaidConnectorTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func connector(_ t: FakePlaidTransport, _ store: InMemoryPlaidCredentialStore,
                           _ bg: BackgroundRecorder = BackgroundRecorder()) -> PlaidConnector {
        PlaidConnector(transport: t, credentials: store, defaults: defaults, clock: { Date(timeIntervalSince1970: TimeInterval(S.now)) },
                       background: { bg.run($0) })
    }

    private let exchangeBody = #"{"access_token":"\#(PlaidSamples.accessToken)","item_id":"\#(PlaidSamples.itemId)","request_id":"Aim3b"}"#

    func testConnectExchangesThePublicTokenAndKeepsTheAccessTokenInTheStore() async throws {
        let store = InMemoryPlaidCredentialStore(keys: S.keys())
        let t = FakePlaidTransport(["/item/public_token/exchange": [.http(200, exchangeBody)]])
        let c = connector(t, store)
        let id = try await c.connect(setupToken: "  \(S.publicToken)\n")
        XCTAssertEqual(id, "plaid:\(S.itemId)")
        XCTAssertEqual(t.bodies("/item/public_token/exchange").first?["public_token"] as? String, S.publicToken)
        XCTAssertEqual(try store.item(forConnection: id), S.credential)
        XCTAssertEqual(c.kind, .plaid)
        let source = try c.source(forConnection: id)
        XCTAssertEqual(source.connectionId, id)
        XCTAssertEqual(source.kind, .plaid)
        XCTAssertTrue(source.capabilities.contains([.categories, .holdings]))
        XCTAssertFalse(source.capabilities.contains(.recurring))
    }

    func testConnectNeedsKeysAndAPublicToken() async {
        let t = FakePlaidTransport()
        do {
            _ = try await connector(t, InMemoryPlaidCredentialStore()).connect(setupToken: S.publicToken)
            XCTFail()
        } catch let e as BankSourceError { XCTAssertEqual(e, PlaidConnector.keysMissing) } catch { XCTFail("\(error)") }
        do {
            _ = try await connector(t, InMemoryPlaidCredentialStore(keys: S.keys())).connect(setupToken: "garbage")
            XCTFail()
        } catch BankSourceError.invalidSetupToken {} catch { XCTFail("\(error)") }
        XCTAssertTrue(t.requests.isEmpty, "nothing sent without keys or for a non-token")
    }

    func testSourceWithoutACredentialIsAuthRevokedAndEnvironmentsMustMatch() throws {
        let store = InMemoryPlaidCredentialStore(keys: S.keys(.production))
        let c = connector(FakePlaidTransport(), store)
        XCTAssertThrowsError(try c.source(forConnection: "plaid:nope")) { XCTAssertEqual($0 as? BankSourceError, .authRevoked) }
        try store.save(item: S.credential, forConnection: "plaid:x")
        XCTAssertThrowsError(try c.source(forConnection: "plaid:x")) {
            XCTAssertEqual(($0 as? BankSourceError)?.code, "PLAID_ENVIRONMENT_MISMATCH")
            XCTAssertFalse("\($0)".contains(S.accessToken))
        }
    }

    func testForgetDeletesTheTokenAndStateAndRemovesTheItemAtPlaid() async throws {
        let store = InMemoryPlaidCredentialStore(keys: S.keys())
        let bg = BackgroundRecorder()
        let t = FakePlaidTransport(["/item/remove": [.http(200, #"{"request_id":"m8MDnv9okwxFNBV"}"#)]])
        let c = connector(t, store, bg)
        let id = "plaid:\(S.itemId)"
        try store.save(item: S.credential, forConnection: id)
        let state = PlaidSyncStateStore(defaults: defaults)
        state.save(PlaidSyncState(cursor: "c9"), connectionId: id)

        try c.forget(connectionId: id)
        XCTAssertNil(try store.item(forConnection: id))
        XCTAssertNil(state.load(connectionId: id).cursor)
        await bg.drain()
        XCTAssertEqual(t.paths, ["/item/remove"])
        XCTAssertEqual(t.bodies("/item/remove").first?["access_token"] as? String, S.accessToken)

        try c.forget(connectionId: id) // idempotent
        await bg.drain()
        XCTAssertEqual(t.paths.count, 1, "nothing left to remove")
    }

    func testKeysRoundTripAndIncompleteKeysAreRefused() throws {
        let store = InMemoryPlaidCredentialStore()
        let c = connector(FakePlaidTransport(), store)
        XCTAssertNil(c.keys())
        XCTAssertThrowsError(try c.save(keys: PlaidKeys(clientId: "  ", secret: "x", environment: .sandbox)))
        try c.save(keys: PlaidKeys(clientId: " \(S.clientId) ", secret: S.secret, environment: .production, oauthRedirectURI: " "))
        XCTAssertEqual(c.keys(), PlaidKeys(clientId: S.clientId, secret: S.secret, environment: .production))
        XCTAssertNil(c.keys()?.oauthRedirectURI)
        try c.deleteKeys()
        XCTAssertNil(c.keys())
    }

    func testHostedLinkStartsAndPollsUntilLinked() async throws {
        let store = InMemoryPlaidCredentialStore(keys: S.keys())
        let t = FakePlaidTransport([
            "/link/token/create": [.http(200, #"{"link_token":"\#(S.linkToken)","hosted_link_url":"https://secure.plaid.com/hl/abc","expiration":"2025-12-06T06:16:40Z"}"#),
                                   .http(200, #"{"link_token":"link-sandbox-2","hosted_link_url":"https://secure.plaid.com/hl/def"}"#)],
            "/link/token/get": [
                .http(200, #"{"link_token":"\#(S.linkToken)","link_sessions":[]}"#),
                .http(200, #"{"link_token":"\#(S.linkToken)","link_sessions":[{"link_session_id":"s","results":{"item_add_results":[{"public_token":"\#(S.publicToken)","institution":{"name":"First Platypus Bank"}}]}}]}"#),
            ],
        ])
        let c = connector(t, store)
        let session = try await c.startHostedLink()
        XCTAssertEqual(session, PlaidLink.Session(linkToken: S.linkToken, url: URL(string: "https://secure.plaid.com/hl/abc")!))
        let userId = try XCTUnwrap((t.bodies("/link/token/create").first?["user"] as? [String: Any])?["client_user_id"] as? String)
        XCTAssertTrue(userId.hasPrefix("budgetr-"))
        _ = try await c.startHostedLink() // reuses the per-install user id
        XCTAssertEqual((t.bodies("/link/token/create").last?["user"] as? [String: Any])?["client_user_id"] as? String, userId)

        let outcome = try await c.waitForOutcome(linkToken: session.linkToken, attempts: 3, delay: .milliseconds(1))
        XCTAssertEqual(outcome, .linked(publicToken: S.publicToken, institutionName: "First Platypus Bank"))
        XCTAssertEqual(t.bodies("/link/token/get").first?["link_token"] as? String, S.linkToken)
    }

    func testHostedLinkRejectsANonHTTPSURL() async {
        let store = InMemoryPlaidCredentialStore(keys: S.keys())
        let t = FakePlaidTransport(["/link/token/create": [.http(200, #"{"link_token":"l","hosted_link_url":"javascript:alert(1)"}"#)]])
        do {
            _ = try await connector(t, store).startHostedLink()
            XCTFail()
        } catch let e as BankSourceError { XCTAssertEqual(e, .badResponse) } catch { XCTFail("\(error)") }
    }
}
