import Foundation

/// Which budgets behave like one bill rather than everyday spending — rent, a
/// loan payment. Such a budget lands in a single charge, so holding it to an
/// even daily burn reads as under pace until the bill goes out and over it
/// afterwards. Fixed budgets are judged as paid or not and left out of the pace.
///
/// Port of `looksFixed` / `detectFixedBudgets` in the web app
/// (`web/lib/budget-verdict.ts`, `web/lib/queries/core.ts`); the two must agree.
enum FixedBills {
    struct MonthLump: Equatable {
        /// The largest single charge in the category that month.
        let largest: Double
        /// Everything the category spent that month.
        let total: Double
    }

    struct Charge {
        let categoryId: String
        /// `YYYY-MM-DD`.
        let date: String
        /// Positive = spent.
        let amount: Double
    }

    /// A month counts when one charge was about the size of the budget (75% to
    /// 150% of it) and was most of what the category spent (75% or more). Two
    /// such months make the budget fixed. The upper bound keeps out a small
    /// budget with the odd big purchase.
    static func looksFixed(budget: Double, months: [MonthLump]) -> Bool {
        guard budget > 0 else { return false }
        let billed = months.filter {
            $0.largest >= budget * 0.75 && $0.largest <= budget * 1.5 && $0.largest >= $0.total * 0.75
        }
        return billed.count >= 2
    }

    /// The `count` complete months before `month` (`YYYY-MM`), newest first.
    static func priorMonths(_ month: String, count: Int = 3) -> [String] {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return [] }
        var (y, m) = (parts[0], parts[1])
        var out: [String] = []
        for _ in 0..<count {
            m -= 1
            if m < 1 { m = 12; y -= 1 }
            out.append(String(format: "%04d-%02d", y, m))
        }
        return out
    }

    /// The budgeted categories that read as fixed, from the three complete
    /// months before `month`. Only finished months count, so a budget never
    /// changes sides part-way through the month on screen.
    static func detect(limits: [String: Double], charges: [Charge], month: String) -> Set<String> {
        let window = Set(priorMonths(month))
        var lumps: [String: [String: MonthLump]] = [:]
        for c in charges where c.amount > 0 && (limits[c.categoryId] ?? 0) > 0 {
            let key = String(c.date.prefix(7))
            guard window.contains(key) else { continue }
            let old = lumps[c.categoryId]?[key] ?? MonthLump(largest: 0, total: 0)
            lumps[c.categoryId, default: [:]][key] = MonthLump(
                largest: max(old.largest, c.amount),
                total: old.total + c.amount
            )
        }
        var out = Set<String>()
        for (id, months) in lumps where looksFixed(budget: limits[id] ?? 0, months: Array(months.values)) {
            out.insert(id)
        }
        return out
    }
}
