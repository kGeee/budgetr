import Foundation

/// An in-memory stand-in for the bank stack, for SwiftUI previews only.
/// Never registered in the running app (see `BankRegistration`).
@MainActor
final class PreviewBankManager: BankConnectionManaging {
    private var rows: [BankConnection]

    init(_ rows: [BankConnection] = PreviewBankManager.sample) { self.rows = rows }

    nonisolated static let sample: [BankConnection] = [
        BankConnection(id: "sfin_preview_a", provider: .simplefin, displayName: "Chase, Fidelity",
                       status: .active, lastSyncAt: Date().addingTimeInterval(-2 * 3600), lastError: nil, accountCount: 4),
        BankConnection(id: "sfin_preview_b", provider: .simplefin, displayName: "Ally",
                       status: .error, lastSyncAt: Date().addingTimeInterval(-3 * 86_400),
                       lastError: BankSourceError.authRevoked.code, accountCount: 1),
    ]

    func connections() throws -> [BankConnection] { rows }

    func connect(setupToken: String, provider: BankProviderKind) async throws -> BankConnectOutcome {
        try? await Task.sleep(for: .seconds(1))
        if setupToken.lowercased().contains("used") { throw BankSourceError.setupTokenAlreadyUsed }
        let id = "sfin_preview_\(rows.count)"
        rows.append(BankConnection(id: id, provider: provider, displayName: "SimpleFIN",
                                   status: .active, lastSyncAt: Date(), lastError: nil, accountCount: 2))
        return BankConnectOutcome(connectionId: id, firstSyncMessage: nil)
    }

    func refresh(connectionId: String, manual: Bool) async -> String? {
        try? await Task.sleep(for: .milliseconds(600))
        return "Synced recently. Try again after 4:10 PM."
    }

    func disconnect(id: String) throws { rows.removeAll { $0.id == id } }
}

extension ConnectModel {
    /// A model over `PreviewBankManager`, for `#Preview`s.
    static func preview(_ rows: [BankConnection] = PreviewBankManager.sample) -> ConnectModel {
        ConnectModel(manager: PreviewBankManager(rows))
    }
}
