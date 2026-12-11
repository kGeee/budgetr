import CoreData
import Foundation

/// Writes a `BankSnapshot` into the Core Data ledger — the phone's port of
/// web/lib/simplefin-sync.ts `writeAccountSet` plus the `items` update after it.
/// The rules are the contract's (`LedgerSyncing` in LedgerContracts.swift).
///
/// Core Data has no unique constraints (CloudKit forbids them), so every upsert
/// looks rows up by their business `id` first, and values are only assigned when
/// they differ: re-applying a snapshot leaves the context clean, which is what
/// makes `apply` idempotent rather than merely duplicate-free.
///
/// Work happens on a fresh background context per call, inside `performAndWait`;
/// the view context sees the result through `automaticallyMergesChangesFromParent`.
final class LedgerSync: LedgerSyncing {
    private let container: NSPersistentContainer

    init(container: NSPersistentContainer) {
        self.container = container
    }

    convenience init(persistence: PersistenceController) {
        self.init(container: persistence.container)
    }

    func apply(_ snapshot: BankSnapshot, connectionId: String) throws -> LedgerSyncResult {
        let context = container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        context.transactionAuthor = "bank-sync"

        var outcome: Result<LedgerSyncResult, Error> = .success(LedgerSyncResult())
        context.performAndWait {
            do {
                let result = try Writer(context: context, snapshot: snapshot, connectionId: connectionId).run()
                if context.hasChanges { try context.save() }
                outcome = .success(result)
            } catch {
                context.rollback()
                outcome = .failure(error)
            }
        }
        return try outcome.get()
    }
}

// MARK: - The write

private struct Writer {
    let context: NSManagedObjectContext
    let snapshot: BankSnapshot
    let connectionId: String

    /// SQLite's bound-variable ceiling is generous on Apple platforms, but an
    /// `IN` over a first sync's thousands of ids is still chunked to stay safe.
    static let inChunk = 500

    func run() throws -> LedgerSyncResult {
        var result = LedgerSyncResult()
        let at = snapshot.fetchedAt
        let today = LedgerDates.day(at)
        let windowStart = LedgerDates.day(snapshot.windowStart)
        let windowEnd = LedgerDates.day(snapshot.windowEnd)

        let item = try LedgerFetch.item(id: connectionId, in: context)
            ?? newItem(at: at)
        set(item, \.source, snapshot.provider.rawValue)

        let accountIds = snapshot.accounts.map(\.id).filter { !$0.isEmpty }
        let existingAccounts = try LedgerFetch.byId(CDAccount.self, "CDAccount", ids: accountIds, in: context) {
            // Prefer the copy already on this connection, then any with an item.
            ($0.item?.id == connectionId ? 2 : 0) + ($0.item != nil ? 1 : 0)
        }
        let rules = try tagRules()
        var movedFrom = Set<NSManagedObjectID>()
        var added: [CDTransaction] = []

        for bank in snapshot.accounts where !bank.id.isEmpty {
            let existing = existingAccounts[bank.id]
            let account = existing ?? CDAccount(context: context)
            if let existing {
                if let old = existing.item, old.objectID != item.objectID { movedFrom.insert(old.objectID) }
            } else {
                account.id = bank.id
                account.type = bank.type
                account.subtype = bank.subtype
                account.source = snapshot.provider.rawValue
                account.excluded = false
            }
            // Keep the type the account already has (a guess is for new rows only),
            // and re-sign the balance for it the way the web's `storedBalance` does.
            let finalType = account.type ?? bank.type
            if account.item?.objectID != item.objectID { account.item = item }
            set(account, \.name, Self.accountName(bank.name))
            set(account, \.currentBalance, Self.restated(bank.currentBalance, from: bank.type, to: finalType).map(NSNumber.init(value:)))
            set(account, \.availableBalance, Self.restated(bank.availableBalance, from: bank.type, to: finalType).map(NSNumber.init(value:)))
            set(account, \.isoCurrencyCode, bank.isoCurrencyCode)
            set(account, \.updatedAt, at)
            result.accounts += 1

            try writeSnapshot(account, type: finalType, day: today)
            let counts = try writeTransactions(bank, into: account, windowStart: windowStart, windowEnd: windowEnd, isNew: existing == nil)
            result.added += counts.added.count
            result.modified += counts.modified
            result.removed += counts.removed
            added += counts.added
            if !bank.holdings.isEmpty { try writeHoldings(bank, into: account, at: at) }
        }

        applyTagRules(rules, to: added)

        result.warnings = snapshot.messages.map(\.text)
        set(item, \.institutionName, snapshot.institutionName)
        set(item, \.lastSyncAt, at)
        if result.warnings.isEmpty {
            set(item, \.status, BankConnectionStatus.active.rawValue)
            set(item, \.error, nil)
        } else {
            set(item, \.status, BankConnectionStatus.error.rawValue)
            set(item, \.error, "simplefin:" + result.warnings.joined(separator: " · "))
        }
        if item.hasChanges { set(item, \.updatedAt, at) }

        removeEmptiedItems(movedFrom, keep: item)
        return result
    }

    // MARK: Item

    private func newItem(at: Date) -> CDItem {
        let item = CDItem(context: context)
        item.id = connectionId
        item.source = snapshot.provider.rawValue
        item.institutionId = snapshot.provider.rawValue
        item.institutionName = snapshot.institutionName
        item.status = BankConnectionStatus.active.rawValue
        item.createdAt = at
        item.updatedAt = at
        return item
    }

    /// A reconnect moves accounts onto the new connection; an older connection
    /// of the same kind left with no accounts is the stale half — drop it
    /// (web `removeEmptiedSimplefinItems`).
    private func removeEmptiedItems(_ ids: Set<NSManagedObjectID>, keep: CDItem) {
        for id in ids where id != keep.objectID {
            guard let old = try? context.existingObject(with: id) as? CDItem,
                  old.source == snapshot.provider.rawValue,
                  (old.accounts?.count ?? 0) == 0 else { continue }
            context.delete(old)
        }
    }

    // MARK: Balance snapshot

    private func writeSnapshot(_ account: CDAccount, type: String, day: String) throws {
        let balance = Self.signed(type: type, account.currentBalance?.doubleValue)
        let rows = ((account.balanceSnapshots as? Set<CDBalanceSnapshot>) ?? [])
            .filter { $0.date == day }
            .sorted { ($0.id ?? "") < ($1.id ?? "") }
        let snap = rows.first ?? {
            let s = CDBalanceSnapshot(context: context)
            s.id = "\(account.id ?? ""):\(day)"
            s.date = day
            s.account = account
            s.isoCurrencyCode = account.isoCurrencyCode
            return s
        }()
        for extra in rows.dropFirst() { context.delete(extra) }
        set(snap, \.balance, balance)
        set(snap, \.type, type)
    }

    // MARK: Transactions

    private func writeTransactions(
        _ bank: BankAccount, into account: CDAccount,
        windowStart: String, windowEnd: String, isNew: Bool
    ) throws -> (added: [CDTransaction], modified: Int, removed: Int) {
        // Last one wins if the provider lists an id twice.
        var incoming: [String: BankTransaction] = [:]
        var order: [String] = []
        for t in bank.transactions where !t.id.isEmpty {
            if incoming.updateValue(t, forKey: t.id) == nil { order.append(t.id) }
        }

        // One fetch for the account's own rows; ids not found there (first sync,
        // or rows orphaned elsewhere) get a chunked IN fetch.
        var byId: [String: CDTransaction] = [:]
        var duplicates: [CDTransaction] = []
        func index(_ rows: [CDTransaction]) {
            for row in rows {
                guard let id = row.id else { continue }
                if let kept = byId[id] {
                    // CloudKit can deliver a second copy; keep the one carrying overlays.
                    if Self.overlayWeight(row) > Self.overlayWeight(kept) {
                        byId[id] = row; duplicates.append(kept)
                    } else { duplicates.append(row) }
                } else { byId[id] = row }
            }
        }
        var own: [CDTransaction] = []
        if !isNew {
            let request = NSFetchRequest<CDTransaction>(entityName: "CDTransaction")
            request.predicate = NSPredicate(format: "account == %@", account)
            request.returnsObjectsAsFaults = false
            own = try context.fetch(request)
        }
        index(own)
        let missing = order.filter { byId[$0] == nil }
        if !missing.isEmpty {
            index(try LedgerFetch.all(CDTransaction.self, "CDTransaction", ids: missing, in: context))
        }
        for dup in Set(duplicates) where incoming[dup.id ?? ""] != nil { context.delete(dup) }

        var added: [CDTransaction] = []
        var modified = 0
        for id in order {
            let t = incoming[id]!
            let row: CDTransaction
            if let existing = byId[id] {
                row = existing
                modified += 1
            } else {
                row = CDTransaction(context: context)
                row.id = id
                row.category = t.category
                row.categoryDetailed = t.categoryDetailed
                row.paymentChannel = t.paymentChannel
                added.append(row)
            }
            if row.account?.objectID != account.objectID { row.account = account }
            // Provider-owned fields only; category the user set, reviewed, notes,
            // splits and tags are overlays and never touched here.
            set(row, \.amount, t.amount == 0 ? 0 : t.amount)
            set(row, \.isoCurrencyCode, t.isoCurrencyCode)
            set(row, \.date, t.date)
            set(row, \.name, t.name)
            set(row, \.merchantName, t.merchantName)
            set(row, \.pending, t.pending)
        }

        // A pending charge usually returns under a new id once it posts. A pending
        // row of this account dated inside the window that the provider no longer
        // lists has posted or dropped off, so it goes. Never outside the window.
        var removed = 0
        for row in own where row.pending && !row.isDeleted {
            guard let id = row.id, incoming[id] == nil, let date = row.date,
                  date >= windowStart, date <= windowEnd else { continue }
            context.delete(row)
            removed += 1
        }
        return (added, modified, removed)
    }

    // MARK: Tag rules

    private func tagRules() throws -> [(pattern: String, tag: CDTag)] {
        let request = NSFetchRequest<CDTagRule>(entityName: "CDTagRule")
        return try context.fetch(request).compactMap { rule in
            guard let tag = rule.tag, let pattern = rule.pattern?.lowercased(), !pattern.isEmpty else { return nil }
            return (pattern, tag)
        }
    }

    /// web/lib/tag-rules.ts plain `contains`: merchant name OR name contains the
    /// pattern, case-insensitively. Only new rows — a tag the user removed from an
    /// existing row is not re-added by a later sync.
    private func applyTagRules(_ rules: [(pattern: String, tag: CDTag)], to rows: [CDTransaction]) {
        guard !rules.isEmpty else { return }
        for row in rows {
            let merchant = (row.merchantName ?? "").lowercased()
            let name = (row.name ?? "").lowercased()
            for rule in rules where merchant.contains(rule.pattern) || name.contains(rule.pattern) {
                if !((row.tags as? Set<CDTag>)?.contains(rule.tag) ?? false) { row.addToTags(rule.tag) }
            }
        }
    }

    // MARK: Holdings

    /// Only when the provider sent positions for this account: upsert each, then
    /// drop this account's positions it no longer lists.
    private func writeHoldings(_ bank: BankAccount, into account: CDAccount, at: Date) throws {
        let securities = try LedgerFetch.byId(CDSecurity.self, "CDSecurity",
                                              ids: Array(Set(bank.holdings.map(\.securityId))), in: context) { _ in 0 }
        var newSecurities: [String: CDSecurity] = [:]
        var current: [String: CDHolding] = [:]
        for h in (account.holdings as? Set<CDHolding>) ?? [] {
            guard let id = h.id else { continue }
            if current[id] == nil { current[id] = h } else { context.delete(h) }
        }
        var listed = Set<String>()
        for h in bank.holdings {
            listed.insert(h.id)
            let security = securities[h.securityId] ?? newSecurities[h.securityId] ?? {
                let s = CDSecurity(context: context)
                s.id = h.securityId
                newSecurities[h.securityId] = s
                return s
            }()
            if let symbol = h.symbol { set(security, \.tickerSymbol, symbol) }
            if let name = h.name { set(security, \.name, name) }
            if security.isoCurrencyCode == nil { security.isoCurrencyCode = h.isoCurrencyCode }
            if security.closePrice == nil, let price = h.price { security.closePrice = NSNumber(value: price) }

            let holding = current[h.id] ?? {
                let x = CDHolding(context: context)
                x.id = h.id
                x.account = account
                return x
            }()
            if holding.security?.objectID != security.objectID { holding.security = security }
            set(holding, \.quantity, h.quantity)
            set(holding, \.costBasis, h.costBasis.map(NSNumber.init(value:)))
            set(holding, \.institutionPrice, h.price.map(NSNumber.init(value:)))
            set(holding, \.institutionValue, h.value.map(NSNumber.init(value:)))
            set(holding, \.isoCurrencyCode, h.isoCurrencyCode)
            if holding.hasChanges { holding.updatedAt = at }
        }
        for (id, h) in current where !listed.contains(id) { context.delete(h) }
    }

    // MARK: Helpers

    /// Assign only when different, so an unchanged re-apply leaves no changes.
    private func set<O: NSManagedObject, V: Equatable>(_ object: O, _ key: ReferenceWritableKeyPath<O, V>, _ value: V) {
        if object[keyPath: key] != value { object[keyPath: key] = value }
    }

    static func accountName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Account" : trimmed
    }

    static func isLiability(_ type: String) -> Bool { type == "credit" || type == "loan" }

    /// The snapshot's balance was signed for the inferred type; restate it for
    /// the type the ledger keeps (web `storedBalance(finalType, raw)`).
    static func restated(_ value: Double?, from inferred: String, to final: String) -> Double? {
        guard let value else { return nil }
        let v = isLiability(inferred) == isLiability(final) ? value : -value
        return v == 0 ? 0 : v
    }

    /// web `signedBalance`: liabilities negative.
    static func signed(type: String, _ current: Double?) -> Double {
        let b = current ?? 0
        let v = isLiability(type) ? -b : b
        return v == 0 ? 0 : v
    }

    static func overlayWeight(_ t: CDTransaction) -> Int {
        (t.userCategory != nil ? 4 : 0) + (t.reviewed ? 2 : 0)
            + ((t.notes?.isEmpty == false) ? 1 : 0) + ((t.tags?.count ?? 0) > 0 ? 1 : 0)
            + ((t.splits?.count ?? 0) > 0 ? 4 : 0)
    }
}

// MARK: - Shared lookups

enum LedgerDates {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// "YYYY-MM-DD" in UTC (web `epochToDate`).
    static func day(_ date: Date) -> String { formatter.string(from: date) }

    /// "YYYY-MM-DD" on the user's own clock. Transaction dates are calendar
    /// days with no zone attached, so "today" has to be the day the phone
    /// shows: judged in UTC, the evening in the Americas is already tomorrow.
    static func localDay(_ date: Date = Date(), zone: TimeZone = .autoupdatingCurrent) -> String {
        day(date.addingTimeInterval(TimeInterval(zone.secondsFromGMT(for: date))))
    }
}

enum LedgerFetch {
    /// All rows whose `id` is in `ids`, fetched in chunks.
    static func all<T: NSManagedObject>(_: T.Type, _ entity: String, ids: [String],
                                        in context: NSManagedObjectContext) throws -> [T] {
        var out: [T] = []
        var start = 0
        while start < ids.count {
            let chunk = Array(ids[start..<min(start + Writer.inChunk, ids.count)])
            let request = NSFetchRequest<T>(entityName: entity)
            request.predicate = NSPredicate(format: "id IN %@", chunk)
            request.returnsObjectsAsFaults = false
            out += try context.fetch(request)
            start += Writer.inChunk
        }
        return out
    }

    /// One row per id; when duplicates exist the highest `rank` wins.
    static func byId<T: NSManagedObject>(_ type: T.Type, _ entity: String, ids: [String],
                                         in context: NSManagedObjectContext,
                                         rank: (T) -> Int) throws -> [String: T] {
        var map: [String: T] = [:]
        for row in try all(type, entity, ids: ids, in: context) {
            guard let id = row.value(forKey: "id") as? String else { continue }
            if let kept = map[id], rank(kept) >= rank(row) { continue }
            map[id] = row
        }
        return map
    }

    /// The connection's `CDItem`; with duplicates, the one holding the most accounts.
    static func item(id: String, in context: NSManagedObjectContext) throws -> CDItem? {
        try byId(CDItem.self, "CDItem", ids: [id], in: context) { $0.accounts?.count ?? 0 }[id]
    }
}
