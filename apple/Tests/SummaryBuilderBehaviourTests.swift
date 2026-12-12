import CoreData
import XCTest

/// The web behaviours the parity fixture encodes, each pinned on its own so a
/// regression names the rule it broke — plus edges the fixture can't show.
final class SummaryBuilderBehaviourTests: XCTestCase {
    private var persistence: PersistenceController!
    private var asOf: Date!
    private var ctx: NSManagedObjectContext { persistence.container.viewContext }

    override func setUpWithError() throws {
        (persistence, asOf) = try LedgerFixtureLoader.loadFixture()
    }

    private func build(at date: Date? = nil, timeZone: TimeZone = TimeZone(identifier: "UTC")!) throws -> Summary {
        try ctx.save()
        return try SummaryBuilder(context: ctx, timeZone: timeZone).buildSummary(asOf: date ?? asOf)
    }

    private func object<T: NSManagedObject>(_ type: T.Type, id: String) throws -> T {
        let req = NSFetchRequest<T>(entityName: String(describing: type))
        req.predicate = NSPredicate(format: "id == %@", id)
        return try XCTUnwrap(ctx.fetch(req).first, id)
    }

    @discardableResult
    private func addTxn(_ id: String, account: String = "sfin:ACT-CC", amount: Double, date: String,
                        name: String, merchant: String? = nil, category: String? = nil, pending: Bool = false) throws -> CDTransaction {
        let t = CDTransaction(context: ctx)
        t.id = id
        t.amount = amount
        t.date = date
        t.name = name
        t.merchantName = merchant
        t.pending = pending
        t.account = try object(CDAccount.self, id: account)
        if let category { t.userCategory = try object(CDCategory.self, id: category) }
        return t
    }

    private func day(_ s: String) -> Int { WebCompat.dayToUnix(s)! }

    // ── Excluded accounts ────────────────────────────────────────────

    func testNetWorthSeriesIncludesExcludedAccountSnapshots() throws {
        let s = try build()
        XCTAssertFalse(s.accounts.contains { $0.id == "acc_hidden" }, "excluded account stays off the list")
        XCTAssertEqual(s.netWorth.cents, 6_093_825, "headline excludes it")
        let oct31 = try XCTUnwrap(s.netWorth.spark.first { $0.d == day("2026-10-31") })
        // 49870.25 + 3890.25 + 14500 − 540.86 − 10210 = 57509.64, + the hidden 99999.
        XCTAssertEqual(oct31.cents, 5_750_964 + 9_999_900, "the series still reads its snapshot")

        try ctx.delete(object(CDAccount.self, id: "acc_hidden"))
        let without = try build()
        XCTAssertEqual(without.netWorth.spark.first { $0.d == day("2026-10-31") }?.cents, 5_750_964)
    }

    func testTapeIncludesExcludedAccountTransactions() throws {
        let s = try build()
        let hidden = try XCTUnwrap(s.recent.first { $0.id == "plaid_tx_hidden1" })
        XCTAssertEqual(hidden.cents, -1_200)
        XCTAssertEqual(hidden.merchant, "Old Bank Fee")
        XCTAssertTrue(s.tape.contains { $0.id == "plaid_tx_hidden1" })
    }

    func testHoldingsInExcludedAccountsDropOut() throws {
        try object(CDAccount.self, id: "acc_brokerage").excluded = true
        let s = try build()
        XCTAssertTrue(s.positions.isEmpty)
        XCTAssertEqual(s.investments?.valueCents, 0)
        XCTAssertNil(s.positionPx)
        XCTAssertEqual(s.investments?.spark.count, 5, "the investments spark reads raw snapshots, excluded or not")
    }

    // ── Budget spend ─────────────────────────────────────────────────

    func testBudgetSpendCountsOnlyPositiveSettledAmounts() throws {
        var s = try build()
        // Amazon 268.99 out, 25.00 refunded: the refund does not net off.
        XCTAssertEqual(s.budgets.first { $0.category == "cat_shopping" }?.spentCents, 26_899)
        // Spotify 19.99 is pending: Netflix alone.
        XCTAssertEqual(s.budgets.first { $0.category == "cat_subs" }?.spentCents, 1_549)

        try addTxn("t_refund", amount: -100, date: "2026-11-12", name: "WHOLE FOODS REFUND", category: "cat_groceries")
        s = try build()
        XCTAssertEqual(s.budgets.first { $0.category == "cat_groceries" }?.spentCents, 15_603)
    }

    func testZeroBudgetsAreDroppedAndStateIsPrecomputed() throws {
        let s = try build()
        XCTAssertNil(s.budgets.first { $0.category == "cat_transport" }, "a zero budget is not a budget")
        XCTAssertEqual(s.budgets.first { $0.category == "cat_rent" }?.state, "warn", "100% of limit")
        XCTAssertEqual(s.budgets.first { $0.category == "cat_shopping" }?.state, "over")
        XCTAssertEqual(SummaryBuilder.budgetState(spentCents: 85, limitCents: 100), "warn")
        XCTAssertEqual(SummaryBuilder.budgetState(spentCents: 84, limitCents: 100), "ok")
        XCTAssertEqual(SummaryBuilder.budgetState(spentCents: 1, limitCents: 0), "over")
    }

    func testFlexibleSeriesOnlyWhenABudgetIsFixed() throws {
        XCTAssertNotNil(try build().flexibleSpendByDay)
        // Unflagged, rent is still fixed: it has landed in one charge the size
        // of its budget in the months before this one (web `looksFixed`).
        let rent = try object(CDBudget.self, id: "bud_rent")
        rent.fixed = false
        XCTAssertEqual(try build().budgets.first { $0.category == "cat_rent" }?.fixed, true)
        // Switching fixed off by hand also stops the detection.
        rent.fixedAuto = false
        let s = try build()
        XCTAssertNil(s.flexibleSpendByDay)
        XCTAssertTrue(s.budgets.allSatisfy { $0.fixed == nil }, "fixed is sent only when true")
    }

    func testSplitsAttributeSpendAndConfirmedMatchesDropOut() throws {
        // Split the Whole Foods run: 100 groceries, 56.03 food.
        let wf = try object(CDTransaction.self, id: "sfin:ACT-CC:n04")
        for (i, (amount, cat)) in [(100.0, "cat_groceries"), (56.03, "cat_food")].enumerated() {
            let sp = CDTransactionSplit(context: ctx)
            sp.id = "split\(i)"
            sp.amount = amount
            sp.transaction = wf
            sp.category = try object(CDCategory.self, id: cat)
        }
        var s = try build()
        XCTAssertEqual(s.budgets.first { $0.category == "cat_groceries" }?.spentCents, 10_000)
        XCTAssertEqual(s.budgets.first { $0.category == "cat_food" }?.spentCents, 12_650 + 5_603)

        // A confirmed refund match takes both Amazon legs out of spend.
        let m = CDTransactionMatch(context: ctx)
        m.id = "m1"
        m.txnAId = "sfin:ACT-CC:n07"
        m.txnBId = "sfin:ACT-CC:n08"
        m.kind = "refund"
        m.status = "confirmed"
        s = try build()
        XCTAssertEqual(s.budgets.first { $0.category == "cat_shopping" }?.spentCents, 0)
        XCTAssertTrue(s.recent.contains { $0.id == "sfin:ACT-CC:n07" }, "still on the tape")
    }

    // ── Alerts ───────────────────────────────────────────────────────

    func testAlertsComeFromAnomalyDetection() throws {
        var s = try build()
        XCTAssertEqual(s.alerts.map(\.id), ["spike:SUSHI ZEN:2026-11", "spike:Whole Foods:2026-11"])

        // Dismissed → gone; snoozed into the past → back.
        let d = CDDismissedAlert(context: ctx)
        d.alertKey = "spike:SUSHI ZEN:2026-11"
        s = try build()
        XCTAssertEqual(s.alerts.map(\.id), ["spike:Whole Foods:2026-11"])
        d.snoozeUntil = "2026-11-17"
        XCTAssertEqual(try build().alerts.count, 2)
        d.snoozeUntil = "2026-11-18"
        XCTAssertEqual(try build().alerts.count, 1, "a snooze through today still holds")
    }

    func testDuplicateAndCreepAlerts() throws {
        try addTxn("dup_a", amount: 120, date: "2026-11-05", name: "BEST BUY 0042", merchant: "Best Buy")
        try addTxn("dup_b", amount: 120, date: "2026-11-07", name: "BEST BUY 0042", merchant: "Best Buy")
        let netflix = try object(CDRecurringStream.self, id: "rs_netflix")
        netflix.lastAmount = 19.99
        let s = try build()

        let dup = try XCTUnwrap(s.alerts.first { $0.id == "duplicate:Best Buy:dup_b" })
        XCTAssertEqual(dup.kind, "other")
        XCTAssertEqual(dup.ts, day("2026-11-07"))
        XCTAssertEqual(dup.text, "Possible duplicate charge at Best Buy — Two $120 charges on 2026-11-05 and 2026-11-07.")

        let creep = try XCTUnwrap(s.alerts.first { $0.id == "creep:rs_netflix:19.99" })
        XCTAssertEqual(creep.text, "Netflix went up 29% — Latest charge $19.99 is above the usual $15.49.")
        XCTAssertEqual(creep.ts, day("2026-11-12"))
        XCTAssertEqual(s.alerts.last?.id, dup.id, "newest first, so the oldest last")
    }

    // ── Months, windows, zones ───────────────────────────────────────

    /// Standalone (SimpleFIN) has no provider categories: with the option on,
    /// money out with no category counts in the daily series; money in, pending
    /// rows and budgets are untouched. Off (the default) stays the web's rule.
    func testUncategorizedSpendCountsOnlyWhenAskedTo() throws {
        let day = "2026-11-16"
        let dayUnix = try XCTUnwrap(WebCompat.dayToUnix(day))
        let before = try build()
        try addTxn("u-out", amount: 12.34, date: day, name: "MYSTERY SHOP")
        try addTxn("u-in", amount: -500, date: day, name: "MYSTERY DEPOSIT")
        try addTxn("u-pending", amount: 9, date: day, name: "MYSTERY HOLD", pending: true)
        func cents(_ s: Summary) -> Int { s.spendByDay?.first { $0.d == dayUnix }?.cents ?? 0 }

        let off = try build()
        XCTAssertEqual(cents(off), cents(before), "default matches the web: uncategorized is not spend")

        try ctx.save()
        let on = try SummaryBuilder(context: ctx, countUncategorized: true).buildSummary(asOf: asOf)
        XCTAssertEqual(cents(on), cents(before) + 1234)
        XCTAssertEqual(on.budgets, before.budgets)
        XCTAssertEqual(on.budgetSpendByDay, before.budgetSpendByDay)
    }

    /// 10:55 PM in Los Angeles on Nov 30 is already Dec 1 in UTC. Judged on
    /// the phone's clock the budget month is still November, even with a row
    /// the bank has already dated Dec 1; judged in UTC it has rolled over.
    func testBudgetMonthFollowsTheGivenZoneNotUTC() throws {
        let la = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let evening = Date(timeIntervalSince1970: TimeInterval(day("2026-12-01") + 6 * 3_600 + 55 * 60))
        try addTxn("tz-dec1", amount: 9, date: "2026-12-01", name: "BLUE BOTTLE", category: "cat_food")
        try ctx.save()
        func food(_ s: Summary) -> Int? { s.budgets.first { $0.category == "cat_food" }?.spentCents }

        let utc = try SummaryBuilder(context: ctx).buildSummary(asOf: evening)
        let local = try SummaryBuilder(context: ctx, timeZone: la).buildSummary(asOf: evening)
        XCTAssertEqual(food(utc), 900, "December in UTC")
        XCTAssertEqual(food(local), 12_650, "still November in Los Angeles")
    }

    func testBudgetMonthFallsBackToLatestSettledMonth() throws {
        // 2026-12-02 UTC: December has no settled transaction yet.
        let dec2 = Date(timeIntervalSince1970: TimeInterval(day("2026-12-02") + 3_600))
        let s = try build(at: dec2)
        XCTAssertEqual(s.budgets.first { $0.category == "cat_food" }?.spentCents, 12_650, "still November")
        XCTAssertEqual(s.budgetSpendByDay?.first?.d, day("2026-11-01"))
        XCTAssertEqual(s.tape.last?.ts, day("2026-11-01"), "ledger window: first of last month")

        // One settled December row flips the budget month.
        try addTxn("dec1", amount: 9, date: "2026-12-01", name: "BLUE BOTTLE", category: "cat_food")
        let flipped = try build(at: dec2)
        XCTAssertEqual(flipped.budgets.first { $0.category == "cat_food" }?.spentCents, 900)
    }

    func testTimeZoneOnlyMovesTodayNotDayStamps() throws {
        // 2026-11-01T03:00Z is still Oct 31 in Los Angeles.
        let instant = Date(timeIntervalSince1970: TimeInterval(day("2026-11-01") + 3 * 3_600))
        let utc = try build(at: instant)
        let la = try build(at: instant, timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        XCTAssertEqual(utc.tape.map(\.ts).min(), day("2026-10-01"), "UTC: November, so October onwards")
        XCTAssertEqual(la.tape.map(\.ts).min(), day("2026-09-01"), "LA: still October, so September onwards")
        XCTAssertTrue(la.tape.allSatisfy { $0.ts % 86_400 == 0 }, "day stamps stay 00:00 UTC")
    }

    func testTapeOrderingAndCaps() throws {
        for i in 0..<45 {
            try addTxn(String(format: "bulk%02d", i), amount: 1, date: "2026-11-18", name: "COFFEE")
        }
        let s = try build()
        XCTAssertEqual(s.recent.count, 40)
        // SQL took the 40 highest ids of the day (id DESC: p02, bulk44…bulk06);
        // the wire re-sorts them ascending.
        XCTAssertEqual(s.recent.first?.id, "bulk06")
        XCTAssertEqual(s.recent.last?.id, "sfin:ACT-CHK:p02")
        XCTAssertEqual(s.recent.filter { $0.ts == day("2026-11-18") }.count, 40)
        XCTAssertEqual(s.ledger?.count, 28 + 45)
    }

    // ── Empty ledger ─────────────────────────────────────────────────

    func testEmptyLedgerBuildsAZeroSummary() throws {
        let empty = PersistenceController(inMemory: true)
        let s = try SummaryBuilder(persistence: empty).buildSummary(asOf: asOf)
        XCTAssertEqual(s.v, SummaryContract.version)
        XCTAssertEqual(s.asOf, 1_795_014_000)
        XCTAssertEqual(s.netWorth, .init(cents: 0, spark: []))
        XCTAssertTrue(s.accounts.isEmpty && s.budgets.isEmpty && s.recent.isEmpty && s.positions.isEmpty && s.alerts.isEmpty)
        XCTAssertEqual(s.ledger, [])
        XCTAssertEqual(s.spendByDay, [])
        XCTAssertEqual(s.budgetSpendByDay, [])
        XCTAssertNil(s.flexibleSpendByDay)
        XCTAssertNil(s.positionPx)
        XCTAssertEqual(s.investments, .init(valueCents: 0, spark: [], sectors: []))
        XCTAssertEqual(s.categories, [])
        XCTAssertEqual(s.people, [])
        XCTAssertNil(s.recaps)
        // And it survives the wire format the phone caches it in.
        XCTAssertEqual(try SummaryContract.decode(JSONEncoder().encode(s)), s)
    }
}

/// The JS / SQLite number and string rules the builder reproduces.
final class WebCompatTests: XCTestCase {
    func testJsRoundRoundsHalvesUp() {
        XCTAssertEqual(WebCompat.jsRound(2.5), 3)
        XCTAssertEqual(WebCompat.jsRound(-2.5), -2)
        XCTAssertEqual(WebCompat.jsRound(0.49999999999999994), 0)
        XCTAssertEqual(WebCompat.cents(4210.55), 421_055)
        XCTAssertEqual(WebCompat.cents(-812.4), -81_240)
    }

    func testToFixedMatchesJS() {
        XCTAssertEqual(WebCompat.toFixed(3.25, 1), "3.3", "exact tie goes up, unlike printf")
        XCTAssertEqual(WebCompat.toFixed(1.005, 2), "1.00", "1.005 is below the tie in binary")
        XCTAssertEqual(WebCompat.toFixed(54.1 / (48.5 / 3), 1), "3.3")
        XCTAssertEqual(WebCompat.toFixed(29.05, 0), "29")
        XCTAssertEqual(WebCompat.toFixed(9.96, 1), "10.0")
        XCTAssertEqual(WebCompat.toFixed(19.99, 2), "19.99")
    }

    func testCurrencyAndQuantityLabels() {
        XCTAssertEqual(WebCompat.usd(16.166666666666668), "$16.17")
        XCTAssertEqual(WebCompat.usd(54), "$54")
        XCTAssertEqual(WebCompat.usd(1234.5), "$1,234.50")
        XCTAssertEqual(WebCompat.usd(1.005), "$1.01", "ICU rounds the shortest digits, half-expand")
        XCTAssertEqual(WebCompat.quantityLabel(120), "120")
        XCTAssertEqual(WebCompat.quantityLabel(1234.56789), "1,234.5679")
        XCTAssertEqual(WebCompat.quantityLabel(0.5), "0.5")
    }

    func testSqlSumIsCompensated() {
        XCTAssertEqual(WebCompat.sqlSum([0.1, 0.2, 0.3]), 0.6)
        XCTAssertNotEqual(0.1 + 0.2 + 0.3, 0.6, "a plain sum is off by an ulp")
    }

    func testMerchantNames() {
        let clean = TransactionNames.clean
        XCTAssertEqual(clean("TRADER JOES #55", nil), "Trader Joes #")
        XCTAssertEqual(clean("TRANSFER TO SAVINGS", nil), "Transfer TO Savings")
        XCTAssertEqual(clean("SHELL OIL 5741", nil), "Shell Oil")
        XCTAssertEqual(clean("WHATEVER", "  Whole Foods "), "Whole Foods")
        XCTAssertEqual(clean("SQ *BLUE BOTTLE 00123 OAKLAND CA", nil), "Blue Bottle Oakland CA")
        XCTAssertEqual(clean("Zelle payment to BIEL VALLDOSERA SOCIAS for \"Rent\"; Conf# ugtyefxk5", nil),
                       "Zelle → Biel Valldosera Socias · Rent")
        XCTAssertEqual(clean("SCHWAB BROKERAGE DES:MONEYLINK ID:XXXXXXXXXX59584 INDN:MR KEVIN GEORGE CO ID:XXXXX86224 WEB", nil),
                       "Schwab Brokerage · Moneylink")
        XCTAssertEqual(clean("KEEP THE CHANGE TRANSFER TO ACCT 6904", nil), "Keep the Change → 6904")
        XCTAssertEqual(clean("PURCHASE 0607 GOOGLE ELLATION CA XXXXX3861XXXXXXXXXX5598", nil), "Google Ellation")
    }
}
