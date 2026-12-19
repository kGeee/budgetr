import Foundation
import SwiftUI

/// The phone's half of companion sync, read-only.
///
/// Port of the read path in `archive/expo-companion/src/sync/client.ts`: GET the summary with
/// `If-None-Match`, open the envelope, gate on version, keep it. No outbox —
/// this build shows what the Mac publishes and sends nothing back.
struct RelayClient {
    let material: PairingMaterial

    enum Outcome {
        case fresh(Summary, etag: String?)
        case notModified
        /// The Mac is paired but hasn't published yet.
        case nothingYet
        case updateRequired
        case tampered
        case offline(String)
        case failed(String)
    }

    func fetchSummary(etag: String?) async -> Outcome {
        guard let url = summaryURL else { return .failed("the pairing has a bad relay address") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("Bearer \(material.channelToken)", forHTTPHeaderField: "Authorization")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            return .offline(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { return .failed("no response from the relay") }

        switch http.statusCode {
        case 304: return .notModified
        case 404: return .nothingYet
        case 401, 403: return .failed("the relay no longer recognises this pairing — pair again")
        case 200: break
        default: return .failed("relay error (\(http.statusCode))")
        }

        do {
            let summary = try SummaryContract.open(data, key: material.keyBytes)
            return .fresh(summary, etag: http.value(forHTTPHeaderField: "ETag"))
        } catch SummaryContract.Failure.updateRequired {
            return .updateRequired
        } catch SummaryContract.Failure.tampered {
            return .tampered
        } catch {
            return .failed("the Mac sent something this version can't read")
        }
    }

    private var summaryURL: URL? { channelURL("/summary") }

    func channelURL(_ path: String) -> URL? {
        var base = material.relayUrl
        while base.hasSuffix("/") { base.removeLast() }
        guard let channel = material.channelId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "\(base)/v1/channels/\(channel)\(path)")
    }
}

/// Pairing, the cached summary, and sync status — one instance, owned by the
/// shell. Render-from-cache first, refresh on foreground and on pull.
///
/// Failure modes are states, not crashes: offline or a failed check keeps the
/// last good summary on screen with a banner saying so; a newer format says
/// "update the app".
///
/// Two sources for the summary (`AppMode`): the paired Mac's relay (default,
/// today's path) or, in standalone mode, an on-device `SummaryProviding` built
/// from the Core Data ledger. Standalone only engages when a provider is
/// registered; with none, everything below behaves exactly as it always has.
/// In standalone mode `phase` is `.paired` — "a summary source is active" — so
/// the shell shows the same companion screens.
@MainActor
final class CompanionStore: ObservableObject {
    enum Phase: Equatable { case unpaired, paired, updateRequired }

    @Published private(set) var phase: Phase = .unpaired
    /// Every change is handed to the widgets, so they never lag the screens.
    @Published private(set) var summary: Summary? {
        didSet { if summary != oldValue { WidgetPublisher.publish(summary) } }
    }
    @Published private(set) var lastSyncAt: Date?
    /// Human sentence when the last refresh didn't land; nil when healthy.
    @Published private(set) var syncError: String?
    @Published private(set) var refreshing = false
    /// Edits made here that the Mac hasn't confirmed applying yet.
    @Published private(set) var pending: [CompanionOp] = []

    private var material: PairingMaterial?
    private var etag: String?

    private static let keychainAccount = "budgetr.companion.pairing"
    private static let lastSyncKey = "budgetr.companion.lastSync"
    private static let standaloneLastSyncKey = "budgetr.standalone.lastSync"
    private static let pairedCacheFile = "companion-summary.json"
    private static let standaloneCacheFile = "standalone-summary.json"

    // ── Standalone seam ──────────────────────────────────────────────
    // Registered once at launch (before the first CompanionStore is made, or
    // follow with `reloadMode()`). Phase 4 registers the provider, phase 3 the
    // refresher. Instance-injected ones (tests, previews) win over these.

    /// Builds the summary on-device in standalone mode. nil = standalone is inert.
    static var standaloneSummaryProvider: SummaryProviding?
    /// Pulls bank data into the ledger before each standalone rebuild. Optional.
    static var standaloneRefresher: StandaloneRefreshing?
    /// Applies outbox ops (split, payback, add person) on device in standalone
    /// mode, where no Mac will. nil = they stay pending, as before.
    static var standaloneOpApplier: StandaloneOpApplying?
    /// Category / budget / transaction edits in standalone mode. See
    /// `applyLedgerEdit(_:)`.
    static var standaloneLedgerEditor: LedgerEditing?

    private let injectedProvider: SummaryProviding?
    private let injectedRefresher: StandaloneRefreshing?
    private let defaults: UserDefaults

    private var summaryProvider: SummaryProviding? { injectedProvider ?? Self.standaloneSummaryProvider }
    private var refresher: StandaloneRefreshing? { injectedRefresher ?? Self.standaloneRefresher }

    /// The persisted choice. See `isStandalone` for whether it is in effect.
    var mode: AppMode { AppMode.load(from: defaults) }
    /// True when the summary is built on this device: standalone mode chosen AND
    /// a provider registered.
    var isStandalone: Bool { mode == .standalone && summaryProvider != nil }

    init(
        summaryProvider: SummaryProviding? = nil,
        refresher: StandaloneRefreshing? = nil,
        defaults: UserDefaults = .standard
    ) {
        injectedProvider = summaryProvider
        injectedRefresher = refresher
        self.defaults = defaults
        #if DEBUG
        if CompanionDemo.isActive {
            phase = .paired
            summary = CompanionDemo.make()
            lastSyncAt = Date().addingTimeInterval(-180)
            // Observers don't fire from an initialiser's own assignments.
            WidgetPublisher.publish(summary)
            return
        }
        #endif
        if isStandalone {
            loadStandaloneState()
        } else {
            loadPairedState()
        }
    }

    private func loadPairedState() {
        if let data = try? KeychainStore.get(Self.keychainAccount, synchronizable: false),
           let m = try? JSONDecoder().decode(PairingMaterial.self, from: data) {
            material = m
            phase = .paired
            summary = Self.loadCache(Self.pairedCacheFile)
            pending = OutboxStore.load()
            let t = defaults.double(forKey: Self.lastSyncKey)
            lastSyncAt = t > 0 ? Date(timeIntervalSince1970: t) : nil
        }
    }

    private func loadStandaloneState() {
        phase = .paired
        summary = Self.loadCache(Self.standaloneCacheFile)
        let t = defaults.double(forKey: Self.standaloneLastSyncKey)
        lastSyncAt = t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// Re-reads `AppMode` (and the registered provider) and switches source.
    /// Call after changing the mode or registering a provider late.
    func reloadMode() async {
        #if DEBUG
        if CompanionDemo.isActive { return }
        #endif
        material = nil
        etag = nil
        summary = nil
        lastSyncAt = nil
        syncError = nil
        pending = []
        phase = .unpaired
        if isStandalone {
            loadStandaloneState()
        } else {
            loadPairedState()
        }
        await refresh()
    }

    var isPaired: Bool { phase != .unpaired }

    /// Over a day old: say so, so stale numbers never pass as today's.
    var isStale: Bool {
        guard let lastSyncAt else { return summary != nil }
        return Date().timeIntervalSince(lastSyncAt) > 24 * 3600
    }

    /// Decodes and keeps a scanned or pasted code. Returns a sentence for the
    /// user on failure, nil on success.
    func pair(_ code: String) async -> String? {
        let m: PairingMaterial
        do {
            m = try PairingCode.decode(code)
        } catch {
            Haptics.error()
            return (error as? LocalizedError)?.errorDescription ?? "That isn't a budgetr pairing code."
        }
        do {
            // This device only: the key arrived by camera and leaves with the
            // phone, never through iCloud Keychain.
            try KeychainStore.set(try JSONEncoder().encode(m), for: Self.keychainAccount, synchronizable: false)
        } catch {
            Haptics.error()
            return "Couldn't save the pairing to the Keychain."
        }
        material = m
        etag = nil
        summary = nil
        // Pairing with a Mac means its summary is the one to show.
        AppMode.paired.save(to: defaults)
        // Edits queued for a previous pairing belong to that Mac.
        pending = []
        OutboxStore.save([])
        Self.clearCache(Self.pairedCacheFile)
        phase = .paired
        Haptics.success()
        await refresh()
        return nil
    }

    /// Queues an edit for the Mac and sends it straight away if it can.
    /// It shows as pending until the Mac confirms it in a summary.
    func submit(_ op: CompanionOp) async {
        if isStandalone, Self.standaloneOpApplier != nil {
            // Applied here and now; one that can't apply yet (its transaction
            // or person is missing) stays pending in memory and is retried on
            // every rebuild, or discarded by the user.
            pending.append(op)
            Haptics.success()
            rebuildStandaloneSummary()
            return
        }
        pending.append(op)
        persistPending()
        Haptics.success()
        await refresh()
    }

    /// Everyone you can split with: the Mac's people, plus anyone added here
    /// that the Mac hasn't confirmed yet — so a new friend is usable at once.
    var knownPeople: [Summary.Person] {
        var people = summary?.people ?? []
        let ids = Set(people.map(\.id))
        for op in pending {
            if case .addPerson(let o) = op, !ids.contains(o.personId) {
                people.append(.init(id: o.personId, name: o.name, color: o.color, cents: 0, openCount: 0, lastSettledAt: nil, handle: o.handle))
            }
        }
        return people
    }

    /// Queues someone new and returns their (phone-minted) id. A name the Mac
    /// already has resolves to that person on the Mac's side.
    @discardableResult
    func addPerson(name: String, handle: String?) async -> String {
        let palette = ["#6FE3A6", "#7FB2E0", "#E0C36F", "#B59CE0", "#5FC9C0", "#E08FB8", "#9AD17F", "#F0897B"]
        let taken = Set(knownPeople.compactMap { $0.color?.uppercased() })
        let color = palette.first { !taken.contains($0) } ?? palette[knownPeople.count % palette.count]
        let personId = "person_\(CompanionOp.newId().prefix(12))"
        let h = handle?.trimmingCharacters(in: .whitespacesAndNewlines)
        await submit(.addPerson(.init(
            id: CompanionOp.newId(), ts: CompanionOp.now(), personId: personId,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            handle: (h?.isEmpty ?? true) ? nil : h, color: color
        )))
        return personId
    }

    /// Drops an edit that hasn't reached the Mac yet — or has, but not been
    /// applied; the Mac ignores ids it never receives.
    func discard(_ op: CompanionOp) {
        pending.removeAll { $0.id == op.id }
        persistPending()
    }

    /// Demo edits live in memory only: written to the real queue, they'd be
    /// sent to a real Mac the moment this phone paired with one.
    private func persistPending() {
        #if DEBUG
        if CompanionDemo.isActive { return }
        #endif
        // Standalone ops never travel; the paired queue on disk isn't theirs.
        if isStandalone { return }
        OutboxStore.save(pending)
    }

    func unpair() {
        try? KeychainStore.delete(Self.keychainAccount, synchronizable: false)
        pending = []
        OutboxStore.save([])
        Self.clearCache(Self.pairedCacheFile)
        defaults.removeObject(forKey: Self.lastSyncKey)
        material = nil
        etag = nil
        summary = nil
        lastSyncAt = nil
        syncError = nil
        phase = .unpaired
    }

    func refresh(manual: Bool = false) async {
        #if DEBUG
        if CompanionDemo.isActive {
            refreshing = true
            try? await Task.sleep(for: .milliseconds(700))
            lastSyncAt = Date()
            refreshing = false
            if manual { Haptics.success() }
            return
        }
        #endif
        if isStandalone {
            await refreshStandalone(manual: manual)
            return
        }
        guard let material, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if manual { Haptics.thud() }

        let client = RelayClient(material: material)
        // Edits first, so the summary fetched next has the best chance of
        // already reflecting them.
        var pushProblem: String?
        let gate = OutboxContract.partition(pending, peer: summary?.outboxVersion)
        switch await client.push(gate.send, deviceId: OutboxStore.deviceId) {
        case .sent: break
        case .offline: pushProblem = "Offline — your edits will send when you're back."
        case .failed(let why): pushProblem = why.prefix(1).uppercased() + why.dropFirst()
        }

        // A fresh summary is needed to see confirmations, so skip the ETag
        // while anything is waiting.
        switch await client.fetchSummary(etag: summary == nil || !pending.isEmpty ? nil : etag) {
        case .fresh(let s, let tag):
            let applied = Set(s.appliedOpIds)
            withAnimation(M.settle) {
                summary = s
                pending.removeAll { applied.contains($0.id) }
            }
            OutboxStore.save(pending)
            etag = tag
            Self.saveCache(s, Self.pairedCacheFile)
            markSynced()
            // Held only because the last summary we had was older or missing;
            // this one says the Mac reads them, so don't wait a whole sync.
            if !gate.held.isEmpty, OutboxContract.partition(pending, peer: s.outboxVersion).held.isEmpty {
                _ = await client.push(pending, deviceId: OutboxStore.deviceId)
            }
        case .notModified:
            markSynced()
        case .nothingYet:
            syncError = "Your Mac hasn't published a summary yet — open budgetr there."
        case .updateRequired:
            phase = .updateRequired
        case .tampered:
            syncError = "Sync data failed verification — showing saved data."
        case .offline:
            syncError = "Offline — showing saved data."
        case .failed(let why):
            syncError = why.prefix(1).uppercased() + why.dropFirst()
        }
        if syncError == nil, let pushProblem { syncError = pushProblem }
        let held = OutboxContract.partition(pending, peer: summary?.outboxVersion).held.count
        if syncError == nil, held > 0, summary != nil {
            syncError = "Update budgetr on your Mac to add people from this phone — \(held) \(held == 1 ? "edit is" : "edits are") waiting. Your other edits still sync."
        }
        if manual && syncError == nil { Haptics.success() }
    }

    private func markSynced(key: String = CompanionStore.lastSyncKey) {
        syncError = nil
        let now = Date()
        lastSyncAt = now
        defaults.set(now.timeIntervalSince1970, forKey: key)
    }

    /// Standalone refresh: bring bank data into the ledger (if a refresher is
    /// registered), then rebuild the summary from it. A failed rebuild keeps the
    /// last good summary on screen, like an offline relay does. `lastSyncAt` is
    /// the last successful rebuild.
    private func refreshStandalone(manual: Bool) async {
        guard let provider = summaryProvider, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if manual { Haptics.thud() }

        let bankProblem = await refresher?.refreshBanks(manual: manual)
        if buildStandalone(provider) { syncError = bankProblem }
        if manual && syncError == nil { Haptics.success() }
    }

    /// Applies any pending standalone ops, rebuilds the summary from the
    /// ledger and keeps it. Returns false (and sets `syncError`) when the
    /// build failed.
    @discardableResult
    private func buildStandalone(_ provider: SummaryProviding) -> Bool {
        if !pending.isEmpty, let applier = Self.standaloneOpApplier {
            _ = try? applier.apply(pending)
        }
        do {
            let s = try provider.buildSummary(asOf: Date())
            let applied = Set(s.appliedOpIds)
            withAnimation(M.settle) {
                summary = s
                pending.removeAll { applied.contains($0.id) }
            }
            Self.saveCache(s, Self.standaloneCacheFile)
            markSynced(key: Self.standaloneLastSyncKey)
            return true
        } catch {
            syncError = "Couldn't build your summary on this device — showing saved data."
            return false
        }
    }

    /// Standalone only: rebuilds the summary from the ledger without touching
    /// the banks — the cheap refresh after an edit made on this phone.
    func rebuildStandaloneSummary() {
        guard isStandalone, let provider = summaryProvider else { return }
        buildStandalone(provider)
    }

    /// Standalone only: runs one edit against the on-device ledger, then
    /// rebuilds the summary so every screen shows it. Returns false when there
    /// is no editor (paired mode) or the edit failed.
    @discardableResult
    func applyLedgerEdit(_ edit: (LedgerEditing) throws -> Void) -> Bool {
        guard isStandalone, let editor = Self.standaloneLedgerEditor else { return false }
        do {
            try edit(editor)
        } catch {
            Haptics.error()
            return false
        }
        rebuildStandaloneSummary()
        return true
    }

    // ── Cache ────────────────────────────────────────────────────────
    // The decrypted summary, so the app opens on numbers rather than a spinner.
    // Application Support, excluded from backup, and file-protected on iOS so
    // it's unreadable while the phone is locked.

    private static func cacheURL(_ file: String) -> URL? {
        guard let dir = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ) else { return nil }
        return dir.appendingPathComponent(file)
    }

    private static func loadCache(_ file: String) -> Summary? {
        guard let url = cacheURL(file), let data = try? Data(contentsOf: url) else { return nil }
        return try? SummaryContract.decode(data)
    }

    private static func saveCache(_ s: Summary, _ file: String) {
        guard var url = cacheURL(file), let data = try? JSONEncoder().encode(s) else { return }
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try? data.write(to: url, options: .atomic)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    private static func clearCache(_ file: String) {
        guard let url = cacheURL(file) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

// ── Outbox transport ─────────────────────────────────────────────────

extension RelayClient {
    enum PushOutcome: Equatable { case sent, offline, failed(String) }

    /// POSTs the whole queue as one sealed batch. Safe to repeat.
    func push(_ ops: [CompanionOp], deviceId: String) async -> PushOutcome {
        guard !ops.isEmpty else { return .sent }
        guard let url = channelURL("/outbox") else { return .failed("the pairing has a bad relay address") }

        let batch = OutboxBatch(
            v: OutboxContract.version(for: ops),
            deviceId: deviceId,
            batchId: CompanionOp.newId(),
            createdAt: CompanionOp.now(),
            ops: ops
        )
        let body: Data
        do {
            body = try JSONEncoder().encode(Envelope.seal(try JSONEncoder().encode(batch), key: material.keyBytes))
        } catch {
            return .failed("couldn't seal the edit")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("Bearer \(material.channelToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(batch.batchId, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = body

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed("no response from the relay") }
            if (200..<300).contains(http.statusCode) { return .sent }
            if http.statusCode == 401 || http.statusCode == 403 { return .failed("the relay no longer recognises this pairing — pair again") }
            return .failed("relay refused the edit (\(http.statusCode))")
        } catch {
            return .offline
        }
    }
}
