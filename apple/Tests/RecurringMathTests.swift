import XCTest

/// web/lib/recurring.test.ts, case for case: same inputs, same expectations.
final class RecurringMathTests: XCTestCase {
    private func stream(id: String = "s1", frequency: String? = "MONTHLY", averageAmount: Double? = 19.99,
                        predictedNextDate: String? = "2026-08-12") -> RecurringMath.Row {
        .init(id: id, direction: "outflow", description: nil, merchantName: "Splice", userLabel: nil,
              frequency: frequency, averageAmount: averageAmount, predictedNextDate: predictedNextDate)
    }

    // ── monthlyEquivalent ────────────────────────────────────────────

    func testUses52Over12ForWeeklyNot4() {
        XCTAssertEqual(RecurringMath.monthlyEquivalent(frequency: "WEEKLY", averageAmount: 20)!, 86.67, accuracy: 0.005)
        XCTAssertEqual(RecurringMath.monthlyEquivalent(frequency: "BIWEEKLY", averageAmount: 20)!, 43.33, accuracy: 0.005)
    }

    func testNormalisesTheOtherKnownFrequencies() {
        XCTAssertEqual(RecurringMath.monthlyEquivalent(frequency: "MONTHLY", averageAmount: 19.99)!, 19.99, accuracy: 0.005)
        XCTAssertEqual(RecurringMath.monthlyEquivalent(frequency: "SEMI_MONTHLY", averageAmount: 50), 100)
        XCTAssertEqual(RecurringMath.monthlyEquivalent(frequency: "ANNUALLY", averageAmount: 240), 20)
    }

    func testRefusesToInventAFigureForAnIrregularStream() {
        XCTAssertNil(RecurringMath.monthlyEquivalent(frequency: "UNKNOWN", averageAmount: 100))
        XCTAssertNil(RecurringMath.monthlyEquivalent(frequency: nil, averageAmount: 100))
        // A detected quarterly stream has no web factor either.
        XCTAssertNil(RecurringMath.monthlyEquivalent(frequency: "QUARTERLY", averageAmount: 100))
    }

    func testTakesTheMagnitude() {
        XCTAssertEqual(RecurringMath.monthlyEquivalent(frequency: "MONTHLY", averageAmount: -19.99)!, 19.99, accuracy: 0.005)
    }

    // ── monthlyCommitment ────────────────────────────────────────────

    func testSumsTheNormalisableStreamsAndCountsTheRest() {
        let t = RecurringMath.monthlyCommitment([
            stream(frequency: "MONTHLY", averageAmount: 100),
            stream(frequency: "ANNUALLY", averageAmount: 240),
            stream(frequency: "UNKNOWN", averageAmount: 999),
        ])
        XCTAssertEqual(t.total, 120)
        XCTAssertEqual(t.irregular, 1)
    }

    // ── splitByDue ───────────────────────────────────────────────────

    private let today = "2026-08-10"

    func testSeparatesAPassedPredictionFromAnUpcomingOne() {
        let s = RecurringMath.splitByDue([
            stream(id: "late", predictedNextDate: "2026-07-12"),
            stream(id: "soon", predictedNextDate: "2026-08-14"),
            stream(id: "later", predictedNextDate: "2026-09-06"),
        ], today: today)
        XCTAssertEqual(s.overdue.map(\.id), ["late"])
        XCTAssertEqual(s.soon.map(\.id), ["soon"])
        XCTAssertEqual(s.later.map(\.id), ["later"])
    }

    func testCountsTodayAsDueNotOverdue() {
        let s = RecurringMath.splitByDue([stream(predictedNextDate: today)], today: today)
        XCTAssertEqual(s.overdue.count, 0)
        XCTAssertEqual(s.soon.count, 1)
    }

    func testRespectsTheSoonHorizonBoundary() {
        let s = RecurringMath.splitByDue([
            stream(id: "edge", predictedNextDate: "2026-08-17"),
            stream(id: "past-edge", predictedNextDate: "2026-08-18"),
        ], today: today, soonDays: 7)
        XCTAssertEqual(s.soon.map(\.id), ["edge"])
        XCTAssertEqual(s.later.map(\.id), ["past-edge"])
    }

    func testPutsAStreamWithNoPredictionInLater() {
        let s = RecurringMath.splitByDue([stream(predictedNextDate: nil)], today: today)
        XCTAssertEqual(s.overdue.count, 0)
        XCTAssertEqual(s.later.count, 1)
    }

    func testSortsEachBucketByDate() {
        let s = RecurringMath.splitByDue([
            stream(id: "b", predictedNextDate: "2026-07-22"),
            stream(id: "a", predictedNextDate: "2026-07-12"),
        ], today: today)
        XCTAssertEqual(s.overdue.map(\.id), ["a", "b"])
    }

    // ── daysLate ─────────────────────────────────────────────────────

    func testDaysLate() {
        XCTAssertEqual(RecurringMath.daysLate("2026-07-12", today: "2026-08-10"), 29)
        XCTAssertEqual(RecurringMath.daysLate("2026-08-10", today: "2026-08-10"), 0)
        XCTAssertEqual(RecurringMath.daysLate("2026-09-01", today: "2026-08-10"), 0)
        XCTAssertEqual(RecurringMath.daysLate(nil, today: "2026-08-10"), 0)
    }

    // ── streamLabel ──────────────────────────────────────────────────

    func testPrefersAUserLabelOverEverything() {
        let l = RecurringMath.streamLabel(userLabel: "Mortgage", merchantName: "Splice", description: "x")
        XCTAssertEqual(l.name, "Mortgage"); XCTAssertFalse(l.needsName)
    }

    func testFallsBackToTheMerchant() {
        let l = RecurringMath.streamLabel(userLabel: nil, merchantName: "Splice", description: nil)
        XCTAssertEqual(l.name, "Splice"); XCTAssertFalse(l.needsName)
    }

    func testFlagsADescriptorOnlyStreamAsNeedingAName() {
        let ach = RecurringMath.streamLabel(userLabel: nil, merchantName: nil, description: "ACH DEBIT")
        XCTAssertEqual(ach.name, "ACH Debit"); XCTAssertTrue(ach.needsName)

        let amex = RecurringMath.streamLabel(
            userLabel: nil, merchantName: nil,
            description: "AMERICAN EXPRESS DES:ACH PMT ID:A4948 INDN:KEVIN GEORGE CO ID:XXXXX33497 WEB")
        XCTAssertEqual(amex.name, "American Express"); XCTAssertTrue(amex.needsName)

        let none = RecurringMath.streamLabel(userLabel: nil, merchantName: nil, description: nil)
        XCTAssertEqual(none.name, "Unnamed stream"); XCTAssertTrue(none.needsName)
    }

    func testTreatsWhitespaceAsAbsent() {
        XCTAssertEqual(RecurringMath.streamLabel(userLabel: "  ", merchantName: "Splice", description: nil).name, "Splice")
    }

    // ── Day arithmetic ───────────────────────────────────────────────

    func testDayLabelsRoundTripAndClampMonthEnds() {
        XCTAssertEqual(RecurringDates.addDays("2026-12-31", 1), "2027-01-01")
        XCTAssertEqual(RecurringDates.addDays("2028-02-28", 1), "2028-02-29")
        XCTAssertEqual(RecurringDates.addMonths("2026-01-31", 1, anchorDay: 31), "2026-02-28")
        XCTAssertEqual(RecurringDates.addMonths("2026-02-28", 1, anchorDay: 31), "2026-03-31")
        XCTAssertEqual(RecurringDates.addMonths("2026-11-15", 3, anchorDay: 15), "2027-02-15")
    }
}
