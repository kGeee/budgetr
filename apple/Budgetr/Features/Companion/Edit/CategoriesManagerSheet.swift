import SwiftUI

/// The category list (standalone mode): add one, rename one, archive or
/// restore one. Archiving hides a category from pickers and budgets; its
/// transactions keep it.
struct CategoriesManagerSheet: View {
    @EnvironmentObject private var companion: CompanionStore
    @State private var rows: [LedgerCategoryRow] = []
    @State private var newName = ""
    @State private var newGroup = "spending"
    @State private var renaming: LedgerCategoryRow?
    @State private var renameText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Categories").font(F.display(26)).foregroundStyle(T.paper)
                addSection
                CategoryRowsSection(title: "Active", rows: rows.filter { !$0.archived }, rename: startRename, toggle: toggleArchive)
                let archived = rows.filter(\.archived)
                if !archived.isEmpty {
                    CategoryRowsSection(title: "Archived", rows: archived, rename: startRename, toggle: toggleArchive)
                }
            }
            .padding(22)
        }
        .scrollDismissesKeyboard(.interactively)
        .bSheet([.large])
        .onAppear(perform: reload)
        .alert("Rename category", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") { commitRename() }
        }
    }

    private var addSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            EditField(label: "New category", placeholder: "Name", text: $newName) { add() }
            Segmented(options: [("Spending", "spending"), ("Income", "income"), ("Transfer", "transfer")], selection: $newGroup)
            PillButton(title: "Add category", systemImage: "plus", role: .primary) { add() }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                .opacity(newName.trimmingCharacters(in: .whitespaces).isEmpty ? 0.5 : 1)
        }
    }

    private func reload() {
        companion.seedCategoriesIfNeeded()
        rows = (try? CompanionStore.standaloneLedgerEditor?.categoryRows()) ?? []
    }

    private func add() {
        let name = newName
        let group = newGroup
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if companion.applyLedgerEdit({ _ = try $0.createCategory(name: name, group: group) }) {
            Haptics.success()
            newName = ""
            reload()
        }
    }

    private func startRename(_ row: LedgerCategoryRow) {
        renameText = row.name
        renaming = row
    }

    private func commitRename() {
        guard let row = renaming else { return }
        let name = renameText
        renaming = nil
        if companion.applyLedgerEdit({ try $0.renameCategory(id: row.id, name: name) }) { reload() }
    }

    private func toggleArchive(_ row: LedgerCategoryRow) {
        Haptics.tick()
        if companion.applyLedgerEdit({ try $0.setCategoryArchived(id: row.id, !row.archived) }) { reload() }
    }
}

private struct CategoryRowsSection: View {
    let title: String
    let rows: [LedgerCategoryRow]
    let rename: (LedgerCategoryRow) -> Void
    let toggle: (LedgerCategoryRow) -> Void

    var body: some View {
        StatementSection(title: title, count: rows.count) {
            ForEach(rows) { row in
                RuledRow(minHeight: 48) {
                    HStack(spacing: 12) {
                        GlyphTile(icon: row.icon, color: row.archived ? T.muted : T.jade, size: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.name).font(F.medium(14.5)).foregroundStyle(row.archived ? T.muted : T.paper).lineLimit(1)
                            Text(row.group.capitalized).font(F.body(11.5)).foregroundStyle(T.muted)
                        }
                        Spacer(minLength: 8)
                        menu(row)
                    }
                }
            }
        }
    }

    private func menu(_ row: LedgerCategoryRow) -> some View {
        Menu {
            Button { rename(row) } label: { Label("Rename", systemImage: "pencil") }
            Button { toggle(row) } label: {
                Label(row.archived ? "Restore" : "Archive", systemImage: row.archived ? "arrow.uturn.backward" : "archivebox")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(T.muted)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Actions for \(row.name)")
    }
}
