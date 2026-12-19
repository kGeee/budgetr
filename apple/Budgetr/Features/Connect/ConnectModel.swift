import Foundation
import SwiftUI

/// The connect and settings screens' view of the bank connections.
///
/// Built from an optional `BankConnectionManaging` (see `BankRegistration`):
/// with none, the list is empty and connecting reports that this build can't.
@MainActor
final class ConnectModel: ObservableObject {
    enum ConnectResult: Equatable {
        case connected(connectionId: String, firstSyncMessage: String?)
        /// The sentence to show verbatim; `ConnectModel.lastFailure` has the
        /// error itself, for recovery advice.
        case failed(String)
    }

    @Published private(set) var connections: [BankConnection] = []
    /// Connection ids with a manual refresh running.
    @Published private(set) var refreshing: Set<String> = []
    /// The last manual refresh's outcome, per connection, for its row.
    @Published private(set) var notes: [String: String] = [:]
    @Published private(set) var loadError: String?
    /// The last failed connect's error (nil after a success or a non-bank error).
    @Published private(set) var lastFailure: BankSourceError?

    private let manager: BankConnectionManaging?

    static let unavailableMessage = "Connecting a bank isn't available in this build of budgetr yet. Pair with your Mac for now."

    init(manager: BankConnectionManaging?) {
        self.manager = manager
        reload()
    }

    var isAvailable: Bool { manager != nil }
    var hasConnections: Bool { !connections.isEmpty }

    func reload() {
        guard let manager else { return }
        do {
            let list = try manager.connections()
            if list != connections { connections = list }
            // A note belongs to the connection it was written for: one for a
            // connection that is gone must not reappear on a later one.
            let live = Set(list.map(\.id))
            if notes.keys.contains(where: { !live.contains($0) }) { notes = notes.filter { live.contains($0.key) } }
            loadError = nil
        } catch {
            loadError = "Couldn't read your bank connections on this device."
        }
    }

    func connect(setupToken: String, provider: BankProviderKind,
                 progress: @escaping @MainActor (BankConnectStage) -> Void = { _ in }) async -> ConnectResult {
        guard let manager else {
            lastFailure = nil
            return .failed(Self.unavailableMessage)
        }
        defer { reload() }
        do {
            let outcome = try await manager.connect(setupToken: setupToken, provider: provider, progress: progress)
            lastFailure = nil
            return .connected(connectionId: outcome.connectionId, firstSyncMessage: outcome.firstSyncMessage)
        } catch let error as BankSourceError {
            lastFailure = error
            return .failed(error.userMessage)
        } catch {
            lastFailure = nil
            return .failed(error.localizedDescription)
        }
    }

    /// One connection's accounts and history, for the "connected" step.
    func inventory(_ connectionId: String) -> ConnectionInventory {
        guard manager != nil else { return .empty }
        return (try? ConnectionInventory.read(connectionId: connectionId,
                                              container: PersistenceController.shared.container)) ?? .empty
    }

    /// Refreshes one connection on request; the row shows what came of it.
    func refresh(_ id: String) async {
        guard let manager, !refreshing.contains(id) else { return }
        refreshing.insert(id)
        notes[id] = nil
        let message = await manager.refresh(connectionId: id, manual: true)
        refreshing.remove(id)
        notes[id] = message ?? "Up to date."
        reload()
    }

    /// - Returns: a sentence on failure, nil on success.
    func disconnect(_ id: String) -> String? {
        guard let manager else { return Self.unavailableMessage }
        defer { reload() }
        do {
            try manager.disconnect(id: id)
            notes[id] = nil
            return nil
        } catch {
            return "Couldn't fully remove the connection: \(error.localizedDescription)"
        }
    }
}
