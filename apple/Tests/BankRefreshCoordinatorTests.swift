import XCTest

// ── Fakes ────────────────────────────────────────────────────────────

private let t0 = Date(timeIntervalSince1970: 1_795_000_000)

private func snapshot(_ name: String = "Chase", at: Date = t0) -> BankSnapshot {
    BankSnapshot(
        provider: .simplefin, fetchedAt: at,
        windowStart: at.addingTimeInterval(-90 * 86_400), windowEnd: at.addingTimeInterval(86_400),
        institutionName: name, accounts: [], messages: []
    )
}

private final class FakeSource: BankSource, @unchecked Sendable {
    let kind = BankProviderKind.simplefin
    let capabilities: BankCapabilities = []
    let connectionId: String
    var result: Result<BankSnapshot, BankSourceError>
    var calls: [(since: Date?, force: Bool)] = []

    init(_ id: String, _ result: Result<BankSnapshot, BankSourceError>) {
        connectionId = id
        self.result = result
    }

    func fetch(since lastSuccessfulFetch: Date?, force: Bool) async throws -> BankSnapshot {
        calls.append((lastSuccessfulFetch, force))
        return try result.get()
    }
}

private final class FakeConnector: BankConnecting, @unchecked Sendable {
    let kind: BankProviderKind
    var sources: [String: FakeSource] = [:]
    var claimResult: Result<String, BankSourceError> = .success("sfin_new")
    /// The source a freshly claimed connection gets.
    var newSource: FakeSource?
    var claimed: [String] = []
    var forgotten: [String] = []

    init(kind: BankProviderKind = .simplefin) { self.kind = kind }

    func connect(setupToken: String) async throws -> String {
        claimed.append(setupToken)
        let id = try claimResult.get()
        if let newSource { sources[id] = newSource }
        return id
    }

    func source(forConnection connectionId: String) throws -> BankSource {
        guard let s = sources[connectionId] else { throw BankSourceError.authRevoked }
        return s
    }

    func forget(connectionId: String) throws { forgotten.append(connectionId) }
}

private final class FakeLedger: LedgerSyncing {
    var applied: [String] = []
    var warnings: [String] = []
    var fails = false

    func apply(_ snapshot: BankSnapshot, connectionId: String) throws -> LedgerSyncResult {
        if fails { throw NSError(domain: "CoreData", code: 1) }
        applied.append(connectionId)
        return LedgerSyncResult(accounts: snapshot.accounts.count, warnings: warnings)
    }
}

private final class FakeStore: BankConnectionStore {
    var rows: [BankConnection] = []
    var failures: [(id: String, error: BankSourceError)] = []
    var upserts: [(id: String, provider: BankProviderKind, name: String)] = []
    var removed: [String] = []
    var upsertFails = false

    func connections() throws -> [BankConnection] { rows }
    func connection(id: String) throws -> BankConnection? { rows.first { $0.id == id } }

    func upsertConnection(id: String, provider: BankProviderKind, displayName: String, at: Date) throws {
        if upsertFails { throw NSError(domain: "CoreData", code: 2) }
        upserts.append((id, provider, displayName))
        if let i = rows.firstIndex(where: { $0.id == id }) {
            rows[i].status = .active
            rows[i].lastError = nil
        } else {
            rows.append(BankConnection(id: id, provider: provider, displayName: displayName, status: .active, lastSyncAt: nil, lastError: nil, accountCount: 0))
        }
    }

    func recordFailure(id: String, error: BankSourceError, at: Date) throws {
        failures.append((id, error))
    }

    func removeConnection(id: String) throws {
        removed.append(id)
        rows.removeAll { $0.id == id }
    }
}

private func row(_ id: String, _ name: String, provider: BankProviderKind = .simplefin, lastSync: Date? = nil) -> BankConnection {
    BankConnection(id: id, provider: provider, displayName: name, status: .active, lastSyncAt: lastSync, lastError: nil, accountCount: 2)
}

// ── Tests ────────────────────────────────────────────────────────────

@MainActor
final class BankRefreshCoordinatorTests: XCTestCase {
    private var connector: FakeConnector!
    private var ledger: FakeLedger!
    private var store: FakeStore!

    override func setUp() async throws {
        connector = FakeConnector()
        ledger = FakeLedger()
        store = FakeStore()
    }

    private func make(_ connectors: [BankConnecting]? = nil) -> BankRefreshCoordinator {
        BankRefreshCoordinator(
            connectors: connectors ?? [connector],
            ledger: ledger, store: store,
            now: { t0 },
            formatRetry: { "at \(Int($0.timeIntervalSince(t0)))s" }
        )
    }

    private func add(_ id: String, _ name: String, _ result: Result<BankSnapshot, BankSourceError>, lastSync: Date? = nil) -> FakeSource {
        let s = FakeSource(id, result)
        connector.sources[id] = s
        store.rows.append(row(id, name, lastSync: lastSync))
        return s
    }

    // Refresh

    func testHealthyRefreshAppliesEverySnapshotAndReturnsNil() async {
        let last = t0.addingTimeInterval(-7_200)
        let a = add("sfin_a", "Chase", .success(snapshot("Chase")), lastSync: last)
        _ = add("sfin_b", "Fidelity", .success(snapshot("Fidelity")))

        let message = await make().refreshBanks(manual: false)

        XCTAssertNil(message)
        XCTAssertEqual(ledger.applied, ["sfin_a", "sfin_b"])
        XCTAssertEqual(a.calls.first?.since, last, "fetches from the last successful sync")
        XCTAssertEqual(a.calls.first?.force, false, "refresh never forces")
        XCTAssertTrue(store.failures.isEmpty)
    }

    func testManualRefreshStillNeverForces() async {
        let a = add("sfin_a", "Chase", .success(snapshot()))
        _ = await make().refreshBanks(manual: true)
        XCTAssertEqual(a.calls.map(\.force), [false])
    }

    func testAutomaticRateLimitIsSilentAndNotRecorded() async {
        _ = add("sfin_a", "Chase", .failure(.rateLimited(retryAfter: t0.addingTimeInterval(1_800))))
        let message = await make().refreshBanks(manual: false)
        XCTAssertNil(message)
        XCTAssertTrue(store.failures.isEmpty)
        XCTAssertTrue(ledger.applied.isEmpty)
    }

    func testManualRateLimitSaysWhenToRetryAndIsNotRecorded() async {
        _ = add("sfin_a", "Chase", .failure(.rateLimited(retryAfter: t0.addingTimeInterval(1_800))))
        let message = await make().refreshBanks(manual: true)
        XCTAssertEqual(message, "Chase synced recently. Try again after at 1800s.")
        XCTAssertTrue(store.failures.isEmpty)
    }

    func testManualRateLimitWithoutRetryTime() async {
        _ = add("sfin_a", "Chase", .failure(.rateLimited(retryAfter: nil)))
        let message = await make().refreshBanks(manual: true)
        XCTAssertEqual(message, "Chase synced recently. Banks update about once an hour, so try again later.")
        XCTAssertTrue(store.failures.isEmpty)
    }

    func testFailureIsRecordedAndTheLoopContinues() async {
        _ = add("sfin_a", "Chase", .failure(.paymentRequired))
        _ = add("sfin_b", "Fidelity", .success(snapshot("Fidelity")))

        let message = await make().refreshBanks(manual: false)

        XCTAssertEqual(message, "Chase: \(BankSourceError.paymentRequired.userMessage)")
        XCTAssertEqual(store.failures.map(\.id), ["sfin_a"])
        XCTAssertEqual(store.failures.first?.error, .paymentRequired)
        XCTAssertEqual(ledger.applied, ["sfin_b"], "a failing connection doesn't stop the next")
    }

    func testMissingCredentialIsRecordedAsRevoked() async {
        store.rows.append(row("sfin_gone", "Ally"))
        let message = await make().refreshBanks(manual: false)
        XCTAssertEqual(store.failures.first?.error, .authRevoked)
        XCTAssertEqual(message, "Ally: \(BankSourceError.authRevoked.userMessage)")
    }

    func testSeveralProblemsBecomeOneSentence() async {
        _ = add("sfin_a", "Chase", .failure(.authRevoked))
        _ = add("sfin_b", "Fidelity", .failure(.transport("offline")))
        _ = add("sfin_c", "Ally", .failure(.badResponse))
        let message = await make().refreshBanks(manual: false)
        XCTAssertEqual(message, "Chase: \(BankSourceError.authRevoked.userMessage) (+2 more in Connections)")
        XCTAssertEqual(store.failures.count, 3)
    }

    func testProviderWarningsAreSurfacedNotRecorded() async {
        _ = add("sfin_a", "Chase", .success(snapshot()))
        ledger.warnings = ["Chase: Re-authenticate at your bank."]
        let message = await make().refreshBanks(manual: false)
        XCTAssertEqual(message, "Chase: Re-authenticate at your bank.")
        XCTAssertTrue(store.failures.isEmpty, "ledger sync records warnings itself")
    }

    func testLedgerSaveFailureIsReportedButNotAProviderFailure() async {
        _ = add("sfin_a", "Chase", .success(snapshot("Chase")))
        ledger.fails = true
        let message = await make().refreshBanks(manual: false)
        XCTAssertEqual(message, "Couldn't save Chase's latest transactions on this device.")
        XCTAssertTrue(store.failures.isEmpty)
    }

    func testConnectionWithoutAConnectorIsSkipped() async {
        store.rows.append(row("item_plaid", "Chase", provider: .plaid))
        let message = await make().refreshBanks(manual: true)
        XCTAssertNil(message)
        XCTAssertTrue(store.failures.isEmpty)
    }

    func testRefreshOneConnection() async {
        let a = add("sfin_a", "Chase", .success(snapshot()))
        let b = add("sfin_b", "Fidelity", .success(snapshot()))
        let message = await make().refresh(connectionId: "sfin_b", manual: true)
        XCTAssertNil(message)
        XCTAssertTrue(a.calls.isEmpty)
        XCTAssertEqual(b.calls.map(\.force), [false])
    }

    // Connect

    func testConnectClaimsUpsertsAndForcesTheFirstSync() async throws {
        let fresh = FakeSource("sfin_new", .success(snapshot()))
        connector.newSource = fresh

        let outcome = try await make().connect(setupToken: "  aHR0cHM6Ly9leGFtcGxl \n", provider: .simplefin)

        XCTAssertEqual(outcome, BankConnectOutcome(connectionId: "sfin_new", firstSyncMessage: nil))
        XCTAssertEqual(connector.claimed, ["aHR0cHM6Ly9leGFtcGxl"], "token is trimmed")
        XCTAssertEqual(store.upserts.first?.id, "sfin_new")
        XCTAssertEqual(store.upserts.first?.name, "SimpleFIN")
        XCTAssertEqual(fresh.calls.map(\.force), [true], "the first fetch skips the throttle")
        XCTAssertNil(fresh.calls.first?.since)
        XCTAssertEqual(ledger.applied, ["sfin_new"])
    }

    func testConnectWithABadTokenThrowsAndSavesNothing() async {
        connector.claimResult = .failure(.setupTokenAlreadyUsed)
        do {
            _ = try await make().connect(setupToken: "abc", provider: .simplefin)
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? BankSourceError, .setupTokenAlreadyUsed)
        }
        XCTAssertTrue(store.upserts.isEmpty)
    }

    func testConnectWithAnEmptyTokenNeverClaims() async {
        do {
            _ = try await make().connect(setupToken: "   ", provider: .simplefin)
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual((error as? BankSourceError)?.code, "SIMPLEFIN_BAD_TOKEN")
        }
        XCTAssertTrue(connector.claimed.isEmpty)
    }

    func testConnectToAProviderThisBuildLacks() async {
        do {
            _ = try await make().connect(setupToken: "abc", provider: .plaid)
            XCTFail("expected a throw")
        } catch {
            let e = error as? BankSourceError
            XCTAssertEqual(e?.code, "PROVIDER_UNAVAILABLE")
            XCTAssertEqual(e?.userMessage, "Plaid isn't available in this build of budgetr yet.")
        }
    }

    func testConnectKeepsTheConnectionWhenTheFirstSyncFails() async throws {
        connector.newSource = FakeSource("sfin_new", .failure(.transport("timeout")))
        let outcome = try await make().connect(setupToken: "abc", provider: .simplefin)
        XCTAssertEqual(outcome.connectionId, "sfin_new")
        XCTAssertEqual(outcome.firstSyncMessage, "SimpleFIN: \(BankSourceError.transport("").userMessage)")
        XCTAssertEqual(store.rows.map(\.id), ["sfin_new"])
        XCTAssertEqual(store.failures.first?.id, "sfin_new")
    }

    func testConnectForgetsTheCredentialWhenTheRowCantBeSaved() async {
        store.upsertFails = true
        do {
            _ = try await make().connect(setupToken: "abc", provider: .simplefin)
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual((error as? BankSourceError)?.code, "LOCAL_SAVE_FAILED")
        }
        XCTAssertEqual(connector.forgotten, ["sfin_new"])
    }

    // Disconnect

    func testDisconnectForgetsAndRemoves() throws {
        _ = add("sfin_a", "Chase", .success(snapshot()))
        try make().disconnect(id: "sfin_a")
        XCTAssertEqual(connector.forgotten, ["sfin_a"])
        XCTAssertEqual(store.removed, ["sfin_a"])
        XCTAssertTrue(store.rows.isEmpty)
    }

    func testDisconnectOnlyAsksTheMatchingProvider() throws {
        let plaid = FakeConnector(kind: .plaid)
        _ = add("sfin_a", "Chase", .success(snapshot()))
        try make([connector, plaid]).disconnect(id: "sfin_a")
        XCTAssertEqual(connector.forgotten, ["sfin_a"])
        XCTAssertTrue(plaid.forgotten.isEmpty)
    }

    func testCombine() {
        XCTAssertNil(BankRefreshCoordinator.combine([]))
        XCTAssertEqual(BankRefreshCoordinator.combine(["a"]), "a")
        XCTAssertEqual(BankRefreshCoordinator.combine(["a", "b"]), "a (+1 more in Connections)")
    }
}
