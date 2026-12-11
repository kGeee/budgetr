import SwiftUI

/// One transaction, editable (standalone mode): its category, a note, and
/// whether you've reviewed it. Every change saves at once and the summary is
/// rebuilt, so the screens behind the sheet move with it.
struct TransactionEditSheet: View {
    @EnvironmentObject private var companion: CompanionStore
    let txn: Summary.Txn

    @State private var detail: LedgerTransactionDetail?
    @State private var note = ""
    @State private var reviewed = false
    /// The category is only an estimate ("Suggested") until confirmed.
    @State private var estimate: EstimatedCategory?
    /// The learning question after a category is set.
    @State private var prompt: CategorySuggestion?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                TxnEditHeader(txn: txn, detail: detail)
                if let prompt {
                    LearningPromptCard(suggestion: prompt, categoryName: categoryName(prompt.categoryId)) { answer($0, to: prompt) }
                }
                if estimate != nil, detail?.userCategoryId == nil {
                    SuggestedCategoryBanner(categoryName: categoryName(txn.category)) { choose(txn.category) }
                }
                reviewToggle
                EditField(label: "Note", placeholder: "Add a note (optional)", text: $note) { saveNote() }
                TxnCategoryPicker(categories: companion.summary?.categories ?? [],
                                  selected: detail?.userCategoryId,
                                  effective: txn.category,
                                  effectiveNote: estimate != nil ? "suggested" : "automatic",
                                  split: detail?.hasSplits ?? false) { choose($0) }
            }
            .padding(22)
        }
        .scrollDismissesKeyboard(.interactively)
        .bSheet([.large])
        .onAppear(perform: load)
        .onDisappear(perform: saveNote)
    }

    private var reviewToggle: some View {
        Toggle(isOn: Binding(get: { reviewed }, set: { v in
            reviewed = v
            Haptics.tick()
            companion.applyLedgerEdit { try $0.setReviewed(transactionId: txn.id, v) }
        })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Reviewed").font(F.medium(15)).foregroundStyle(T.paper)
                Text("You've looked at this one.").font(F.body(12)).foregroundStyle(T.muted)
            }
        }
        .tint(T.jade)
    }

    private func load() {
        companion.seedCategoriesIfNeeded()
        detail = try? CompanionStore.standaloneLedgerEditor?.transactionDetail(id: txn.id)
        note = detail?.note ?? ""
        reviewed = detail?.reviewed ?? false
        estimate = CategoriseRuntime.learning.estimate(for: txn.id)
    }

    private func saveNote() {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (detail?.note ?? "") else { return }
        if companion.applyLedgerEdit({ try $0.setNote(transactionId: txn.id, trimmed) }) {
            detail?.note = trimmed.isEmpty ? nil : trimmed
        }
    }

    private func choose(_ categoryId: String?) {
        Haptics.tick()
        if companion.applyLedgerEdit({ try $0.setCategory(transactionId: txn.id, categoryId: categoryId) }) {
            detail?.userCategoryId = categoryId
            estimate = nil
            offerToLearn(categoryId)
        }
    }

    /// After a pick (or a confirmed suggestion): offer to tag this payee's
    /// other transactions and future ones the same way.
    private func offerToLearn(_ categoryId: String?) {
        guard let categoryId,
              let s = try? CategoriseRuntime.learning.suggestion(afterSetting: categoryId, on: txn.id),
              s.shouldPrompt else {
            withAnimation(M.settle) { prompt = nil }
            return
        }
        withAnimation(M.settle) { prompt = s }
    }

    private func answer(_ choice: CategoryLearningChoice, to suggestion: CategorySuggestion) {
        Haptics.tick()
        withAnimation(M.settle) { prompt = nil }
        guard choice != .justThisOne else { return }
        do {
            try CategoriseRuntime.learning.apply(suggestion, choice: choice)
            Haptics.success()
        } catch {
            Haptics.error()
        }
        companion.rebuildStandaloneSummary()
    }

    private func categoryName(_ id: String) -> String {
        companion.summary?.categories?.first { $0.id == id }?.name ?? "this category"
    }
}

private struct TxnEditHeader: View {
    let txn: Summary.Txn
    let detail: LedgerTransactionDetail?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(txn.merchant).font(F.display(24)).foregroundStyle(T.paper).lineLimit(2)
            HStack(spacing: 6) {
                Text((txn.cents > 0 ? "+" : "") + abs(txn.cents).dollars.money())
                    .font(F.mono(14)).foregroundStyle(txn.cents > 0 ? T.jade : T.paper)
                Text("· \(CompanionFormat.day(txn.ts))")
                if let account = detail?.accountName { Text("· \(account)").lineLimit(1) }
                if txn.pending { Text("· pending").foregroundStyle(T.brass) }
            }
            .font(F.body(12.5))
            .foregroundStyle(T.muted)
            if let name = detail?.name, !name.isEmpty, name != txn.merchant {
                Text(name).font(F.mono(11)).foregroundStyle(T.muted).lineLimit(2)
            }
        }
    }
}

/// The category list: the override (checked) or, with none, the category the
/// bank's mapping gives (marked "automatic"). "Automatic" clears the override.
private struct TxnCategoryPicker: View {
    let categories: [Summary.Category]
    let selected: String?
    let effective: String
    var effectiveNote = "automatic"
    let split: Bool
    let choose: (String?) -> Void

    var body: some View {
        StatementSection(title: "Category") {
            if split {
                Text("This one is split; the category applies to your share.")
                    .font(F.body(12)).foregroundStyle(T.muted).padding(.vertical, 8)
            }
            row(id: nil, name: "Automatic", icon: nil, note: selected == nil ? "in use" : nil)
            ForEach(groups, id: \.title) { g in
                RuleLabel(leading: g.title).padding(.top, 12)
                ForEach(g.items, id: \.id) { c in
                    row(id: c.id, name: c.name, icon: c.icon,
                        note: selected == nil && c.id == effective ? effectiveNote : nil)
                }
            }
            if categories.isEmpty {
                Text("No categories yet.").font(F.body(13)).foregroundStyle(T.muted).padding(.vertical, 12)
            }
        }
    }

    private var groups: [(title: String, items: [Summary.Category])] {
        [("Spending", "spending"), ("Income", "income"), ("Transfers", "transfer")].compactMap { title, key in
            let items = categories.filter { $0.group == key }
            return items.isEmpty ? nil : (title, items)
        }
    }

    private func row(id: String?, name: String, icon: String?, note: String?) -> some View {
        let checked = id == selected
        return Button { if !checked { choose(id) } } label: {
            RuledRow(minHeight: 46) {
                HStack(spacing: 12) {
                    GlyphTile(icon: icon, color: checked ? T.jade : T.muted, size: 28)
                    Text(name).font(F.medium(14.5)).foregroundStyle(T.paper).lineLimit(1)
                    if let note { Text(note).font(F.body(11.5)).foregroundStyle(T.muted) }
                    Spacer(minLength: 8)
                    if checked {
                        Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(T.jade)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}
