import SwiftUI

/// "Category rules": every "always categorise <payee> as <category>" the user
/// has made — change its category or delete it — plus the opt-in for the
/// remote merchant lookup. Deleting a rule leaves past transactions as they are.
struct CategoryRulesSheet: View {
    @EnvironmentObject private var companion: CompanionStore
    @State private var rules: [CategoryRule] = []
    @State private var editing: CategoryRule?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Category rules").font(F.display(26)).foregroundStyle(T.paper)
                Text("New transactions from these payees are categorised for you on every sync. Changing or deleting a rule never changes transactions already categorised.")
                    .font(F.body(12.5)).foregroundStyle(T.muted)
                    .fixedSize(horizontal: false, vertical: true)
                CategoryRuleList(rules: rules, name: categoryName, edit: { editing = $0 }, delete: delete)
                RemoteLookupToggle()
            }
            .padding(22)
        }
        .bSheet([.large])
        .onAppear(perform: reload)
        .sheet(item: $editing) { rule in
            RuleCategoryPicker(rule: rule, categories: companion.summary?.categories ?? []) { change(rule, to: $0) }
        }
    }

    private func reload() { rules = CategoriseRuntime.learning.rules() }

    private func categoryName(_ id: String) -> String {
        companion.summary?.categories?.first { $0.id == id }?.name ?? "Missing category"
    }

    private func change(_ rule: CategoryRule, to categoryId: String) {
        editing = nil
        try? CategoriseRuntime.learning.changeRule(payeeKey: rule.payeeKey, to: categoryId)
        Haptics.tick()
        reload()
    }

    private func delete(_ rule: CategoryRule) {
        try? CategoriseRuntime.learning.deleteRule(payeeKey: rule.payeeKey)
        Haptics.tick()
        withAnimation(M.settle) { reload() }
    }
}

private struct CategoryRuleList: View {
    let rules: [CategoryRule]
    let name: (String) -> String
    let edit: (CategoryRule) -> Void
    let delete: (CategoryRule) -> Void

    var body: some View {
        StatementSection(title: "Rules", count: rules.count) {
            if rules.isEmpty {
                Text("No rules yet. Pick a category for a transaction and budgetr will offer to do the same for that payee.")
                    .font(F.body(13)).foregroundStyle(T.muted).padding(.vertical, 12)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(rules) { rule in
                RuledRow(minHeight: 52) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(CategoryRuleKey.displayName(rule.payeeKey)).font(F.medium(14.5)).foregroundStyle(T.paper).lineLimit(1)
                            Text("→ \(name(rule.categoryId))").font(F.body(12)).foregroundStyle(T.muted).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        menu(rule)
                    }
                }
            }
        }
    }

    private func menu(_ rule: CategoryRule) -> some View {
        Menu {
            Button { edit(rule) } label: { Label("Change category", systemImage: "pencil") }
            Button(role: .destructive) { delete(rule) } label: { Label("Delete rule", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(T.muted)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Actions for \(CategoryRuleKey.displayName(rule.payeeKey))")
    }
}

/// Picks the category a rule assigns.
private struct RuleCategoryPicker: View {
    let rule: CategoryRule
    let categories: [Summary.Category]
    let choose: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(CategoryRuleKey.displayName(rule.payeeKey)).font(F.display(22)).foregroundStyle(T.paper)
                StatementSection(title: "Always categorise as") {
                    ForEach(categories, id: \.id) { c in
                        Button { if c.id != rule.categoryId { choose(c.id) } } label: { row(c) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .padding(22)
        }
        .bSheet([.medium, .large])
    }

    private func row(_ c: Summary.Category) -> some View {
        RuledRow(minHeight: 46) {
            HStack(spacing: 12) {
                GlyphTile(icon: c.icon, color: c.id == rule.categoryId ? T.jade : T.muted, size: 28)
                Text(c.name).font(F.medium(14.5)).foregroundStyle(T.paper).lineLimit(1)
                Spacer(minLength: 8)
                if c.id == rule.categoryId {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(T.jade)
                }
            }
        }
    }
}

/// The opt-in for asking the categorize server about merchants budgetr
/// doesn't recognise. Off by default; disabled when this build has no server.
struct RemoteLookupToggle: View {
    @State private var on = CategoryEstimator.isRemoteLookupOptedIn()
    private let available = CategoriseRuntime.remoteLookupAvailable

    var body: some View {
        StatementSection(title: "Look up unknown merchants") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: Binding(get: { on && available }, set: set)) {
                    Text(available ? "Ask budgetr's server" : "Not available in this build")
                        .font(F.medium(14.5)).foregroundStyle(available ? T.paper : T.muted)
                }
                .tint(T.jade)
                .disabled(!available)
                Text("When on, only merchant names budgetr doesn't recognise are sent, like \"blue bottle\". Never amounts, dates, accounts or balances, and never person-to-person payments like Venmo or Zelle. Off unless you turn it on.")
                    .font(F.body(12)).foregroundStyle(T.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 12)
        }
    }

    private func set(_ value: Bool) {
        on = value
        CategoryEstimator.setRemoteLookupOptedIn(value)
        Haptics.tick()
    }
}
