import CoreData
import XCTest

/// The headline parity check: the phone's SummaryBuilder, run over the rows of
/// ledger.json, must equal summary.json — what the web's real pipeline
/// (buildReadModel → @budgetr/core buildSummary) built from the same rows.
///
/// Every figure is compared exactly: the builder reproduces the web's float
/// operations (SQLite's compensated SUM, JS Math.round), so no tolerance is
/// needed anywhere.
final class SummaryBuilderParityTests: XCTestCase {
    private var built: Summary!
    private var expected: Summary!

    override func setUpWithError() throws {
        let (persistence, asOf) = try LedgerFixtureLoader.loadFixture()
        built = try SummaryBuilder(persistence: persistence).buildSummary(asOf: asOf)
        expected = try SummaryContract.decode(Fixtures.data("summary.json"))
    }

    func testHeader() {
        XCTAssertEqual(built.v, expected.v, "v")
        XCTAssertEqual(built.asOf, expected.asOf, "asOf")
        XCTAssertEqual(built.appliedOpIds, expected.appliedOpIds, "appliedOpIds")
        XCTAssertEqual(built.outboxVersion, expected.outboxVersion, "outboxVersion")
    }

    func testNetWorth() {
        XCTAssertEqual(built.netWorth.cents, expected.netWorth.cents, "netWorth.cents")
        assertPoints(built.netWorth.spark, expected.netWorth.spark, "netWorth.spark")
    }

    func testAccounts() {
        assertRows(built.accounts, expected.accounts, "accounts")
    }

    func testBudgets() {
        assertRows(built.budgets, expected.budgets, "budgets")
    }

    func testRecentTape() {
        assertRows(built.recent, expected.recent, "recent")
    }

    func testLedgerTape() {
        assertRows(built.ledger ?? [], expected.ledger ?? [], "ledger")
        XCTAssertEqual(built.ledger == nil, expected.ledger == nil, "ledger presence")
    }

    func testPositions() {
        assertRows(built.positions, expected.positions, "positions")
        assertRows(built.positionPx ?? [], expected.positionPx ?? [], "positionPx")
    }

    func testInvestments() {
        XCTAssertEqual(built.investments?.valueCents, expected.investments?.valueCents, "investments.valueCents")
        assertPoints(built.investments?.spark ?? [], expected.investments?.spark ?? [], "investments.spark")
        assertRows(built.investments?.sectors ?? [], expected.investments?.sectors ?? [], "investments.sectors")
    }

    func testAlerts() {
        assertRows(built.alerts, expected.alerts, "alerts")
    }

    func testSeries() {
        assertPoints(built.spendByDay ?? [], expected.spendByDay ?? [], "spendByDay")
        assertPoints(built.budgetSpendByDay ?? [], expected.budgetSpendByDay ?? [], "budgetSpendByDay")
        assertPoints(built.flexibleSpendByDay ?? [], expected.flexibleSpendByDay ?? [], "flexibleSpendByDay")
        XCTAssertEqual(built.flexibleSpendByDay == nil, expected.flexibleSpendByDay == nil, "flexibleSpendByDay presence")
    }

    func testCategories() {
        assertRows(built.categories ?? [], expected.categories ?? [], "categories")
    }

    /// Phase 5 territory: the phone has nothing to fill these from yet, and
    /// the fixture (a ledger that never split a bill) carries them empty.
    func testNotYetProducedFieldsMatchFixture() {
        XCTAssertEqual(built.people, expected.people, "people")
        XCTAssertEqual(built.shared, expected.shared, "shared")
        XCTAssertEqual(built.settleSuggestions, expected.settleSuggestions, "settleSuggestions")
        XCTAssertEqual(built.recaps, expected.recaps, "recaps")
    }

    func testWholeSummaryEqualsFixture() {
        XCTAssertEqual(built, expected, "whole Summary")
    }

    func testDeterministic() throws {
        let (persistence, asOf) = try LedgerFixtureLoader.loadFixture()
        let builder = SummaryBuilder(persistence: persistence)
        XCTAssertEqual(try builder.buildSummary(asOf: asOf), try builder.buildSummary(asOf: asOf))
    }

    // ── Helpers ──────────────────────────────────────────────────────

    private func assertRows<T: Equatable>(_ got: [T], _ want: [T], _ what: String,
                                          file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(got.count, want.count, "\(what): row count", file: file, line: line)
        for (i, (g, w)) in zip(got, want).enumerated() where g != w {
            XCTFail("\(what)[\(i)]:\n  got  \(g)\n  want \(w)", file: file, line: line)
        }
    }

    private func assertPoints(_ got: [Summary.SparkPoint], _ want: [Summary.SparkPoint], _ what: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        assertRows(got, want, what, file: file, line: line)
    }
}
