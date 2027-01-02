import CloudKit
import Foundation
import SQLiteData

final class StowerSyncEngineDelegate: SyncEngineDelegate {
    private let accountEnded: @Sendable () async -> Void
    private let emit: @Sendable (CloudSyncStatus) -> Void

    /// - Parameter accountEnded: Called when the account in use signs out or
    ///   makes way for another.
    init(
        accountEnded: @escaping @Sendable () async -> Void,
        emit: @escaping @Sendable (CloudSyncStatus) -> Void
    ) {
        self.accountEnded = accountEnded
        self.emit = emit
    }

    func syncEngine(
        _ syncEngine: SQLiteData.SyncEngine,
        accountChanged changeType: CKSyncEngine.Event.AccountChange.ChangeType
    ) async {
        switch changeType {
        case .signIn:
            emit(CloudSyncStatus(state: .available))
        case .signOut:
            await accountEnded()
            emit(CloudSyncStatus(state: .needsLocalReset("iCloud signed out")))
        case .switchAccounts:
            await accountEnded()
            emit(CloudSyncStatus(state: .needsLocalReset("iCloud account changed")))
        @unknown default:
            break
        }
    }
}
