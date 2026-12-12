import XCTest

final class WidgetPayloadTests: XCTestCase {
    private let day = 86_400
    // 2026-12-12 12:00 UTC
    private let now = Date(timeIntervalSince1970: 1_797_076_800)
    private var today: Int { Int(now.timeIntervalSince1970) / day * day }

    func testWeekKeepsEmptyDaysAndSumsThePriorWeek() {
        let pts = [
            Summary.SparkPoint(d: today, cents: 500),
            Summary.SparkPoint(d: today - 2 * day, cents: 300),
            Summary.SparkPoint(d: today - 6 * day, cents: 100),
            Summary.SparkPoint(d: today - 7 * day, cents: 40),
            Summary.SparkPoint(d: today - 13 * day, cents: 60),
            Summary.SparkPoint(d: today - 14 * day, cents: 999),
        ]
        let week = WidgetPayloadBuilder.weekWindow(pts, now: now)
        XCTAssertEqual(week.days, [100, 0, 0, 0, 300, 0, 500])
        XCTAssertEqual(week.prior, 100)
    }

    func testPayloadSurvivesTheSharedContainerRoundTrip() throws {
        let p = WidgetPayload(
            asOf: 1, netWorthCents: 2, spark: [1, 2], spentCents: 3, budgetCents: 4,
            budgetCum: [1, 3], daysInMonth: 31, dayOfMonth: 2, paceCents: 4, paceFlexible: true,
            monthLabel: "December", monthSpentCents: 3, priorMonthCents: 5,
            categories: [CategorySlice(name: "Food & Drink", cents: 3, limitCents: 0)],
            weekByDay: [0, 0, 0, 0, 0, 1, 2], prevWeekCents: 9
        )
        let suite = "widget-payload-tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode(p), forKey: WidgetShare.key)
        XCTAssertEqual(WidgetPayload.load(from: defaults), p)
    }

    /// Rent is fixed, so the pace line is groceries alone against its own limit,
    /// while the totals still count everything.
    func testPaceLeavesFixedBudgetsOut() throws {
        let d1 = today - 11 * day // Dec 1
        let json = """
        {"v":2,"asOf":1797076800,"appliedOpIds":[],
         "netWorth":{"cents":500000,"spark":[{"d":\(d1),"cents":400000},{"d":\(today),"cents":500000}]},
         "accounts":[],"recent":[],"alerts":[],"positions":[],
         "budgets":[
           {"category":"rent","spentCents":190000,"limitCents":190000,"state":"ok","fixed":true},
           {"category":"groceries","spentCents":12000,"limitCents":60000,"state":"ok"}],
         "spendByDay":[{"d":\(d1),"cents":190000},{"d":\(today),"cents":12000}],
         "budgetSpendByDay":[{"d":\(d1),"cents":190000},{"d":\(today),"cents":12000}],
         "flexibleSpendByDay":[{"d":\(today),"cents":12000}]}
        """
        let s = try JSONDecoder().decode(Summary.self, from: Data(json.utf8))
        let p = WidgetPayloadBuilder.make(s, now: now)

        XCTAssertEqual(p.spentCents, 202_000)
        XCTAssertEqual(p.budgetCents, 250_000)
        XCTAssertEqual(p.paceFlexible, true)
        XCTAssertEqual(p.paceCents, 60_000)
        XCTAssertEqual(p.dayOfMonth, 12)
        XCTAssertEqual(p.daysInMonth, 31)
        XCTAssertEqual(p.budgetCum?.count, 12)
        XCTAssertEqual(p.budgetCum?.first, 0)
        XCTAssertEqual(p.budgetCum?.last, 12_000)
        XCTAssertEqual(p.monthSpentCents, 202_000)
        XCTAssertEqual(p.spark, [400_000, 500_000])
        XCTAssertEqual(p.monthLabel, "December")
    }
}
