import SwiftUI

/// Every spending category with its monthly budget (standalone mode). Tap one
/// to set, change or remove its budget.
struct BudgetsManagerSheet: View {
    @EnvironmentObject private var companion: CompanionStore
    @State private var rows: [LedgerCategoryRow] = []
    @State private var editing: LedgerCategoryRow?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Budgets").font(F.display(26)).foregroundStyle(T.paper)
                    Text("A monthly amount per category. Fixed costs are judged paid or not; flexible ones against the month's pace.")
                        .font(F.body(13)).foregroundStyle(T.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                list
            }
            .padding(22)
        }
        .bSheet([.large])
        .onAppear(perform: reload)
        .sheet(item: $editing, onDismiss: reload) { row in BudgetEditSheet(row: row) }
    }

    private var spending: [LedgerCategoryRow] { rows.filter { !$0.archived && $0.group == "spending" } }

    @ViewBuilder
    private var list: some View {
        let budgeted = spending.filter { ($0.budgetAmount ?? 0) > 0 }
        let rest = spending.filter { ($0.budgetAmount ?? 0) <= 0 }
        if spending.isEmpty {
            Text("No spending categories yet — add some under More → Categories.")
                .font(F.body(13)).foregroundStyle(T.muted)
        }
        if !budgeted.isEmpty {
            StatementSection(title: "Budgeted", count: budgeted.count) {
                ForEach(budgeted) { BudgetManagerRow(row: $0) { editing = $0 } }
            }
        }
        if !rest.isEmpty {
            StatementSection(title: "No budget", count: rest.count) {
                ForEach(rest) { BudgetManagerRow(row: $0) { editing = $0 } }
            }
        }
    }

    private func reload() {
        companion.seedCategoriesIfNeeded()
        // The summary knows which budgets read as fixed, including ones worked
        // out from how the bill lands rather than flagged. Showing that here
        // keeps the switch honest, and saving an amount never undoes it.
        let fixed = Set((companion.summary?.budgets ?? []).filter { $0.fixed == true }.map(\.category))
        rows = ((try? CompanionStore.standaloneLedgerEditor?.categoryRows()) ?? []).map { row in
            var row = row
            if fixed.contains(row.id) { row.budgetFixed = true }
            return row
        }
    }
}

private struct BudgetManagerRow: View {
    let row: LedgerCategoryRow
    let open: (LedgerCategoryRow) -> Void

    var body: some View {
        Button {
            Haptics.tap()
            open(row)
        } label: {
            RuledRow(minHeight: 48) {
                HStack(spacing: 12) {
                    GlyphTile(icon: row.icon, color: row.budgetFixed ? T.brass : T.jade, size: 28)
                    Text(row.name).font(F.medium(14.5)).foregroundStyle(T.paper).lineLimit(1)
                    if row.budgetFixed && (row.budgetAmount ?? 0) > 0 {
                        Text("fixed").font(F.body(11.5)).foregroundStyle(T.brass)
                    }
                    Spacer(minLength: 8)
                    figure
                }
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var figure: some View {
        if let amount = row.budgetAmount, amount > 0 {
            Text(amount.moneyWhole()).font(F.mono(13.5)).foregroundStyle(T.paper)
        } else {
            Text("Set").font(F.body(13)).foregroundStyle(T.muted)
        }
    }
}

/// One category's budget: the amount, fixed or flexible, save or remove.
struct BudgetEditSheet: View {
    @EnvironmentObject private var companion: CompanionStore
    @Environment(\.dismiss) private var dismiss
    let row: LedgerCategoryRow

    @State private var amount = ""
    @State private var fixed = false

    private var parsed: Double? {
        Double(amount.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "$", with: "")
            .trimmingCharacters(in: .whitespaces))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                GlyphTile(icon: row.icon, color: T.jade, size: 34)
                Text(row.name).font(F.display(24)).foregroundStyle(T.paper).lineLimit(1)
            }
            EditField(label: "Monthly budget", placeholder: "0", text: $amount, decimal: true)
            VStack(alignment: .leading, spacing: 8) {
                Segmented(options: [("Flexible", false), ("Fixed", true)], selection: $fixed)
                Text(fixed ? "A bill like rent: counted as paid or not, left out of the pace."
                           : "Day-to-day spending, paced against the month.")
                    .font(F.body(12)).foregroundStyle(T.muted)
            }
            Spacer(minLength: 0)
            actions
        }
        .padding(22)
        .bSheet([.medium])
        .onAppear {
            if let a = row.budgetAmount, a > 0 { amount = a.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(a)) : String(format: "%.2f", a) }
            fixed = row.budgetFixed
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            PillButton(title: "Save", systemImage: "checkmark", role: .primary) { save() }
                .disabled((parsed ?? 0) <= 0)
                .opacity((parsed ?? 0) > 0 ? 1 : 0.5)
            if (row.budgetAmount ?? 0) > 0 {
                PillButton(title: "Remove budget", systemImage: "trash", role: .destructive) { remove() }
            }
        }
    }

    private func save() {
        guard let value = parsed, value > 0 else { return }
        if companion.applyLedgerEdit({ try $0.setBudget(categoryId: row.id, amount: value, fixed: fixed) }) {
            Haptics.success()
            dismiss()
        }
    }

    private func remove() {
        if companion.applyLedgerEdit({ try $0.clearBudget(categoryId: row.id) }) {
            Haptics.warning()
            dismiss()
        }
    }
}
