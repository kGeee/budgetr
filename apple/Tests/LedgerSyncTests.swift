import CoreData
import XCTest

/// Phase 2: `LedgerSync` against an in-memory store. Ports
/// web/lib/simplefin-sync.test.ts — first sync, idempotent re-sync, overlap,
/// user overlays, pending → posted, balance snapshots, kept account types,
/// reconnecting, provider messages — plus tag rules, holdings and scale.
final class LedgerSyncTests: XCTestCase {
    static let now: TimeInterval = 1_765_000_000 // 2025-12-06
    static let day: TimeInterval = 86_400
    static let connA = "sfin_aaaaaaaaaaaaaaaa"
    static let connB = "sfin_bbbbbbbbbbbbbbbb"

    var persistence: PersistenceController!
    var sync: LedgerSync!

    override func setUp() {
        super.setUp()
        persistence = PersistenceController(inMemory: true)
        sync = LedgerSync(persistence: persistence)
    }

    // MARK: First sync from the web fixture

    func testFirstSyncFromFixtureMatchesWeb() throws {
        let expected = try ExpectedFixture.load()
        let r = try sync.apply(expected.snapshot(), connectionId: Self.connA)

        XCTAssertEqual(r.accounts, 4)
        XCTAssertEqual(r.added, 7)
        XCTAssertEqual(r.modified, 0)
        XCTAssertEqual(r.removed, 0)
        XCTAssertEqual(r.warnings, expected.warnings)

        let ctx = fresh()
        let item = try XCTUnwrap(fetch(CDItem.self, ctx).first)
        XCTAssertEqual(item.id, Self.connA)
        XCTAssertEqual(item.source, "simplefin")
        XCTAssertEqual(item.institutionName, "Chase, Fidelity")
        XCTAssertEqual(item.lastSyncAt, Date(timeIntervalSince1970: Self.now))
        XCTAssertEqual(item.status, "error")
        XCTAssertEqual(item.error, "simplefin:Fidelity: Re-authenticate at your bank.")
        XCTAssertEqual(BankConnection.describe(error: item.error), "Fidelity: Re-authenticate at your bank.")

        for e in expected.accounts {
            let a = try XCTUnwrap(account(e.id, ctx), e.id)
            XCTAssertEqual(a.type, e.type, e.id)
            XCTAssertEqual(a.subtype, e.subtype, e.id)
            XCTAssertEqual(a.name, e.name, e.id)
            XCTAssertEqual(a.source, "simplefin")
            XCTAssertEqual(a.currentBalance?.doubleValue, e.currentBalance, e.id)
            XCTAssertEqual(a.availableBalance?.doubleValue, e.availableBalance, e.id)
            XCTAssertEqual(a.item?.id, Self.connA)
            let snaps = (a.balanceSnapshots as? Set<CDBalanceSnapshot>) ?? []
            XCTAssertEqual(snaps.count, 1, e.id)
            XCTAssertEqual(snaps.first?.date, e.snapshot.date, e.id)
            XCTAssertEqual(snaps.first?.balance ?? .nan, e.snapshot.balance, accuracy: 0.0001, e.id)
            XCTAssertEqual(a.transactions?.count, e.transactions.count, e.id)
        }
        let grocery = try XCTUnwrap(txn("sfin:ACT-CHK:t1", ctx))
        XCTAssertEqual(grocery.amount, 42.1, accuracy: 0.0001)
        XCTAssertEqual(grocery.date, "2025-12-03")
        XCTAssertNil(grocery.category)
        XCTAssertFalse(grocery.reviewed)
        XCTAssertTrue(try XCTUnwrap(txn("sfin:ACT-CHK:p1", ctx)).pending)
        XCTAssertEqual(try XCTUnwrap(txn("sfin:ACT-CHK:t2", ctx)).amount, -2500)
    }

    // MARK: Idempotence and overlap

    func testReapplyingTheSameSnapshotChangesNothing() throws {
        let snapshot = try ExpectedFixture.load().snapshot()
        _ = try sync.apply(snapshot, connectionId: Self.connA)

        var saves = 0
        let token = NotificationCenter.default.addObserver(
            forName: .NSManagedObjectContextDidSave, object: nil, queue: nil) { _ in saves += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        let r = try sync.apply(snapshot, connectionId: Self.connA)
        XCTAssertEqual(r.added, 0)
        XCTAssertEqual(r.modified, 7, "web counts every re-read row as modified")
        XCTAssertEqual(r.removed, 0)
        XCTAssertEqual(saves, 0, "an identical snapshot leaves nothing to save")

        let ctx = fresh()
        XCTAssertEqual(try count(CDTransaction.self, ctx), 7)
        XCTAssertEqual(try count(CDAccount.self, ctx), 4)
        XCTAssertEqual(try count(CDBalanceSnapshot.self, ctx), 4)
        XCTAssertEqual(try count(CDItem.self, ctx), 1)
    }

    func testOverlappingWindowNeverDuplicates() throws {
        _ = try sync.apply(chase(), connectionId: Self.connA)
        var later = draft(at: Self.now + Self.day, windowStart: Self.now - 5 * Self.day)
        later.accounts[0].transactions.append(tx("ACT-CHK", "t4", 15, daysAgo: -1, name: "COFFEE"))
        let r = try sync.apply(later.build(), connectionId: Self.connA)

        XCTAssertEqual(r.added, 1)
        XCTAssertEqual(r.modified, 4)
        XCTAssertEqual(r.removed, 0)
        XCTAssertEqual(try ids(fresh()), ["sfin:ACT-CC:c1t", "sfin:ACT-CHK:p1", "sfin:ACT-CHK:t1",
                                          "sfin:ACT-CHK:t2", "sfin:ACT-CHK:t4"])
    }

    // MARK: User overlays

    func testUserOverlaysSurviveAResync() throws {
        _ = try sync.apply(chase(), connectionId: Self.connA)
        let ctx = fresh()
        let t1 = try XCTUnwrap(txn("sfin:ACT-CHK:t1", ctx))
        let category = CDCategory(context: ctx); category.id = "cat_groceries"; category.name = "Groceries"
        let tag = CDTag(context: ctx); tag.id = "tag_home"; tag.name = "home"
        let split = CDTransactionSplit(context: ctx); split.id = "split1"; split.amount = 10
        t1.userCategory = category
        t1.reviewed = true
        t1.notes = "weekly shop"
        t1.addToTags(tag)
        t1.addToSplits(split)
        try XCTUnwrap(account("sfin:ACT-CC", ctx)).excluded = true
        try ctx.save()

        var later = draft(at: Self.now + Self.day, windowStart: Self.now - 5 * Self.day)
        later.accounts[0].transactions[0].amount = 43.5        // the bank corrected it
        later.accounts[0].transactions[0].name = "GROCERY STORE #12"
        let r = try sync.apply(later.build(), connectionId: Self.connA)
        XCTAssertEqual(r.added, 0)
        XCTAssertEqual(r.modified, 4)

        let check = fresh()
        let after = try XCTUnwrap(txn("sfin:ACT-CHK:t1", check))
        XCTAssertEqual(after.amount, 43.5, "provider fields are refreshed")
        XCTAssertEqual(after.name, "GROCERY STORE #12")
        XCTAssertEqual(after.userCategory?.id, "cat_groceries")
        XCTAssertTrue(after.reviewed)
        XCTAssertEqual(after.notes, "weekly shop")
        XCTAssertEqual((after.tags as? Set<CDTag>)?.map(\.id), ["tag_home"])
        XCTAssertEqual(after.splits?.count, 1)
        XCTAssertEqual(try XCTUnwrap(account("sfin:ACT-CC", check)).excluded, true)
    }

    // MARK: Pending → posted

    func testPendingReplacedByPostedOnlyInsideTheWindow() throws {
        var first = draft()
        // A pending row from long ago (outside any later window) and one on the card.
        first.accounts[0].transactions.append(tx("ACT-CHK", "pOld", 5, daysAgo: 40, name: "OLD HOLD", pending: true))
        first.accounts[1].transactions.append(tx("ACT-CC", "pCC", 7, daysAgo: 1, name: "CARD HOLD", pending: true))
        _ = try sync.apply(first.build(), connectionId: Self.connA)

        var later = draft(at: Self.now + 2 * 3600, windowStart: Self.now - 5 * Self.day)
        later.accounts[0].transactions.removeAll { $0.id.hasSuffix(":p1") }
        later.accounts[0].transactions.append(tx("ACT-CHK", "t3", 9.99, daysAgo: 0, name: "STREAMING"))
        later.accounts[1].transactions.append(tx("ACT-CC", "pCC", 7, daysAgo: 1, name: "CARD HOLD", pending: true))
        let r = try sync.apply(later.build(), connectionId: Self.connA)

        XCTAssertEqual(r.removed, 1)
        XCTAssertEqual(r.added, 1)
        let ctx = fresh()
        XCTAssertNil(try txn("sfin:ACT-CHK:p1", ctx), "posted under a new id → the pending copy goes")
        XCTAssertEqual(try txn("sfin:ACT-CHK:t3", ctx)?.pending, false)
        XCTAssertNotNil(try txn("sfin:ACT-CHK:pOld", ctx), "pending rows outside the window are never touched")
        XCTAssertNotNil(try txn("sfin:ACT-CC:pCC", ctx), "still listed → kept")
        XCTAssertNotNil(try txn("sfin:ACT-CHK:t1", ctx), "posted rows the provider omits are kept")
    }

    // MARK: Balance snapshots

    func testOneSignedBalanceSnapshotPerAccountPerDay() throws {
        var first = draft()
        first.accounts.append(.init(id: "sfin:ACT-LOAN", name: "Auto Loan", type: "loan", subtype: "auto",
                                    currentBalance: 9_000, transactions: []))
        _ = try sync.apply(first.build(), connectionId: Self.connA)

        var sameDay = draft(at: Self.now + 2 * 3600)
        sameDay.accounts[1].currentBalance = 900
        sameDay.accounts.append(.init(id: "sfin:ACT-LOAN", name: "Auto Loan", type: "loan", subtype: "auto",
                                      currentBalance: 8_800, transactions: []))
        _ = try sync.apply(sameDay.build(), connectionId: Self.connA)

        var ctx = fresh()
        var cc = try snapshots("sfin:ACT-CC", ctx)
        XCTAssertEqual(cc.map(\.date), ["2025-12-06"], "a second sync that day updates in place")
        XCTAssertEqual(cc.first?.balance, -900, "credit is negative")
        XCTAssertEqual(cc.first?.type, "credit")
        XCTAssertEqual(try snapshots("sfin:ACT-LOAN", ctx).map(\.balance), [-8_800], "loan is negative")
        XCTAssertEqual(try snapshots("sfin:ACT-CHK", ctx).map(\.balance), [1500.25], "assets as-is")
        XCTAssertEqual(try account("sfin:ACT-CC", ctx)?.currentBalance, 900, "stored owed positive")

        _ = try sync.apply(draft(at: Self.now + Self.day).build(), connectionId: Self.connA)
        ctx = fresh()
        cc = try snapshots("sfin:ACT-CC", ctx)
        XCTAssertEqual(cc.map(\.date), ["2025-12-06", "2025-12-07"])
        XCTAssertEqual(cc.map(\.balance), [-900, -812.4])
    }

    // MARK: Existing accounts

    func testExistingAccountKeepsTypeAndExcluded() throws {
        _ = try sync.apply(chase(), connectionId: Self.connA)
        let ctx = fresh()
        try XCTUnwrap(account("sfin:ACT-CHK", ctx)).type = "investment"
        let cc = try XCTUnwrap(account("sfin:ACT-CC", ctx))
        cc.type = "depository"
        cc.subtype = "checking"
        cc.excluded = true
        try ctx.save()

        _ = try sync.apply(draft(at: Self.now + 2 * 3600).build(), connectionId: Self.connA)
        let check = fresh()
        XCTAssertEqual(try account("sfin:ACT-CHK", check)?.type, "investment")
        let after = try XCTUnwrap(account("sfin:ACT-CC", check))
        XCTAssertEqual(after.type, "depository")
        XCTAssertEqual(after.subtype, "checking")
        XCTAssertTrue(after.excluded)
        XCTAssertEqual(after.currentBalance, -812.4, "re-signed for the kept type, like web storedBalance")
        XCTAssertEqual(try snapshots("sfin:ACT-CC", check).first?.balance, -812.4)
    }

    // MARK: Reconnect

    func testReconnectMovesAccountsToTheNewConnection() throws {
        _ = try sync.apply(chase(), connectionId: Self.connA)
        let ctx0 = fresh()
        try XCTUnwrap(txn("sfin:ACT-CHK:t1", ctx0)).reviewed = true
        try ctx0.save()

        let r = try sync.apply(draft(at: Self.now + Self.day).build(), connectionId: Self.connB)
        XCTAssertEqual(r.added, 0, "history kept, nothing doubled")

        let ctx = fresh()
        XCTAssertEqual(try fetch(CDItem.self, ctx).compactMap(\.id), [Self.connB], "the emptied connection is dropped")
        XCTAssertEqual(try account("sfin:ACT-CHK", ctx)?.item?.id, Self.connB)
        XCTAssertEqual(try account("sfin:ACT-CC", ctx)?.item?.id, Self.connB)
        XCTAssertEqual(try count(CDAccount.self, ctx), 2)
        XCTAssertEqual(try count(CDTransaction.self, ctx), 4)
        XCTAssertEqual(try txn("sfin:ACT-CHK:t1", ctx)?.reviewed, true)
    }

    func testReconnectKeepsAnOldConnectionThatStillHasAccounts() throws {
        _ = try sync.apply(chase(), connectionId: Self.connA)
        var partial = draft(at: Self.now + Self.day)
        partial.accounts.removeLast() // only checking arrives under the new token
        _ = try sync.apply(partial.build(), connectionId: Self.connB)

        let ctx = fresh()
        XCTAssertEqual(Set(try fetch(CDItem.self, ctx).compactMap(\.id)), [Self.connA, Self.connB])
        XCTAssertEqual(try account("sfin:ACT-CC", ctx)?.item?.id, Self.connA)
    }

    // MARK: Provider messages

    func testProviderMessagesFlagTheConnectionAndACleanSyncClearsThem() throws {
        var flagged = draft()
        flagged.messages = [BankProviderMessage(code: "con.auth", text: "Chase: Re-authenticate at your bank.")]
        let r = try sync.apply(flagged.build(), connectionId: Self.connA)
        XCTAssertEqual(r.warnings, ["Chase: Re-authenticate at your bank."])
        XCTAssertEqual(r.added, 4, "the data still lands")

        let store = CoreDataConnectionStore(persistence: persistence)
        var conn = try XCTUnwrap(store.connection(id: Self.connA))
        XCTAssertEqual(conn.status, .error)
        XCTAssertEqual(conn.lastError, "simplefin:Chase: Re-authenticate at your bank.")
        XCTAssertEqual(BankConnection.describe(error: conn.lastError), "Chase: Re-authenticate at your bank.")

        _ = try sync.apply(draft(at: Self.now + 4 * 3600).build(), connectionId: Self.connA)
        conn = try XCTUnwrap(store.connection(id: Self.connA))
        XCTAssertEqual(conn.status, .active)
        XCTAssertNil(conn.lastError)
        XCTAssertEqual(conn.lastSyncAt, Date(timeIntervalSince1970: Self.now + 4 * 3600))
    }

    // MARK: Tag rules

    func testTagRulesApplyToNewTransactionsOnly() throws {
        let ctx = fresh()
        let tag = CDTag(context: ctx); tag.id = "tag_food"; tag.name = "food"
        let rule = CDTagRule(context: ctx); rule.id = "rule1"; rule.pattern = "Grocery"; rule.tag = tag
        try ctx.save()

        _ = try sync.apply(chase(), connectionId: Self.connA)
        var check = fresh()
        let t1 = try XCTUnwrap(txn("sfin:ACT-CHK:t1", check))
        XCTAssertEqual((t1.tags as? Set<CDTag>)?.compactMap(\.id), ["tag_food"], "case-insensitive contains")
        XCTAssertEqual(try txn("sfin:ACT-CHK:t2", check)?.tags?.count, 0)

        // The user takes the tag off; a re-sync must not put it back.
        t1.removeFromTags((t1.tags as? Set<CDTag>)!.first!)
        try check.save()
        _ = try sync.apply(draft(at: Self.now + Self.day).build(), connectionId: Self.connA)
        check = fresh()
        XCTAssertEqual(try txn("sfin:ACT-CHK:t1", check)?.tags?.count, 0)
    }

    // MARK: Holdings

    func testHoldingsUpsertAndDropUnlisted() throws {
        func brokerage(_ holdings: [BankHolding]) -> BankSnapshot {
            var s = draft()
            s.accounts = [.init(id: "sfin:ACT-BRK", name: "Individual", type: "investment", subtype: "brokerage",
                                currentBalance: 1_000, transactions: [], holdings: holdings)]
            return s.build()
        }
        let vti = BankHolding(id: "sfin:ACT-BRK:sfin:sym:VTI", accountId: "sfin:ACT-BRK", securityId: "sfin:sym:VTI",
                              symbol: "VTI", name: "Vanguard Total", quantity: 3, costBasis: 600, price: 250,
                              value: 750, isoCurrencyCode: "USD")
        var aapl = BankHolding(id: "sfin:ACT-BRK:sfin:sym:AAPL", accountId: "sfin:ACT-BRK", securityId: "sfin:sym:AAPL",
                               symbol: "AAPL", name: "Apple", quantity: 1, costBasis: 200, price: 250,
                               value: 250, isoCurrencyCode: "USD")
        _ = try sync.apply(brokerage([vti, aapl]), connectionId: Self.connA)
        _ = try sync.apply(brokerage([vti, aapl]), connectionId: Self.connA)
        var ctx = fresh()
        XCTAssertEqual(try count(CDHolding.self, ctx), 2)
        XCTAssertEqual(try count(CDSecurity.self, ctx), 2)

        aapl.quantity = 2
        aapl.value = 500
        _ = try sync.apply(brokerage([aapl]), connectionId: Self.connA)
        ctx = fresh()
        let holdings = try fetch(CDHolding.self, ctx)
        XCTAssertEqual(holdings.compactMap(\.id), ["sfin:ACT-BRK:sfin:sym:AAPL"])
        XCTAssertEqual(holdings.first?.quantity, 2)
        XCTAssertEqual(holdings.first?.institutionValue, 500)
        XCTAssertEqual(holdings.first?.security?.tickerSymbol, "AAPL")
        XCTAssertEqual(holdings.first?.account?.id, "sfin:ACT-BRK")
    }

    // MARK: Scale

    func testFirstSyncOfThousandsOfTransactions() throws {
        var big = draft()
        big.accounts[0].transactions = (0..<3_000).map {
            tx("ACT-CHK", "bulk\($0)", Double($0 % 97) + 0.5, daysAgo: Double($0 % 85), name: "MERCHANT \($0 % 40)")
        }
        let start = Date()
        let r = try sync.apply(big.build(), connectionId: Self.connA)
        XCTAssertEqual(r.added, 3_001)
        let again = try sync.apply(big.build(), connectionId: Self.connA)
        XCTAssertEqual(again.added, 0)
        XCTAssertEqual(again.modified, 3_001)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20, "two passes over 3,000 rows stay quick")
        XCTAssertEqual(try count(CDTransaction.self, fresh()), 3_001)
    }

    // MARK: - Builders

    /// Mirrors the web test's `chaseSet()`: checking (2 posted + 1 pending) and a card.
    struct SnapshotDraft {
        struct Account {
            var id: String
            var name: String
            var type: String
            var subtype: String?
            var currentBalance: Double?
            var availableBalance: Double? = nil
            var transactions: [BankTransaction]
            var holdings: [BankHolding] = []
        }
        var fetchedAt: Date
        var windowStart: Date
        var accounts: [Account]
        var messages: [BankProviderMessage] = []

        func build() -> BankSnapshot {
            BankSnapshot(
                provider: .simplefin, fetchedAt: fetchedAt, windowStart: windowStart,
                windowEnd: fetchedAt.addingTimeInterval(LedgerSyncTests.day),
                institutionName: "Chase",
                accounts: accounts.map {
                    BankAccount(id: $0.id, name: $0.name, institutionName: "Chase", type: $0.type,
                                subtype: $0.subtype, currentBalance: $0.currentBalance,
                                availableBalance: $0.availableBalance, isoCurrencyCode: "USD",
                                balanceDate: fetchedAt, transactions: $0.transactions, holdings: $0.holdings)
                },
                messages: messages)
        }
    }

    func draft(at: TimeInterval = LedgerSyncTests.now, windowStart: TimeInterval? = nil) -> SnapshotDraft {
        SnapshotDraft(
            fetchedAt: Date(timeIntervalSince1970: at),
            windowStart: Date(timeIntervalSince1970: windowStart ?? (Self.now - 90 * Self.day)),
            accounts: [
                .init(id: "sfin:ACT-CHK", name: "Total Checking", type: "depository", subtype: "checking",
                      currentBalance: 1500.25, availableBalance: 1400, transactions: [
                        tx("ACT-CHK", "t1", 42.10, daysAgo: 3, name: "GROCERY STORE"),
                        tx("ACT-CHK", "t2", -2500, daysAgo: 2, name: "PAYROLL"),
                        tx("ACT-CHK", "p1", 9.99, daysAgo: 1, name: "STREAMING", pending: true),
                      ]),
                .init(id: "sfin:ACT-CC", name: "Sapphire Visa", type: "credit", subtype: "credit card",
                      currentBalance: 812.40, transactions: [
                        tx("ACT-CC", "c1t", 60, daysAgo: 1, name: "RESTAURANT"),
                      ]),
            ])
    }

    func chase() -> BankSnapshot { draft().build() }

    func tx(_ acct: String, _ id: String, _ amount: Double, daysAgo: Double, name: String,
            pending: Bool = false) -> BankTransaction {
        BankTransaction(id: "sfin:\(acct):\(id)", accountId: "sfin:\(acct)", amount: amount,
                        isoCurrencyCode: "USD",
                        date: LedgerDates.day(Date(timeIntervalSince1970: Self.now - daysAgo * Self.day)),
                        name: name, merchantName: nil, pending: pending)
    }

    // MARK: - Reads (always through a fresh context, so nothing is stale)

    func fresh() -> NSManagedObjectContext {
        let ctx = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        ctx.persistentStoreCoordinator = persistence.container.persistentStoreCoordinator
        return ctx
    }

    func fetch<T: NSManagedObject>(_: T.Type, _ ctx: NSManagedObjectContext, _ predicate: NSPredicate? = nil) throws -> [T] {
        let request = NSFetchRequest<T>(entityName: String(describing: T.self))
        request.predicate = predicate
        request.sortDescriptors = [NSSortDescriptor(key: "id", ascending: true)]
        return try ctx.fetch(request)
    }

    func count<T: NSManagedObject>(_ t: T.Type, _ ctx: NSManagedObjectContext) throws -> Int {
        try fetch(t, ctx).count
    }

    func account(_ id: String, _ ctx: NSManagedObjectContext) throws -> CDAccount? {
        try fetch(CDAccount.self, ctx, NSPredicate(format: "id == %@", id)).first
    }

    func txn(_ id: String, _ ctx: NSManagedObjectContext) throws -> CDTransaction? {
        try fetch(CDTransaction.self, ctx, NSPredicate(format: "id == %@", id)).first
    }

    func ids(_ ctx: NSManagedObjectContext) throws -> [String] {
        try fetch(CDTransaction.self, ctx).compactMap(\.id)
    }

    func snapshots(_ accountId: String, _ ctx: NSManagedObjectContext) throws -> [CDBalanceSnapshot] {
        try fetch(CDBalanceSnapshot.self, ctx, NSPredicate(format: "account.id == %@", accountId))
            .sorted { ($0.date ?? "") < ($1.date ?? "") }
    }
}

/// simplefin-expected.json — what the web makes of the raw fixture — as a snapshot.
struct ExpectedFixture: Decodable {
    struct Snap: Decodable { let date: String; let balance: Double }
    struct Account: Decodable {
        let id: String
        let name: String
        let type: String
        let subtype: String?
        let currentBalance: Double?
        let availableBalance: Double?
        let isoCurrencyCode: String?
        let snapshot: Snap
        let transactions: [BankTransaction]
    }
    struct Window: Decodable { let start: TimeInterval; let end: TimeInterval }
    let now: TimeInterval
    let institution: String
    let warnings: [String]
    let firstSyncWindow: Window
    let accounts: [Account]

    static func load() throws -> ExpectedFixture {
        try JSONDecoder().decode(ExpectedFixture.self, from: Fixtures.data("simplefin-expected.json"))
    }

    func snapshot() -> BankSnapshot {
        BankSnapshot(
            provider: .simplefin,
            fetchedAt: Date(timeIntervalSince1970: now),
            windowStart: Date(timeIntervalSince1970: firstSyncWindow.start),
            windowEnd: Date(timeIntervalSince1970: firstSyncWindow.end),
            institutionName: institution,
            accounts: accounts.map {
                BankAccount(id: $0.id, name: $0.name, institutionName: nil, type: $0.type, subtype: $0.subtype,
                            currentBalance: $0.currentBalance, availableBalance: $0.availableBalance,
                            isoCurrencyCode: $0.isoCurrencyCode, balanceDate: Date(timeIntervalSince1970: now),
                            transactions: $0.transactions)
            },
            messages: warnings.map { BankProviderMessage(code: "con.auth", text: $0) })
    }
}
