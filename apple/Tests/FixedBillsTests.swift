import XCTest

/// Fixed-bill detection. Same cases as `looksFixed` in
/// web/lib/budget-verdict.test.ts, so the phone and the desktop agree.
final class FixedBillsTests: XCTestCase {
    private func one(_ amount: Double) -> FixedBills.MonthLump { .init(largest: amount, total: amount) }

    func testRentReadsAsFixed() {
        XCTAssertTrue(FixedBills.looksFixed(budget: 1900, months: [one(3500), one(2040), one(1920)]))
        XCTAssertTrue(FixedBills.looksFixed(budget: 1900, months: [
            .init(largest: 1700, total: 1880), .init(largest: 1700, total: 1905),
        ]))
    }

    func testEverydaySpendingStaysFlexible() {
        XCTAssertFalse(FixedBills.looksFixed(budget: 1000, months: [
            .init(largest: 372, total: 2800), .init(largest: 175, total: 1111), .init(largest: 240, total: 1812),
        ]))
    }

    func testSmallBudgetWithTheOddBigPurchaseIsNotFixed() {
        XCTAssertFalse(FixedBills.looksFixed(budget: 50, months: [one(969), .init(largest: 175, total: 204), one(20)]))
        XCTAssertFalse(FixedBills.looksFixed(budget: 100, months: [one(438), one(75)]))
    }

    func testNeedsTwoMonthsAndABudget() {
        XCTAssertFalse(FixedBills.looksFixed(budget: 1900, months: [one(1900)]))
        XCTAssertFalse(FixedBills.looksFixed(budget: 0, months: [one(10), one(10)]))
    }

    func testPriorMonthsWrapsTheYear() {
        XCTAssertEqual(FixedBills.priorMonths("2027-02"), ["2027-01", "2026-12", "2026-11"])
    }

    func testDetectUsesOnlyCompleteMonthsBeforeTheOneOnScreen() {
        let limits = ["rent": 1900.0, "food": 1000.0]
        var charges: [FixedBills.Charge] = [
            .init(categoryId: "rent", date: "2026-10-02", amount: 2040),
            .init(categoryId: "rent", date: "2026-11-04", amount: 1920),
            .init(categoryId: "food", date: "2026-11-04", amount: 90),
            .init(categoryId: "food", date: "2026-11-09", amount: 60),
        ]
        XCTAssertEqual(FixedBills.detect(limits: limits, charges: charges, month: "2026-12"), ["rent"])
        // The current month and anything older than three months do not count.
        charges = [
            .init(categoryId: "rent", date: "2026-12-03", amount: 1971),
            .init(categoryId: "rent", date: "2026-11-04", amount: 1920),
            .init(categoryId: "rent", date: "2026-08-02", amount: 1900),
        ]
        XCTAssertTrue(FixedBills.detect(limits: limits, charges: charges, month: "2026-12").isEmpty)
    }
}
