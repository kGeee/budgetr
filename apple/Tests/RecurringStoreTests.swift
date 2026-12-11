import CoreData
import XCTest

/// RecurringDetector.refresh over Core Data: what it writes, what it never
/// touches, and that a second run changes nothing.
final class RecurringStoreTests: XCTestCase {
    private var persistence: PersistenceController!
    private var ctx: NSManagedObjectContext { persistence.container.viewContext }
    /// 2026-11-18T15:00:00Z — the parity fixture's clock.
    private let now = Date(timeIntervalSince1970: 1_795_014_000)

    override func setUp() {
        persistence = PersistenceController(inMemory: true)
    }

    @discardableResult
    private func account(_ id: String, source: String = "simplefin") -> CDAccount {
        let a = CDAccount(context: ctx)
        a.id = id
        a.name = id
        a.type = "credit"
        a.source = source
        return a
    }

    private func charge(_ account: CDAccount, _ name: String, _ amount: Double, _ dates: [String]) {
        for d in dates {
            let t = CDTransaction(context: ctx)
            t.id = "\(account.id!):\(name):\(d)"
            t.account = account
            t.amount = amount
            t.date = d
            t.name = name
        }
    }

    private func streams() throws -> [CDRecurringStream] {
        ctx.refreshAllObjects()
        let req = NSFetchRequest<CDRecurringStream>(entityName: "CDRecurringStream")
        req.sortDescriptors = [NSSortDescriptor(key: "id", ascending: true)]
        return try ctx.fetch(req)
    }

    private func refresh(at date: Date? = nil) throws -> RecurringDetector.RefreshResult {
        try ctx.save()
        return try RecurringDetector.refresh(in: persistence, now: date ?? now)
    }

    // ── Writes ───────────────────────────────────────────────────────

    func testWritesADetectedStreamInProviderShape() throws {
        charge(account("sfin:CC"), "NETFLIX.COM", 15.49, ["2026-09-12", "2026-10-12", "2026-11-12"])
        let r = try refresh()
        XCTAssertEqual(r, .init(inserted: 1, updated: 0, removed: 0, streams: 1))

        let s = try XCTUnwrap(streams().first)
        XCTAssertEqual(s.id, "det:sfin:CC:outflow:netflix com")
        XCTAssertEqual(s.account?.id, "sfin:CC")
        XCTAssertEqual(s.direction, "outflow")
        XCTAssertEqual(s.frequency, "MONTHLY")
        XCTAssertEqual(s.averageAmount?.doubleValue, 15.49)
        XCTAssertEqual(s.lastAmount?.doubleValue, 15.49)
        XCTAssertEqual(s.lastDate, "2026-11-12")
        XCTAssertEqual(s.predictedNextDate, "2026-12-12")
        XCTAssertEqual(s.streamDescription, "NETFLIX.COM")
        XCTAssertTrue(s.isActive)
        XCTAssertEqual(s.status, "EARLY_DETECTION")
        XCTAssertEqual(s.updatedAt, now)
        XCTAssertNil(s.userLabel)
    }

    func testRefreshIsIdempotent() throws {
        charge(account("sfin:CC"), "NETFLIX.COM", 15.49, ["2026-09-12", "2026-10-12", "2026-11-12"])
        _ = try refresh()
        let later = now.addingTimeInterval(3600)
        XCTAssertEqual(try refresh(at: later), .init(inserted: 0, updated: 0, removed: 0, streams: 1))
        XCTAssertEqual(try streams().count, 1)
        XCTAssertEqual(try streams().first?.updatedAt, now, "nothing changed, so nothing was stamped")
    }

    func testKeepsTheUsersLabelThroughAnUpdate() throws {
        let cc = account("sfin:CC")
        charge(cc, "NETFLIX.COM", 15.49, ["2026-08-12", "2026-09-12", "2026-10-12"])
        _ = try refresh(at: Date(timeIntervalSince1970: 1_792_000_000))
        try streams().first!.userLabel = "Movies"
        charge(cc, "NETFLIX.COM", 17.99, ["2026-11-12"])
        let r = try refresh()
        XCTAssertEqual(r.updated, 1)
        let s = try XCTUnwrap(streams().first)
        XCTAssertEqual(s.userLabel, "Movies")
        XCTAssertEqual(s.lastAmount?.doubleValue, 17.99)
        XCTAssertEqual(s.predictedNextDate, "2026-12-12")
    }

    func testMarksAStoppedStreamInactive() throws {
        charge(account("sfin:CC"), "HBO MAX", 15.99, ["2026-05-08", "2026-06-08", "2026-07-08"])
        _ = try refresh()
        let s = try XCTUnwrap(streams().first)
        XCTAssertFalse(s.isActive)
        XCTAssertEqual(s.status, "TOMBSTONED")
    }

    // ── What it never touches ────────────────────────────────────────

    func testIgnoresPlaidAccounts() throws {
        charge(account("plaid_cc", source: "plaid"), "NETFLIX.COM", 15.49, ["2026-09-12", "2026-10-12", "2026-11-12"])
        XCTAssertEqual(try refresh().streams, 0)
        XCTAssertTrue(try streams().isEmpty)
    }

    func testProviderStreamsAreUntouchedAndTheirAccountIsLeftToTheProvider() throws {
        let (fixture, _) = try LedgerFixtureLoader.loadFixture()
        persistence = fixture
        func snapshot() throws -> [String: [String: String]] {
            Dictionary(uniqueKeysWithValues: try streams().map { s in
                (s.id!, ["label": s.userLabel ?? "", "avg": "\(s.averageAmount?.doubleValue ?? 0)", "next": s.predictedNextDate ?? "",
                         "freq": s.frequency ?? "", "active": "\(s.isActive)", "status": s.status ?? "", "acct": s.account?.id ?? ""])
            })
        }
        let before = try snapshot()
        XCTAssertEqual(Set(before.keys), ["rs_netflix", "rs_payroll", "rs_rent"])

        // Rent and payroll on ACT-CHK repeat, but ACT-CHK has provider streams.
        let r = try refresh()
        XCTAssertEqual(r.streams, 0)
        XCTAssertEqual(try snapshot(), before)
        XCTAssertFalse(ctx.hasChanges)
    }

    func testDetectsOnTheFixtureOnceNoProviderCoversIt() throws {
        let (fixture, _) = try LedgerFixtureLoader.loadFixture()
        persistence = fixture
        for s in try streams() { ctx.delete(s) }
        _ = try refresh()
        let found = try streams()
        XCTAssertEqual(found.map(\.id), ["det:sfin:ACT-CHK:inflow:acme corp payroll", "det:sfin:ACT-CHK:outflow:oak apartments rent"])
        XCTAssertEqual(found.map(\.frequency), ["SEMI_MONTHLY", "MONTHLY"])
        XCTAssertEqual(found.map(\.predictedNextDate), ["2026-12-01", "2026-12-01"], "what Plaid predicted for both")
        XCTAssertEqual(found.map { $0.averageAmount?.doubleValue }, [-3200, 2100])
        // Netflix has two charges and the car loan two: not yet.
    }

    // ── Reconciling ids ──────────────────────────────────────────────

    func testAStreamThatSplitsHandsItsLabelOnAndTheOldRowGoes() throws {
        let cc = account("sfin:CC")
        charge(cc, "APPLE.COM BILL", 2.99, ["2026-08-02", "2026-09-02", "2026-10-02"])
        _ = try refresh(at: Date(timeIntervalSince1970: 1_792_000_000))
        XCTAssertEqual(try streams().map(\.id), ["det:sfin:CC:outflow:apple com bill"])
        try streams().first!.userLabel = "iCloud"

        charge(cc, "APPLE.COM BILL", 14.99, ["2026-08-19", "2026-09-19", "2026-10-19"])
        let r = try refresh()
        XCTAssertEqual(r.inserted, 2)
        XCTAssertEqual(r.removed, 1)
        let after = try streams()
        XCTAssertEqual(after.map(\.id), ["det:sfin:CC:outflow:apple com bill:1499", "det:sfin:CC:outflow:apple com bill:299"])
        XCTAssertEqual(after.compactMap(\.userLabel), ["iCloud"], "the label survives on one successor")
    }

    // ── After a sync ─────────────────────────────────────────────────

    func testDetectingLedgerRefreshesAfterASuccessfulApply() throws {
        charge(account("sfin:OTHER"), "NETFLIX.COM", 15.49, ["2026-09-12", "2026-10-12", "2026-11-12"])
        try ctx.save()
        let ledger = RecurringDetectingLedger(LedgerSync(persistence: persistence), container: persistence.container, now: { self.now })
        _ = try ledger.apply(LedgerSyncTests().chase(), connectionId: "sfin_1")
        XCTAssertTrue(try streams().contains { $0.id == "det:sfin:OTHER:outflow:netflix com" })
    }
}
