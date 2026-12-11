import SwiftUI

/// The review queue: transactions with no category, and ones whose category is
/// only a suggestion, newest first. Tap one to pick (or confirm) its category;
/// the learning prompt follows. Covers the summary's ledger (this month and
/// last), which is what the phone holds as transactions.
struct UncategorisedReviewSheet: View {
    @EnvironmentObject private var companion: CompanionStore
    @State private var suggested: Set<String> = []

    var body: some View {
        let queue = ReviewQueue(summary: companion.summary, suggested: suggested)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("To review").font(F.display(26)).foregroundStyle(T.paper)
                Text("Pick a category and budgetr will offer to do the same for that payee from now on.")
                    .font(F.body(12.5)).foregroundStyle(T.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ReviewSection(title: "Uncategorised", txns: queue.uncategorised, note: nil)
                ReviewSection(title: "Suggested", txns: queue.suggested, note: "Suggested")
                if queue.isEmpty {
                    Text("All caught up.").font(F.body(14)).foregroundStyle(T.muted).padding(.vertical, 12)
                }
            }
            .padding(22)
        }
        .bSheet([.large])
        .onAppear(perform: reload)
        .onReceive(companion.$summary) { _ in reload() }
    }

    private func reload() { suggested = CategoriseRuntime.learning.suggestedTransactionIds() }
}

/// What needs a look, from the summary's tape.
struct ReviewQueue {
    let uncategorised: [Summary.Txn]
    let suggested: [Summary.Txn]

    init(summary: Summary?, suggested ids: Set<String>) {
        let tape = summary?.tape ?? []
        uncategorised = tape.filter { $0.category == "uncategorized" }
        suggested = tape.filter { ids.contains($0.id) && $0.category != "uncategorized" }
    }

    var count: Int { uncategorised.count + suggested.count }
    var isEmpty: Bool { count == 0 }
}

private struct ReviewSection: View {
    let title: String
    let txns: [Summary.Txn]
    let note: String?

    var body: some View {
        if !txns.isEmpty {
            StatementSection(title: title, count: txns.count) {
                ForEach(txns) { t in
                    ReviewRow(txn: t, note: note).editableTransaction(t)
                }
            }
        }
    }
}

private struct ReviewRow: View {
    @EnvironmentObject private var companion: CompanionStore
    let txn: Summary.Txn
    let note: String?

    var body: some View {
        RuledRow(minHeight: 52) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(txn.merchant).font(F.medium(14.5)).foregroundStyle(T.paper).lineLimit(1)
                    Text(detail).font(F.body(12)).foregroundStyle(note == nil ? T.muted : T.brass).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text((txn.cents > 0 ? "+" : "") + abs(txn.cents).dollars.money())
                    .font(F.mono(13.5)).foregroundStyle(T.paper)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(T.muted)
            }
        }
    }

    private var detail: String {
        let day = CompanionFormat.day(txn.ts)
        guard let note else { return day }
        let name = companion.summary?.categories?.first { $0.id == txn.category }?.name ?? ""
        return "\(day) · \(note): \(name)"
    }
}
