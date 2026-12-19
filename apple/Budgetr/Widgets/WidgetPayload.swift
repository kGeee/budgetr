import Foundation

// What the Home Screen and Lock Screen widgets draw. The app writes it into
// the shared App Group whenever its summary changes; the widget extension only
// ever reads it. Foundation only: this file compiles into the app, the widget
// extension and the tests.

/// The container the app and its widgets share. It has to be listed in both
/// targets' entitlements and registered under the team, or writes go nowhere.
enum WidgetShare {
    static let appGroup = "group.dev.budgetr.ios"
    static let key = "widgetPayload"

    static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }
}

struct WidgetPayload: Codable, Equatable {
    var asOf: TimeInterval
    var netWorthCents: Int
    var spark: [Int] // most recent ≤30 daily net-worth values, cents
    var spentCents: Int
    var budgetCents: Int // 0 = no budgets configured
    // Budget pace line. budgetCum is cumulative month-to-date spend in cents,
    // one point per elapsed day.
    var budgetCum: [Int]?
    var daysInMonth: Int?
    var dayOfMonth: Int?
    // What budgetCum is paced against. Once a budget is fixed (rent, which
    // lands in one charge) the series and this limit leave it out and
    // paceFlexible is true. Absent: pace against budgetCents.
    var paceCents: Int?
    var paceFlexible: Bool?
    // Category / week / glance widgets. A widget whose field is missing falls
    // back to its empty state rather than showing a wrong zero.
    var monthLabel: String?
    var monthSpentCents: Int?
    var priorMonthCents: Int?
    var categories: [CategorySlice]?
    var weekByDay: [Int]? // 7 entries, oldest → today; zeros are real zeros
    var prevWeekCents: Int?

    static func load(from defaults: UserDefaults? = WidgetShare.defaults) -> WidgetPayload? {
        guard let data = defaults?.data(forKey: WidgetShare.key) else { return nil }
        return try? JSONDecoder().decode(WidgetPayload.self, from: data)
    }
}

/// One spending category this month. Names only — never merchants: a Home
/// Screen widget sits face-up on a desk.
struct CategorySlice: Codable, Equatable {
    var name: String
    var cents: Int
    var limitCents: Int // 0 = unbudgeted
}
