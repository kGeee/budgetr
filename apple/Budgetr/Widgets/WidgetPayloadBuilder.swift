import Foundation

/// Turns a `Summary` into what the widgets draw, with the same helpers the
/// screens use, so a widget can never quietly disagree with the app beside it.
/// Foundation only, so the tests can pin it.
enum WidgetPayloadBuilder {
    /// What the large widget's legend can show without scrolling.
    static let maxCategories = 6

    static func make(_ s: Summary, now: Date = CompanionModel.wallClock()) -> WidgetPayload {
        let month = CompanionModel.Month(now: now)
        let totals = CompanionModel.totals(s.spendByDay ?? [], month: month)
        let position = CompanionModel.budgetPosition(s)
        // Flexible budgets only once something is fixed; otherwise budgeted
        // spend, or all spend from a Mac too old to send that series.
        let flexible = position.judgesFlexible && s.flexibleSpendByDay != nil
        let pace = CompanionModel.paceTotals(s, month: month) ?? totals
        let week = weekWindow(s.spendByDay ?? [], now: now)

        return WidgetPayload(
            asOf: TimeInterval(s.asOf),
            netWorthCents: s.netWorth.cents,
            spark: s.netWorth.spark.suffix(30).map(\.cents),
            spentCents: position.totalSpent,
            budgetCents: position.totalLimit,
            budgetCum: pace.cumulative,
            daysInMonth: month.daysInMonth,
            dayOfMonth: month.dayOfMonth,
            paceCents: flexible ? position.flexibleLimit : position.totalLimit,
            paceFlexible: flexible,
            monthLabel: month.label,
            monthSpentCents: totals.spentCents,
            priorMonthCents: totals.priorCents,
            categories: CompanionModel.categorySpend(s, month: month).prefix(maxCategories).map {
                CategorySlice(name: $0.name, cents: $0.cents, limitCents: $0.budget?.limitCents ?? 0)
            },
            weekByDay: week.days,
            prevWeekCents: week.prior
        )
    }

    /// The last 7 days ending today, plus the 7 before for the delta. Days with
    /// no spend are explicit zeros: a gap in the week is the signal, so the
    /// bars keep their slots.
    static func weekWindow(_ spendByDay: [Summary.SparkPoint], now: Date) -> (days: [Int], prior: Int) {
        let today = Int(now.timeIntervalSince1970) / 86_400 * 86_400
        var byDay: [Int: Int] = [:]
        for p in spendByDay { byDay[p.d / 86_400 * 86_400, default: 0] += p.cents }
        let days = (0..<7).reversed().map { byDay[today - $0 * 86_400] ?? 0 }
        let prior = (7..<14).reduce(0) { $0 + (byDay[today - $1 * 86_400] ?? 0) }
        return (days, prior)
    }
}
