import XCTest

/// RecurringDetector's rules, one per test, including the cadence edges.
final class RecurringDetectorTests: XCTestCase {
    private typealias D = RecurringDetector

    private func txns(_ name: String, _ amount: Double, _ dates: [String], account: String = "sfin:CC",
                      merchant: String? = nil, amounts: [Double]? = nil) -> [D.Txn] {
        dates.enumerated().map { i, d in
            D.Txn(id: "\(name)-\(d)-\(i)", accountId: account, amount: amounts?[i] ?? amount, date: d, name: name, merchantName: merchant)
        }
    }

    private func only(_ t: [D.Txn], today: String, file: StaticString = #filePath, line: UInt = #line) throws -> D.Stream {
        let found = D.detect(t, today: today)
        XCTAssertEqual(found.count, 1, "streams: \(found.map(\.id))", file: file, line: line)
        return try XCTUnwrap(found.first, file: file, line: line)
    }

    // ── Monthly, and how much history it needs ───────────────────────

    func testMonthlyBillAppearsWithItsThirdChargeAcrossTwoMonths() throws {
        let s = try only(txns("NETFLIX.COM", 15.49, ["2026-09-12", "2026-10-12", "2026-11-12"], merchant: "Netflix"),
                         today: "2026-11-18")
        XCTAssertEqual(s.frequency, .monthly)
        XCTAssertEqual(s.direction, "outflow")
        XCTAssertEqual(s.merchantName, "Netflix")
        XCTAssertEqual(s.averageAmount, 15.49)
        XCTAssertEqual(s.lastAmount, 15.49)
        XCTAssertEqual(s.lastDate, "2026-11-12")
        XCTAssertEqual(s.predictedNextDate, "2026-12-12")
        XCTAssertTrue(s.isActive)
        XCTAssertEqual(s.status, "EARLY_DETECTION")
        XCTAssertEqual(s.id, "det:sfin:CC:outflow:netflix")
    }

    func testNotBeforeTwoMonthsOfHistory() {
        // Two monthly charges: one month of history.
        XCTAssertTrue(D.detect(txns("NETFLIX.COM", 15.49, ["2026-10-12", "2026-11-12"]), today: "2026-11-18").isEmpty)
        // Seven weekly charges span six weeks — still short of two months.
        let sixWeeks = (0..<7).map { RecurringDates.addDays("2026-09-07", 7 * $0)! }
        XCTAssertTrue(D.detect(txns("GYM CLASS", 25, sixWeeks), today: "2026-10-20").isEmpty)
        // Nine weekly charges span eight weeks: now it's a stream.
        let eightWeeks = (0..<9).map { RecurringDates.addDays("2026-09-07", 7 * $0)! }
        XCTAssertEqual(D.detect(txns("GYM CLASS", 25, eightWeeks), today: "2026-11-03").first?.frequency, .weekly)
    }

    func testMatureAfterTwoMoreThanTheMinimum() throws {
        let s = try only(txns("SPOTIFY", 11.99, ["2026-06-03", "2026-07-03", "2026-08-03", "2026-09-03", "2026-10-03"]),
                         today: "2026-10-10")
        XCTAssertEqual(s.status, "MATURE")
        XCTAssertEqual(s.occurrences, 5)
    }

    // ── Cadence edges ────────────────────────────────────────────────

    func testMonthEndBillerClampsToTheLastDay() throws {
        let s = try only(txns("CITY WATER", 60, ["2026-01-31", "2026-02-28", "2026-03-31", "2026-04-30"]), today: "2026-05-02")
        XCTAssertEqual(s.frequency, .monthly)
        XCTAssertEqual(s.predictedNextDate, "2026-05-31")
    }

    func testASkippedMonthStillReadsAsMonthly() throws {
        let s = try only(txns("HULU", 7.99, ["2026-01-05", "2026-02-05", "2026-04-05", "2026-05-05"]), today: "2026-05-10")
        XCTAssertEqual(s.frequency, .monthly)
        XCTAssertEqual(s.predictedNextDate, "2026-06-05")
    }

    func testWeekendShiftsStayWithinTolerance() throws {
        let s = try only(txns("OAK APARTMENTS RENT", 2100, ["2026-05-01", "2026-06-01", "2026-07-03", "2026-08-01", "2026-09-01"]),
                         today: "2026-09-05")
        XCTAssertEqual(s.frequency, .monthly)
        XCTAssertEqual(s.predictedNextDate, "2026-10-01", "the usual day, not the late one")
    }

    func testAPriceChangeStaysOneStreamAndPredictsTheNewPrice() throws {
        let dates = ["2026-04-12", "2026-05-12", "2026-06-12", "2026-07-12", "2026-08-12", "2026-09-12"]
        let s = try only(txns("NETFLIX.COM", 0, dates, amounts: [15.49, 15.49, 15.49, 15.49, 17.99, 17.99]), today: "2026-09-20")
        XCTAssertEqual(s.averageAmount, 17.99)
        XCTAssertEqual(s.lastAmount, 17.99)
        XCTAssertEqual(s.occurrences, 6)

        // Only one charge at the new price so far: still the new price.
        let step = try only(txns("NETFLIX.COM", 0, Array(dates.prefix(5)), amounts: [15.49, 15.49, 15.49, 15.49, 17.99]),
                            today: "2026-08-20")
        XCTAssertEqual(step.averageAmount, 17.99)
    }

    func testAVariableBillPredictsItsRecentMean() throws {
        let s = try only(txns("PG&E", 0, ["2026-05-20", "2026-06-20", "2026-07-20", "2026-08-20"], amounts: [80, 95, 110, 88]),
                         today: "2026-08-25")
        XCTAssertEqual(s.averageAmount, 93.25)
        XCTAssertEqual(s.lastAmount, 88)
    }

    func testTwoSubscriptionsAtOneMerchantAreTwoStreams() {
        let a = txns("APPLE.COM/BILL", 2.99, ["2026-07-02", "2026-08-02", "2026-09-02"])
        let b = txns("APPLE.COM/BILL", 14.99, ["2026-07-19", "2026-08-19", "2026-09-19"])
        let found = D.detect(a + b, today: "2026-09-25").sorted { $0.averageAmount < $1.averageAmount }
        XCTAssertEqual(found.map(\.averageAmount), [2.99, 14.99])
        XCTAssertEqual(found.map(\.predictedNextDate), ["2026-10-02", "2026-10-19"])
        XCTAssertEqual(Set(found.map(\.id)).count, 2, "distinct ids")
        XCTAssertTrue(found.allSatisfy { $0.id.hasPrefix("det:sfin:CC:outflow:apple com bill:") })
    }

    func testTwoSimilarPricedPlansSplitByExactAmount() {
        let a = txns("GOOGLE STORAGE", 9.99, ["2026-07-03", "2026-08-03", "2026-09-03"])
        let b = txns("GOOGLE STORAGE", 11.99, ["2026-07-21", "2026-08-21", "2026-09-21"])
        let found = D.detect(a + b, today: "2026-09-25")
        XCTAssertEqual(found.map(\.averageAmount).sorted(), [9.99, 11.99])
        XCTAssertTrue(found.allSatisfy { $0.frequency == .monthly })
    }

    func testBiweeklyPaycheckIsIncome() throws {
        let dates = (0..<6).map { RecurringDates.addDays("2026-08-07", 14 * $0)! }
        let s = try only(txns("ACME CORP PAYROLL", -2500, dates, account: "sfin:CHK"), today: dates.last!)
        XCTAssertEqual(s.frequency, .biweekly)
        XCTAssertEqual(s.direction, "inflow")
        XCTAssertEqual(s.averageAmount, -2500, "Plaid-signed: inflow negative")
        XCTAssertEqual(s.predictedNextDate, RecurringDates.addDays(dates.last!, 14))
    }

    func testFirstAndFifteenthPaycheckIsTwiceAMonth() throws {
        let s = try only(txns("ACME CORP PAYROLL", -3200, ["2026-09-15", "2026-10-01", "2026-10-15", "2026-11-01", "2026-11-15"],
                              account: "sfin:CHK"), today: "2026-11-18")
        XCTAssertEqual(s.frequency, .semiMonthly)
        XCTAssertEqual(s.predictedNextDate, "2026-12-01")
    }

    func testQuarterlyAndYearly() throws {
        let q = try only(txns("STATE FARM", 310, ["2026-01-10", "2026-04-10", "2026-07-10"]), today: "2026-07-15")
        XCTAssertEqual(q.frequency, .quarterly)
        XCTAssertEqual(q.predictedNextDate, "2026-10-10")

        let y = try only(txns("AMAZON PRIME", 139, ["2024-03-02", "2025-03-02", "2026-03-02"]), today: "2026-03-05")
        XCTAssertEqual(y.frequency, .annually)
        XCTAssertEqual(y.predictedNextDate, "2027-03-02")
    }

    func testIrregularSpendingIsNotAStream() {
        let t = txns("SUSHI ZEN", 0, ["2026-06-02", "2026-06-11", "2026-07-25", "2026-08-03", "2026-09-29"],
                     amounts: [48, 54, 61, 39, 72])
        XCTAssertTrue(D.detect(t, today: "2026-10-01").isEmpty)
    }

    func testPendingAndTinyChargesAreIgnored() {
        var t = txns("NETFLIX.COM", 15.49, ["2026-09-12", "2026-10-12", "2026-11-12"])
        t[2].pending = true
        XCTAssertTrue(D.detect(t, today: "2026-11-18").isEmpty)
        XCTAssertTrue(D.detect(txns("INTEREST", -0.12, ["2026-08-31", "2026-09-30", "2026-10-31"]), today: "2026-11-01").isEmpty)
    }

    // ── Stopped ──────────────────────────────────────────────────────

    func testAStreamThatStoppedIsKeptButInactive() throws {
        let t = txns("HBO MAX", 15.99, ["2026-01-08", "2026-02-08", "2026-03-08", "2026-04-08"])
        let overdue = try only(t, today: "2026-05-20")
        XCTAssertTrue(overdue.isActive, "one missed charge is overdue, not stopped")
        XCTAssertEqual(overdue.predictedNextDate, "2026-05-08")

        let gone = try only(t, today: "2026-07-01")
        XCTAssertFalse(gone.isActive)
        XCTAssertEqual(gone.status, "TOMBSTONED")
    }

    func testOnlyTheRunAfterALongGapIsMeasured() throws {
        // Subscribed in 2025, cancelled, back in 2026 at a new price.
        let old = txns("DISNEY PLUS", 7.99, ["2025-01-04", "2025-02-04", "2025-03-04"])
        let new = txns("DISNEY PLUS", 9.99, ["2026-06-04", "2026-07-04", "2026-08-04"])
        let s = try only(old + new, today: "2026-08-10")
        XCTAssertEqual(s.firstDate, "2026-06-04")
        XCTAssertEqual(s.averageAmount, 9.99)
    }

    func testDeterministic() {
        let t = txns("NETFLIX.COM", 15.49, ["2026-09-12", "2026-10-12", "2026-11-12"])
            + txns("SPOTIFY", 11.99, ["2026-09-03", "2026-10-03", "2026-11-03"])
        XCTAssertEqual(D.detect(t, today: "2026-11-18"), D.detect(t.reversed(), today: "2026-11-18"))
    }

    /// A shop visited every day, with prices that happen to repeat weekly, is
    /// not seven weekly bills. (SimpleFIN's demo bank looks exactly like this
    /// and raised 20 "about to bill" alerts on first sync.)
    func testAShopVisitedDailyIsNotRecurring() {
        let prices = [80.0, 85.5, 90.0, 104.47, 111.12, 117.78, 124.43]
        var dates: [String] = []
        var amounts: [Double] = []
        for i in 0..<84 {
            let unix = WebCompat.dayToUnix("2026-09-01")! + i * 86_400
            dates.append(LedgerDates.day(Date(timeIntervalSince1970: TimeInterval(unix))))
            amounts.append(prices[i % prices.count])
        }
        let streams = D.detect(txns("Grocery store", 0, dates, amounts: amounts), today: "2026-11-24")
        XCTAssertTrue(streams.isEmpty, "found \(streams.map(\.id))")
    }
}
