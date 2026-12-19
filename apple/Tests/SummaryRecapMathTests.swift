import XCTest

/// web/lib/recap-math.test.ts, case for case.
final class SummaryRecapMathTests: XCTestCase {
    private typealias R = RecapMath
    private func dv(_ d: String, _ v: Double) -> R.DatedValue { .init(date: d, value: v) }

    // ── parseRecapKey ────────────────────────────────────────────────

    func testResolvesAYearAndItsPriorYear() throws {
        let p = try XCTUnwrap(R.parseKey("2026"))
        XCTAssertEqual(p.key, "2026"); XCTAssertEqual(p.kind, .year)
        XCTAssertEqual(p.start, "2026-01-01"); XCTAssertEqual(p.end, "2026-12-31")
        XCTAssertEqual(p.prevStart, "2025-01-01"); XCTAssertEqual(p.prevEnd, "2025-12-31")
    }

    func testResolvesAQuarterAndQ1ComparesAgainstThePreviousYearsQ4() throws {
        let q4 = try XCTUnwrap(R.parseKey("2026-q4"))
        XCTAssertEqual(q4.key, "2026-Q4"); XCTAssertEqual(q4.label, "Q4 2026")
        XCTAssertEqual(q4.start, "2026-10-01"); XCTAssertEqual(q4.end, "2026-12-31")
        XCTAssertEqual(q4.prevKey, "2026-Q3"); XCTAssertEqual(q4.prevLabel, "Q3")
        XCTAssertEqual(q4.prevStart, "2026-07-01"); XCTAssertEqual(q4.prevEnd, "2026-09-30")
        let q1 = try XCTUnwrap(R.parseKey("2026-Q1"))
        XCTAssertEqual(q1.end, "2026-03-31"); XCTAssertEqual(q1.prevKey, "2025-Q4")
        XCTAssertEqual(q1.prevLabel, "Q4 2025"); XCTAssertEqual(q1.prevStart, "2025-10-01")
    }

    func testRejectsAnythingThatIsntAYearOrQuarter() {
        for bad in ["", "this-year", "2026-Q5", "26", "2026-13", nil] as [String?] {
            XCTAssertNil(R.parseKey(bad), bad ?? "nil")
        }
    }

    // ── listRecapPeriods ─────────────────────────────────────────────

    func testListsEachYearAheadOfTheQuartersTheLedgerOverlaps() {
        XCTAssertEqual(R.listPeriods(firstDate: "2026-03-26", today: "2026-12-06").map(\.key),
                       ["2026", "2026-Q4", "2026-Q3", "2026-Q2", "2026-Q1"])
    }

    func testSkipsQuartersBeforeTheFirstTransactionOrAfterToday() {
        XCTAssertEqual(R.listPeriods(firstDate: "2025-11-10", today: "2026-02-01").map(\.key),
                       ["2026", "2026-Q1", "2025", "2025-Q4"])
    }

    func testListIsEmptyWithNoTransactions() {
        XCTAssertEqual(R.listPeriods(firstDate: nil, today: "2026-12-06"), [])
    }

    // ── clampWindow ──────────────────────────────────────────────────

    func testClampsToTheFirstTransactionAndToToday() {
        let year = R.parseKey("2026")!
        XCTAssertEqual(R.clampWindow(year, firstDate: "2026-03-26", today: "2026-12-06"),
                       .init(from: "2026-03-26", to: "2026-12-06", days: 256, startsLate: true, inProgress: true))
    }

    func testCoversTheWholePeriodWhenTheLedgerDoes() {
        let w = R.clampWindow(R.parseKey("2026")!, firstDate: "2024-01-01", today: "2027-02-01")
        XCTAssertEqual(w, .init(from: "2026-01-01", to: "2026-12-31", days: 365, startsLate: false, inProgress: false))
    }

    func testWindowIsNilWhenThePeriodAndLedgerDontOverlap() {
        XCTAssertNil(R.clampWindow(R.parseKey("2025")!, firstDate: "2026-03-26", today: "2026-12-06"))
        XCTAssertNil(R.clampWindow(R.parseKey("2026")!, firstDate: nil, today: "2026-12-06"))
    }

    // ── monthsBetween ────────────────────────────────────────────────

    func testMonthsSpanAYearBoundary() {
        XCTAssertEqual(R.monthsBetween("2025-11-20", "2026-02-03"), ["2025-11", "2025-12", "2026-01", "2026-02"])
    }

    // ── changeBetween ────────────────────────────────────────────────

    private var series: [R.DatedValue] { [dv("2026-01-01", 100), dv("2026-06-01", 120), dv("2026-12-01", 150)] }

    func testMeasuresFromTheLastPointOnOrBeforeTheStart() {
        XCTAssertEqual(R.changeBetween(series, "2026-03-01", "2026-12-31"),
                       .init(from: "2026-03-01", to: "2026-12-01", start: 100, end: 150, delta: 50, pct: 50))
    }

    func testStartsAtTheFirstPointInsideWhenTheSeriesBeginsLate() throws {
        let c = try XCTUnwrap(R.changeBetween(Array(series.dropFirst()), "2026-01-01", "2026-12-31"))
        XCTAssertEqual(c.from, "2026-06-01"); XCTAssertEqual(c.start, 120); XCTAssertEqual(c.end, 150); XCTAssertEqual(c.pct, 25)
    }

    func testChangeIsNilWithoutTwoPointsOrOutsideTheSeries() {
        XCTAssertNil(R.changeBetween(Array(series.dropFirst(2)), "2026-01-01", "2026-12-31"))
        XCTAssertNil(R.changeBetween(series, "2025-01-01", "2025-12-31"))
        XCTAssertNil(R.changeBetween([], "2026-01-01", "2026-12-31"))
    }

    func testReportsNoPercentageOffANonPositiveStart() throws {
        let c = try XCTUnwrap(R.changeBetween([dv("2026-01-01", -50), dv("2026-02-01", 25)], "2026-01-01", "2026-12-31"))
        XCTAssertEqual(c.delta, 75); XCTAssertNil(c.pct)
    }

    // ── crossedMilestone ─────────────────────────────────────────────

    func testFindsTheLargestRoundFigureCrossedAndWhen() throws {
        let m = try XCTUnwrap(R.crossedMilestone([dv("2026-01-01", 268_900), dv("2026-08-14", 301_200), dv("2026-12-01", 341_200)]))
        XCTAssertEqual(m.amount, 300_000); XCTAssertEqual(m.date, "2026-08-14")
    }

    func testMilestoneIsNilWhenNothingRoundWasCrossedOrTheSeriesFell() {
        XCTAssertNil(R.crossedMilestone([dv("2026-01-01", 310_000), dv("2026-12-01", 341_000)]))
        XCTAssertNil(R.crossedMilestone([dv("2026-01-01", 341_000), dv("2026-12-01", 290_000)]))
    }

    // ── shareRows ────────────────────────────────────────────────────

    func testFoldsTheTailIntoOneLineAndSumsTo100() {
        let rows = R.shareRows([("Housing", 600), ("Food", 200), ("Travel", 100), ("Misc", 60), ("Fees", 40), ("Refunded", 0)], max: 3)
        XCTAssertEqual(rows.map(\.name), ["Housing", "Food", "Travel", "Everything else"])
        XCTAssertEqual(rows[3].total, 100)
        XCTAssertEqual(rows.reduce(0) { $0 + $1.pct }, 100, accuracy: 1e-9)
    }

    func testShareRowsEmptyWithNoSpend() {
        XCTAssertEqual(R.shareRows([("Housing", 0)]), [])
    }

    // ── monthExtremes ────────────────────────────────────────────────

    func testIgnoresEmptyMonthsAndNeverRepeatsTheSameMonth() {
        let e = R.monthExtremes([.init(month: "2026-01", spent: 0), .init(month: "2026-02", spent: 300), .init(month: "2026-03", spent: 900)])
        XCTAssertEqual(e.biggest, .init(month: "2026-03", spent: 900))
        XCTAssertEqual(e.lightest, .init(month: "2026-02", spent: 300))
        XCTAssertNil(R.monthExtremes([.init(month: "2026-02", spent: 300)]).lightest)
        let none = R.monthExtremes([])
        XCTAssertNil(none.biggest); XCTAssertNil(none.lightest)
    }

    // ── movers ───────────────────────────────────────────────────────

    func testRanksSwingsEitherWayIncludingVanishedCategories() {
        let out = R.movers(
            [.init(key: "travel", name: "Travel", total: 200), .init(key: "shop", name: "Shopping", total: 900),
             .init(key: "same", name: "Rent", total: 1000)],
            [.init(key: "travel", name: "Travel", total: 2040), .init(key: "shop", name: "Shopping", total: 280),
             .init(key: "same", name: "Rent", total: 1000), .init(key: "gone", name: "Gifts", total: 150)])
        XCTAssertEqual(out.map(\.name), ["Travel", "Shopping", "Gifts"])
        XCTAssertEqual(out.map(\.delta), [-1840, 620, -150])
    }

    // ── thin ─────────────────────────────────────────────────────────

    func testThinKeepsBothEnds() {
        let out = R.thin(Array(0..<100), 10)
        XCTAssertEqual(out.count, 10); XCTAssertEqual(out.first, 0); XCTAssertEqual(out.last, 99)
    }

    // ── pickPersona ──────────────────────────────────────────────────

    func testPicksTheMostDistinctiveTraitFirst() {
        func title(_ rate: Double? = nil, beat: Double? = nil, options: Int = 0, buys: Int = 0) -> String {
            R.pickPersona(.init(savingsRate: rate, beatBenchmarkBy: beat, optionsClosed: options, buys: buys)).title
        }
        XCTAssertEqual(title(0.4, options: 38, buys: 3), "Desk Trader")
        XCTAssertEqual(title(0.4, beat: 3.3, buys: 3), "Index Beater")
        XCTAssertEqual(title(0.39, buys: 12), "Steady Compounder")
        XCTAssertEqual(title(0.39), "Quiet Saver")
        XCTAssertEqual(title(-0.1), "Experience Collector")
        XCTAssertEqual(title(), "Even Keel")
        XCTAssertEqual(R.pickPersona(.init(savingsRate: nil, beatBenchmarkBy: 3.25, optionsClosed: 0, buys: 0)).reason,
                       "Your portfolio finished 3.3 points ahead of the S&P 500.")
        XCTAssertEqual(R.pickPersona(.init(savingsRate: 0.385, beatBenchmarkBy: nil, optionsClosed: 0, buys: 0)).reason,
                       "You kept 39% of what came in.")
    }

    // ── mergeVendors ─────────────────────────────────────────────────

    func testCombinesRowsThatCleanToTheSameNameAndReRanks() {
        XCTAssertEqual(R.mergeVendors([
            .init(vendor: "Whole Foods", total: 900, count: 20),
            .init(vendor: "Zelle → Landlord", total: 800, count: 1),
            .init(vendor: "zelle → landlord ", total: 800, count: 1),
            .init(vendor: "Shell", total: 100, count: 4),
        ]), [
            .init(vendor: "Zelle → Landlord", total: 1600, count: 2),
            .init(vendor: "Whole Foods", total: 900, count: 20),
            .init(vendor: "Shell", total: 100, count: 4),
        ])
    }
}
