import CoreData

/// Owns the Core Data stack (local-only for now).
///
/// Built with `NSPersistentContainer` so it builds with a free Apple Developer account.
/// To restore iCloud sync, swap `NSPersistentContainer` back to `NSPersistentCloudKitContainer`,
/// re-add the CloudKit entitlements in Support/Budgetr.entitlements, and restore the
/// NSPersistentHistoryTrackingKey / cloudKitContainerOptions setup below.
final class PersistenceController {
    static let shared = PersistenceController()

    /// In-memory stack for SwiftUI previews and unit tests.
    static var preview: PersistenceController = {
        PersistenceController(inMemory: true)
    }()

    let container: NSPersistentContainer

    /// The compiled model, loaded once per process from the bundle this class
    /// lives in — the app, or the test bundle (which compiles the model too).
    /// Loading it once keeps several stacks (tests, previews) from each
    /// registering their own copy of every entity.
    static let model: NSManagedObjectModel = {
        let bundle = Bundle(for: PersistenceController.self)
        guard let url = bundle.url(forResource: "Model", withExtension: "momd"),
              let model = NSManagedObjectModel(contentsOf: url) else {
            fatalError("Model.momd missing from \(bundle.bundlePath)")
        }
        return model
    }()

    init(inMemory: Bool = false) {
        container = NSPersistentContainer(name: "Model", managedObjectModel: Self.model)

        if inMemory {
            container.persistentStoreDescriptions.first?.url = URL(fileURLWithPath: "/dev/null")
        }

        container.loadPersistentStores { _, error in
            if let error = error as NSError? {
                fatalError("Unresolved Core Data error \(error), \(error.userInfo)")
            }
        }

        container.viewContext.automaticallyMergesChangesFromParent = true
        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        container.viewContext.name = "viewContext"
        container.viewContext.transactionAuthor = "app"
    }

    func newBackgroundContext() -> NSManagedObjectContext {
        let ctx = container.newBackgroundContext()
        ctx.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        ctx.transactionAuthor = "sync"
        return ctx
    }
}
