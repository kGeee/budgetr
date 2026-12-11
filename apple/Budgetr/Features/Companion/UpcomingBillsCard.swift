import CoreData
import SwiftUI

/// "Upcoming bills" on the standalone phone's Today screen: active outflow
/// streams due in the next 14 days, soonest first — web/lib/queries
/// `getUpcomingBills(14)`. Reads the on-device ledger directly, because the
/// Summary has no recurring field; the rows are the ones `RecurringDetector`
/// (or a provider) wrote. Shows nothing when nothing is due.
struct UpcomingBillsCard: View {
    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "predictedNextDate", ascending: true)],
        predicate: NSPredicate(format: "isActive == YES AND direction == %@ AND predictedNextDate != nil", "outflow")
    )
    private var streams: FetchedResults<CDRecurringStream>

    static let days = 14

    private var due: [CDRecurringStream] {
        let today = LedgerDates.day(Date())
        let horizon = RecurringDates.addDays(today, Self.days) ?? today
        return streams.filter { s in
            guard let d = s.predictedNextDate else { return false }
            return d >= today && d <= horizon
        }
    }

    var body: some View {
        let rows = due
        if !rows.isEmpty {
            StatementSection(title: "Upcoming bills", count: rows.count) {
                ForEach(rows, id: \.objectID) { s in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(RecurringMath.streamLabel(userLabel: s.userLabel, merchantName: s.merchantName,
                                                           description: s.streamDescription).name)
                                .font(F.medium(14))
                                .foregroundStyle(T.paper)
                                .lineLimit(1)
                            Text([s.frequency.map(RecurringView.frequencyLabel),
                                  s.predictedNextDate.map { "next \(RecurringView.relative($0))" }]
                                    .compactMap { $0 }.joined(separator: " · "))
                                .font(F.body(11.5))
                                .foregroundStyle(T.faint)
                        }
                        Spacer()
                        Text(abs(s.averageAmount?.doubleValue ?? 0).money())
                            .font(F.mono(13))
                            .foregroundStyle(T.paper)
                    }
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
