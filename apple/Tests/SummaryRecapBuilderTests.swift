import CoreData
import XCTest

/// The recaps SummaryBuilder adds when asked to (the standalone phone): the
/// parity fixture's ledger worked through the web's recap pipeline by hand,
/// a ledger built to exercise the prior-period comparison, and the
/// web's omission rules (recap-summary.test.ts).
final class SummaryRecapBuilderTests: XCTestCase {
    private func day(_ s: String) -> Int { WebCompat.dayToUnix(s)! }

    // ── When recaps are absent ───────────────────────────────────────

    func testOffByDefaultLikeTheWebReadModel() throws {
        let (persistence, asOf) = try LedgerFixtureLoader.loadFixture()
        XCTAssertNil(try SummaryBuilder(persistence: persistence).buildSummary(asOf: asOf).recaps)
    }

    func testAnEmptyLedgerHasNothingToRecap() throws {
        let s = try SummaryBuilder(persistence: PersistenceController(inMemory: true)).includingRecaps()
            .buildSummary(asOf: Date(timeIntervalSince1970: 1_795_014_000))
        XCTAssertNil(s.recaps, "buildSummary drops an empty list, it never sends []")
    }

    func testRecapsDoNotDisturbTheRestOfTheSummary() throws {
        let (persistence, asOf) = try LedgerFixtureLoader.loadFixture()
        var with = try SummaryBuilder(persistence: persistence).includingRecaps().buildSummary(asOf: asOf)
        let without = try SummaryBuilder(persistence: persistence).buildSummary(asOf: asOf)
        XCTAssertNotNil(with.recaps)
        with.recaps = nil
        XCTAssertEqual(with, without)
    }

    // ── The fixture ledger (first transaction 2026-09-01, today 2026-11-18) ──

    private func fixtureRecaps() throws -> [Summary.Recap] {
        let (persistence, asOf) = try LedgerFixtureLoader.loadFixture()
        let s = try SummaryBuilder(persistence: persistence).includingRecaps().buildSummary(asOf: asOf)
        // And they survive the wire the phone caches the summary in.
        XCTAssertEqual(try SummaryContract.decode(JSONEncoder().encode(s)), s)
        return try XCTUnwrap(s.recaps)
    }

    func testFixtureOffersTheYearAndTheQuartersItOverlaps() throws {
        let r = try fixtureRecaps()
        XCTAssertEqual(r.map(\.key), ["2026", "2026-Q4", "2026-Q3"])
        XCTAssertEqual(r.map(\.label), ["2026", "Q4 2026", "Q3 2026"])
        XCTAssertEqual(r.map(\.kind), ["year", "quarter", "quarter"])
    }

    func testFixtureYear() throws {
        let y = try fixtureRecaps()[0]
        XCTAssertEqual(y.from, day("2026-09-01"))
        XCTAssertEqual(y.to, day("2026-11-18"))
        XCTAssertEqual(y.days, 79)
        XCTAssertTrue(y.inProgress)
        // Settled, transfers out; the Amazon refund and the dividend count as money in.
        XCTAssertEqual(y.spentCents, 835_849)
        XCTAssertEqual(y.earnedCents, 1_606_718)
        XCTAssertEqual(y.txCount, 19)
        XCTAssertEqual(y.accountsCount, 5, "the excluded account doesn't count")
        XCTAssertEqual(y.savingsBp, 4798)
        XCTAssertEqual(y.months.map(\.m), (1...11).map { String(format: "2026-%02d", $0) })
        XCTAssertEqual(y.months.suffix(3).map(\.spentCents), [218_812, 304_836, 312_201])
        XCTAssertEqual(y.months.suffix(3).map(\.earnedCents), [320_000, 644_218, 642_500])
        XCTAssertTrue(y.months.prefix(8).allSatisfy { $0.spentCents == 0 && $0.earnedCents == 0 })
        XCTAssertEqual(y.biggestDay, .init(d: day("2026-09-01"), cents: 210_000), "the first of the tied rent days")
        // Seven categories: six rows plus "Everything else", which the contract's six-row bound cuts.
        XCTAssertEqual(y.categories.map(\.name), ["Rent", "Uncategorized", "Shopping", "Groceries", "Food & Drink", "Transportation"])
        XCTAssertEqual(y.categories.map(\.cents), [630_000, 86_500, 49_899, 45_072, 17_500, 3_780])
        XCTAssertTrue(y.categories.allSatisfy { $0.count == nil })
        // "WHOLE FOODS #123" cleans to "Whole Foods" and merges with the named rows.
        XCTAssertEqual(y.merchants.map(\.name), ["Oak Apartments Rent", "Auto Loan Pmt", "Amazon", "Whole Foods", "Sushi Zen"])
        XCTAssertEqual(y.merchants.map(\.cents), [630_000, 82_000, 49_899, 38_652, 10_260])
        XCTAssertEqual(y.merchants.map(\.count), [3, 2, 2, 3, 2])
        XCTAssertNil(y.change, "the year starts late")
        XCTAssertNil(y.portfolio, "no price history on the phone")
        XCTAssertEqual(y.netWorth?.startCents, 5_542_780)
        XCTAssertEqual(y.netWorth?.endCents, 6_093_825)
        XCTAssertEqual(y.netWorth?.spark.map(\.d), ["2026-09-30", "2026-10-15", "2026-10-31", "2026-11-10", "2026-11-18"].map(day))
        XCTAssertNil(y.netWorth?.milestone, "already above $50k at the start")
        XCTAssertEqual(y.persona, .init(title: "Quiet Saver", line: "You kept 48% of what came in."))
    }

    func testFixtureQuarterInProgress() throws {
        let q = try fixtureRecaps()[1]
        XCTAssertEqual(q.from, day("2026-10-01"))
        XCTAssertEqual(q.days, 49)
        XCTAssertEqual(q.spentCents, 617_037)
        XCTAssertEqual(q.earnedCents, 1_286_718)
        XCTAssertEqual(q.txCount, 17)
        XCTAssertEqual(q.savingsBp, 5205)
        XCTAssertEqual(q.months, [.init(m: "2026-10", spentCents: 304_836, earnedCents: 644_218),
                                  .init(m: "2026-11", spentCents: 312_201, earnedCents: 642_500)])
        XCTAssertEqual(q.biggestDay, .init(d: day("2026-10-01"), cents: 210_000))
        XCTAssertEqual(q.merchants.map(\.cents), [420_000, 82_000, 49_899, 29_840, 10_260])
        // Q3 had spending, but the ledger starts after Q3 did: no fair comparison.
        XCTAssertNil(q.change)
        // Measured from the last point on or before Oct 1 (Sep 30's), stamped Oct 1.
        XCTAssertEqual(q.netWorth?.spark.first, .init(d: day("2026-10-01"), cents: 5_542_780))
        XCTAssertEqual(q.netWorth?.spark.count, 5)
        XCTAssertEqual(q.persona.line, "You kept 52% of what came in.")
    }

    func testFixtureQuarterTheLedgerStartsIn() throws {
        let q = try fixtureRecaps()[2]
        XCTAssertFalse(q.inProgress)
        XCTAssertEqual(q.days, 30)
        XCTAssertEqual(q.spentCents, 218_812)
        XCTAssertEqual(q.txCount, 2)
        XCTAssertEqual(q.months.map(\.m), ["2026-07", "2026-08", "2026-09"])
        XCTAssertEqual(q.categories.map(\.name), ["Rent", "Groceries"])
        XCTAssertEqual(q.merchants.map(\.name), ["Oak Apartments Rent", "Whole Foods"])
        XCTAssertNil(q.netWorth, "a single snapshot inside the window is nothing to compare")
        XCTAssertEqual(q.persona.line, "You kept 32% of what came in.")
    }

    // ── The prior-period comparison ──────────────────────────────────

    private func comparisonLedger() -> SummaryLedger {
        func cat(_ id: String, _ name: String, _ group: String) -> SummaryLedger.Category {
            .init(id: id, name: name, icon: nil, group: group, plaidPrimary: nil, sortOrder: 0, archived: false,
                  budgetAmount: nil, budgetFixed: false)
        }
        func tx(_ id: String, _ amount: Double, _ date: String, _ cat: String, name: String = "SHOP") -> SummaryLedger.Transaction {
            .init(id: id, accountId: "chk", amount: amount, date: date, name: name, merchantName: nil, plaidCategory: nil,
                  userCategoryId: cat, pending: false, splits: [])
        }
        var l = SummaryLedger()
        l.accounts = [.init(id: "chk", name: "Checking", type: "depository", currentBalance: 1000, excluded: false)]
        l.categories = [cat("food", "Food", "spending"), cat("travel", "Travel", "spending"),
                        cat("rent", "Rent", "spending"), cat("pay", "Income", "income")]
        l.transactions = [
            tx("a", 100, "2026-04-01", "food"), tx("b", 500, "2026-04-20", "travel"),
            tx("c", 50, "2026-05-10", "food"), tx("d", 300, "2026-06-01", "travel"),
            tx("e", 80, "2026-07-03", "food"), tx("f", 200, "2026-07-20", "travel"),
            tx("g", 1000, "2026-08-01", "rent"), tx("h", -3000, "2026-08-10", "pay", name: "PAYROLL"),
        ]
        return l
    }

    private func comparisonRecaps() throws -> [Summary.Recap] {
        let now = Date(timeIntervalSince1970: TimeInterval(day("2026-08-15") + 43_200))
        let s = SummaryBuilder.build(comparisonLedger(), clock: SummaryClock(now: now, timeZone: TimeZone(identifier: "UTC")!),
                                     includeRecaps: true)
        return try XCTUnwrap(s.recaps)
    }

    func testAnInProgressQuarterIsComparedWithTheSameDaysOfTheLastOne() throws {
        let r = try comparisonRecaps()
        XCTAssertEqual(r.map(\.key), ["2026", "2026-Q3", "2026-Q2"])
        let q3 = r[1]
        XCTAssertEqual(q3.days, 46)
        XCTAssertEqual(q3.spentCents, 128_000)
        // Q2's first 46 days (Apr 1 – May 16): food 150 + travel 500. Jun 1 is left out.
        let change = try XCTUnwrap(q3.change)
        XCTAssertEqual(change.prevLabel, "Q2")
        XCTAssertEqual(change.prevCents, 65_000)
        XCTAssertEqual(change.deltaCents, 63_000)
        XCTAssertEqual(change.movers, [.init(name: "Rent", cents: 100_000, count: nil),
                                       .init(name: "Travel", cents: -30_000, count: nil),
                                       .init(name: "Food", cents: -7_000, count: nil)])
        XCTAssertEqual(q3.months, [.init(m: "2026-07", spentCents: 28_000, earnedCents: 0),
                                   .init(m: "2026-08", spentCents: 100_000, earnedCents: 300_000)])
        XCTAssertEqual(q3.savingsBp, 5733)
        XCTAssertEqual(q3.biggestDay, .init(d: day("2026-08-01"), cents: 100_000))
        XCTAssertNil(q3.netWorth, "no snapshots")
    }

    func testACompletedQuarterWithNoSpendingBeforeItHasNoComparison() throws {
        let q2 = try comparisonRecaps()[2]
        XCTAssertFalse(q2.inProgress)
        XCTAssertEqual(q2.spentCents, 95_000)
        XCTAssertEqual(q2.txCount, 4)
        XCTAssertNil(q2.savingsBp, "no income recorded")
        XCTAssertNil(q2.change)
        XCTAssertEqual(q2.persona.title, "Even Keel")
    }

    // ── recap-summary.ts / build-summary.ts shaping ──────────────────

    func testZellePayeeLosesItsMemo() {
        XCTAssertEqual(RecapQueries.payee("Zelle → Sam · Rent"), "Zelle → Sam")
        XCTAssertEqual(RecapQueries.payee("Whole Foods · Market"), "Whole Foods · Market")
    }

    func testThinToKeepsBothEndsAtTheContractBound() {
        let out = RecapQueries.thinTo(Array(0..<120), 48)
        XCTAssertEqual(out.count, 48); XCTAssertEqual(out.first, 0); XCTAssertEqual(out.last, 119)
        XCTAssertEqual(RecapQueries.thinTo([1, 2, 3], 48), [1, 2, 3])
    }
}
