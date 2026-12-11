import SwiftUI

/// Wires the standalone edit path at launch: the ledger editor, the on-device
/// op applier, and the summary provider that reports shared expenses. Call
/// after `CompanionStore.standaloneSummaryProvider` is registered — it wraps
/// whatever builder is there. Paired installs register these too but never
/// reach them (every entry point checks `isStandalone`).
enum StandaloneEditing {
    @MainActor
    static func registerLive(persistence: PersistenceController = .shared) {
        let ctx = persistence.container.viewContext
        let store = FileSharedLedgerStore()
        if let base = CompanionStore.standaloneSummaryProvider, !(base is StandaloneSummaryProvider) {
            CompanionStore.standaloneSummaryProvider = StandaloneSummaryProvider(base: base, context: ctx, store: store)
        }
        CompanionStore.standaloneOpApplier = StandaloneOpApplier(context: ctx, store: store)
        CompanionStore.standaloneLedgerEditor = CoreDataLedgerEditor(context: ctx)
        // A standalone ledger that synced before categories were seeded at
        // sync time gets the defaults now (no-op when it has any, or is empty).
        if AppMode.load() == .standalone {
            DefaultCategorySeeding.seedAtLaunchIfNeeded(in: persistence.container)
        }
    }
}

extension CompanionStore {
    /// A ledger that has never had categories (SimpleFIN sends none) gets the
    /// default set, so there is something to pick and budget. Normally already
    /// done at sync / launch (`DefaultCategorySeeding`); this is the fallback.
    func seedCategoriesIfNeeded() {
        guard isStandalone, (summary?.categories ?? []).isEmpty else { return }
        applyLedgerEdit { try $0.seedDefaultCategories() }
    }
}

extension View {
    /// Standalone only: tapping the row opens the transaction's edit sheet.
    /// Paired mode leaves the row exactly as it was.
    func editableTransaction(_ txn: Summary.Txn) -> some View {
        modifier(EditableTransaction(txn: txn))
    }
}

private struct EditableTransaction: ViewModifier {
    @EnvironmentObject private var companion: CompanionStore
    let txn: Summary.Txn
    @State private var open = false

    func body(content: Content) -> some View {
        if companion.isStandalone {
            content
                .contentShape(Rectangle())
                .onTapGesture {
                    Haptics.tap()
                    open = true
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Edit its category, note and review")
                .sheet(isPresented: $open) { TransactionEditSheet(txn: txn) }
        } else {
            content
        }
    }
}

/// The More-tab entry for the standalone editors.
struct StandaloneEditEntries: View {
    @EnvironmentObject private var companion: CompanionStore
    @State private var showingCategories = false
    @State private var showingRules = false
    @State private var showingReview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Your ledger")
            Card(padding: 0) {
                VStack(spacing: 0) {
                    entry("tag", "Categories", detail: "Add, rename, archive") { showingCategories = true }
                    Rule()
                    entry("tray", "To review", detail: reviewDetail) { showingReview = true }
                    Rule()
                    entry("wand.and.stars", "Category rules", detail: "Payees you've taught") { showingRules = true }
                }
            }
        }
        .sheet(isPresented: $showingCategories) { CategoriesManagerSheet() }
        .sheet(isPresented: $showingReview) { UncategorisedReviewSheet() }
        .sheet(isPresented: $showingRules) { CategoryRulesSheet() }
    }

    /// "3 to categorise" — uncategorised plus suggested, in the summary's ledger.
    private var reviewDetail: String {
        let n = ReviewQueue(summary: companion.summary, suggested: CategoriseRuntime.learning.suggestedTransactionIds()).count
        return n == 0 ? "All caught up" : "\(n) to categorise"
    }

    private func entry(_ symbol: String, _ label: String, detail: String, open: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            open()
        } label: {
            entryRow(symbol, label, detail: detail)
        }
        .buttonStyle(.plain)
    }

    private func entryRow(_ symbol: String, _ label: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(T.muted)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(T.panel2))
            Text(label).font(F.body(14)).foregroundStyle(T.paper)
            Spacer()
            Text(detail).font(F.body(12.5)).foregroundStyle(T.muted).lineLimit(1)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(T.muted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

/// Shared field chrome for the edit sheets: a muted label over a text field
/// and a strong rule, as in the split sheet's note.
struct EditField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var decimal = false
    var onCommit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(F.medium(13)).foregroundStyle(T.muted)
            field
                .font(decimal ? F.mono(17) : F.body(15))
                .foregroundStyle(T.paper)
                .frame(minHeight: 44)
                .onSubmit(onCommit)
            Rule(strong: true)
        }
    }

    @ViewBuilder
    private var field: some View {
        #if os(iOS)
        if decimal {
            TextField(placeholder, text: $text).keyboardType(.decimalPad)
        } else {
            TextField(placeholder, text: $text)
        }
        #else
        TextField(placeholder, text: $text)
        #endif
    }
}
