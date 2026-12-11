import Foundation
import SwiftUI

/// The connect and settings screens' view of the bank connections.
///
/// Built from an optional `BankConnectionManaging` (see `BankRegistration`):
/// with none, the list is empty and connecting reports that this build can't.
@MainActor
final class ConnectModel: ObservableObject {
    enum ConnectResult: Equatable {
        case connected(firstSyncMessage: String?)
        case failed(String)
    }

    @Published private(set) var connections: [BankConnection] = []
    /// Connection ids with a manual refresh running.
    @Published private(set) var refreshing: Set<String> = []
    /// The last manual refresh's outcome, per connection, for its row.
    @Published private(set) var notes: [String: String] = [:]
    @Published private(set) var loadError: String?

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
            loadError = nil
        } catch {
            loadError = "Couldn't read your bank connections on this device."
        }
    }

    func connect(setupToken: String, provider: BankProviderKind) async -> ConnectResult {
        guard let manager else { return .failed(Self.unavailableMessage) }
        do {
            let outcome = try await manager.connect(setupToken: setupToken, provider: provider)
            reload()
            return .connected(firstSyncMessage: outcome.firstSyncMessage)
        } catch let error as BankSourceError {
            reload()
            return .failed(error.userMessage)
        } catch {
            reload()
            return .failed(error.localizedDescription)
        }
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
