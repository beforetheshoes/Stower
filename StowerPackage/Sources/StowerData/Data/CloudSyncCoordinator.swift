import CloudKit
import Dependencies
import Foundation

actor CloudSyncCoordinator {
    private let syncNowImpl: @Sendable () async throws -> Void
    private let emit: @Sendable (CloudSyncStatus) -> Void
    private var pendingTask: Task<Void, Never>?
    @Dependency(\.date.now)
    private var currentDate

    init(
        syncNow: @escaping @Sendable () async throws -> Void,
        emit: @escaping @Sendable (CloudSyncStatus) -> Void
    ) {
        self.syncNowImpl = syncNow
        self.emit = emit
    }

    func scheduleSync() async {
        pendingTask?.cancel()
        pendingTask = Task {
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            _ = try? await self.syncNow()
        }
    }

    func syncNow() async throws {
        pendingTask?.cancel()
        pendingTask = nil

        let now = currentDate
        emit(CloudSyncStatus(state: .available, lastSyncAttempt: now, lastSyncSuccess: nil))
        do {
            try await syncNowImpl()
            emit(CloudSyncStatus(state: .available, lastSyncAttempt: now, lastSyncSuccess: now))
        } catch is CancellationError {
            // A newer sync superseded this one. Nothing went wrong, so the
            // status must not flip to an "Issue" the user would see in Settings.
            throw CancellationError()
        } catch where error.isDatabaseSuspension {
            // Stower went to the background. The next activation syncs again.
            throw error
        } catch let error as CKError where error.code == .notAuthenticated {
            emit(CloudSyncStatus(state: .unavailable(error.localizedDescription), lastSyncAttempt: now))
            throw error
        } catch {
            emit(CloudSyncStatus(state: .error(error.localizedDescription), lastSyncAttempt: now, lastSyncSuccess: nil))
            throw error
        }
    }
}

extension Error {
    /// Whether the coordinator has already said all there is to say about
    /// this error, so that it must not be reported as a failed sync.
    var isExpectedSyncInterruption: Bool {
        self is CancellationError || isDatabaseSuspension || (self as? CKError)?.code == .notAuthenticated
    }
}
