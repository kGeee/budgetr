import CoreData
import Foundation

/// The learning categoriser's live objects, shared by the bank stack (the
/// auto-categoriser runs after each sync) and the screens (the prompt, the
/// rules list, the review queue). Standalone only: paired installs never sync
/// banks and never reach the screens that use these.
@MainActor
enum CategoriseRuntime {
    /// Rules + "Suggested" markers: `Application Support/category-rules.json`.
    static let store: CategoryRuleStoring = FileCategoryRuleStore()

    /// Over the view context, which the edit sheets also write through.
    static let learning = CategoryLearning(context: PersistenceController.shared.container.viewContext, store: store)

    /// Whether this build knows a categorize server (Info.plist or override).
    static var remoteLookupAvailable: Bool { CategoryLookupConfig.baseURL() != nil }

    /// The auto-categoriser for `BankRegistration`. Its estimator carries no
    /// user rules (it applies those itself, by category id). When the remote
    /// step changes anything the summary is rebuilt on the main actor.
    static func makeAutoCategoriser(persistence: PersistenceController) -> AutoCategoriser {
        let auto = AutoCategoriser(container: persistence.container, store: store, estimator: .live())
        auto.onBackgroundChange = {
            Task { @MainActor in CompanionRuntime.store.rebuildStandaloneSummary() }
        }
        return auto
    }
}
