import CoreData
import Foundation

/// The thin Core Data half of `RecurringDetector`: reads the ledger of every
/// account a non-Plaid source feeds, detects, and upserts `CDRecurringStream`
/// rows.
///
/// Ownership: a detected row's id starts with `RecurringDetector.idPrefix`
/// ("det:"). Rows without it came from a provider (Plaid, a desktop sync) and
/// are never read for writing, changed or deleted. An account that already has
/// provider streams is left to its provider — detecting there too would list
/// every bill twice.
///
/// The user's `userLabel` is never written on an existing row. When a detected
/// stream's id changes (a merchant that had one stream now has two, or back),
/// a label on the row that goes away moves to its successor in the same
/// merchant group.
///
/// Idempotent: values are assigned only when they differ and `updatedAt` moves
/// only with them, so a refresh over an unchanged ledger saves nothing.
extension RecurringDetector {
    struct RefreshResult: Equatable {
        var inserted = 0
        var updated = 0
        var removed = 0
        /// Detected streams now in the store.
        var streams = 0
    }

    /// Detect over the whole on-device ledger and save, on a fresh background
    /// context. `now` judges "today" in UTC, the ledger's day convention.
    @discardableResult
    static func refresh(in container: NSPersistentContainer, now: Date = Date()) throws -> RefreshResult {
        let context = container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        context.transactionAuthor = "recurring-detect"
        var outcome: Result<RefreshResult, Error> = .success(RefreshResult())
        context.performAndWait {
            do {
                let r = try refresh(context: context, now: now)
                if context.hasChanges { try context.save() }
                outcome = .success(r)
            } catch {
                context.rollback()
                outcome = .failure(error)
            }
        }
        return try outcome.get()
    }

    @discardableResult
    static func refresh(in persistence: PersistenceController, now: Date = Date()) throws -> RefreshResult {
        try refresh(in: persistence.container, now: now)
    }

    /// The unsaved core. Call on `context`'s queue.
    static func refresh(context: NSManagedObjectContext, now: Date) throws -> RefreshResult {
        func fetch<T: NSManagedObject>(_ entity: String, _ predicate: NSPredicate? = nil) throws -> [T] {
            let req = NSFetchRequest<T>(entityName: entity)
            req.predicate = predicate
            req.returnsObjectsAsFaults = false
            return try context.fetch(req)
        }

        let allStreams: [CDRecurringStream] = try fetch("CDRecurringStream")
        let isDetected = { (s: CDRecurringStream) in (s.id ?? "").hasPrefix(idPrefix) }
        let providerCovered = Set(allStreams.filter { !isDetected($0) }.compactMap { $0.account?.id })

        let accounts: [CDAccount] = try fetch("CDAccount")
        var eligible: [String: CDAccount] = [:]
        for a in accounts {
            guard let id = a.id, (a.source ?? "plaid") != "plaid", !providerCovered.contains(id), eligible[id] == nil else { continue }
            eligible[id] = a
        }

        var txns: [Txn] = []
        if !eligible.isEmpty {
            let rows: [CDTransaction] = try fetch("CDTransaction", NSPredicate(format: "account IN %@", Array(eligible.values)))
            var seen = Set<String>()
            for t in rows {
                guard let id = t.id, let date = t.date, let accountId = t.account?.id, seen.insert(id).inserted else { continue }
                txns.append(Txn(id: id, accountId: accountId, amount: t.amount, date: date, name: t.name ?? "",
                                merchantName: t.merchantName, category: t.category, pending: t.pending,
                                isoCurrencyCode: t.isoCurrencyCode))
            }
        }
        let detected = detect(txns, today: LedgerDates.day(now))

        // Existing detected rows by id; CloudKit can duplicate one, so extras go.
        var result = RefreshResult()
        var existing: [String: CDRecurringStream] = [:]
        for s in allStreams where isDetected(s) {
            if existing[s.id!] == nil { existing[s.id!] = s } else { context.delete(s); result.removed += 1 }
        }

        let produced = Set(detected.map(\.id))
        var rows: [String: CDRecurringStream] = [:]
        for s in detected {
            let row: CDRecurringStream
            if let r = existing[s.id] {
                row = r
            } else {
                row = CDRecurringStream(context: context)
                row.id = s.id
                result.inserted += 1
            }
            rows[s.id] = row
            if apply(s, to: row, account: eligible[s.accountId]) {
                row.updatedAt = now
                if existing[s.id] != nil { result.updated += 1 }
            }
        }

        // Rows detection no longer produces: hand a label on, then remove.
        for (id, row) in existing where !produced.contains(id) {
            if let label = row.userLabel, !label.isEmpty,
               let heir = detected.first(where: { groupId($0.id) == groupId(id) }) {
                if let target = rows[heir.id], (target.userLabel ?? "").isEmpty { target.userLabel = label }
            }
            context.delete(row)
            result.removed += 1
        }
        result.streams = detected.count
        return result
    }

    /// "det:account:direction:merchant" — the id without a per-amount suffix.
    private static func groupId(_ id: String) -> String {
        let parts = id.dropFirst(idPrefix.count).split(separator: ":", omittingEmptySubsequences: false)
        // account ids themselves contain colons ("sfin:ACT-CC"); the suffix, when
        // present, is all digits after the merchant, which has no digits.
        if let last = parts.last, !last.isEmpty, last.allSatisfy(\.isNumber) { return parts.dropLast().joined(separator: ":") }
        return parts.joined(separator: ":")
    }

    /// Writes every provider-shaped field that differs. Never `userLabel`.
    /// - Returns: whether anything changed.
    private static func apply(_ s: Stream, to row: CDRecurringStream, account: CDAccount?) -> Bool {
        var changed = false
        func set<V: Equatable>(_ kp: ReferenceWritableKeyPath<CDRecurringStream, V>, _ v: V) {
            if row[keyPath: kp] != v { row[keyPath: kp] = v; changed = true }
        }
        func setNumber(_ kp: ReferenceWritableKeyPath<CDRecurringStream, NSNumber?>, _ v: Double) {
            if row[keyPath: kp]?.doubleValue != v { row[keyPath: kp] = NSNumber(value: v); changed = true }
        }
        set(\.direction, s.direction)
        set(\.streamDescription, s.description)
        set(\.merchantName, s.merchantName)
        set(\.category, s.category)
        set(\.frequency, s.frequency.rawValue)
        setNumber(\.averageAmount, s.averageAmount)
        setNumber(\.lastAmount, s.lastAmount)
        set(\.lastDate, s.lastDate)
        set(\.predictedNextDate, s.predictedNextDate)
        set(\.isoCurrencyCode, s.isoCurrencyCode ?? "USD")
        set(\.isActive, s.isActive)
        set(\.status, s.status)
        if let account, row.account != account { row.account = account; changed = true }
        return changed
    }
}

/// Runs `RecurringDetector.refresh` after every successful ledger write, so
/// streams follow the bank sync without `LedgerSync` knowing about them. A
/// detection failure never fails the sync — the data already landed.
final class RecurringDetectingLedger: LedgerSyncing {
    private let base: LedgerSyncing
    private let container: NSPersistentContainer
    private let now: () -> Date

    init(_ base: LedgerSyncing, container: NSPersistentContainer, now: @escaping () -> Date = Date.init) {
        self.base = base
        self.container = container
        self.now = now
    }

    convenience init(_ base: LedgerSyncing, persistence: PersistenceController) {
        self.init(base, container: persistence.container)
    }

    func apply(_ snapshot: BankSnapshot, connectionId: String) throws -> LedgerSyncResult {
        let result = try base.apply(snapshot, connectionId: connectionId)
        _ = try? RecurringDetector.refresh(in: container, now: now())
        return result
    }
}
