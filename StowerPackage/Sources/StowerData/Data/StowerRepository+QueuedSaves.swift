import Dependencies
import Foundation
import GRDB
import SQLiteData

/// The queue job that the current work belongs to.
///
/// A save writes to the library long after it was queued, and the user may
/// have deleted the article by then. Deleting closes the article's jobs, so
/// a write made for a job can tell whether it is still wanted.
public enum QueuedSave {
    @TaskLocal public static var jobID: UUID?
}

/// The article was deleted while it was being saved, so there is nothing
/// left to save it into. Not a failure: the save simply stops.
public struct SaveCancelledError: Error, Equatable {
    public init() {}
}

extension StowerRepository {
    /// When the save being made was asked for, or nil when the write is not
    /// made for a queued save. Throws when that save has been closed.
    static func queuedSaveDate(_ db: Database) throws -> Date? {
        guard let jobID = QueuedSave.jobID,
              let job = try IngestionJobLocalTable
                  .find(jobID)
                  .select({ ($0.status, $0.createdAt) })
                  .fetchOne(db)
        else { return nil }
        guard job.0 != IngestionJob.Status.completed.rawValue else { throw SaveCancelledError() }
        return job.1
    }

    /// Closes the unfinished saves of an article that is being deleted, so
    /// that a capture still running does not bring it back.
    static func closeUnfinishedSaves(_ db: Database, itemID: UUID, now: Date) throws {
        guard let item = try SavedItemSyncTable.find(itemID).fetchOne(db) else { return }
        let keys = Set([item.sourceURL, item.canonicalURL].compactMap(normalizedURLKey))
        let open: [String] = [
            IngestionJob.Status.queued.rawValue,
            IngestionJob.Status.processing.rawValue,
            IngestionJob.Status.needsVerification.rawValue,
        ]
        let unfinished: [(UUID, String)] = try IngestionJobLocalTable
            .where { $0.kind.eq(IngestionJob.Kind.url.rawValue) }
            .where { $0.status.in(open) }
            .select { ($0.id, $0.payload) }
            .fetchAll(db)
        var closed = [UUID]()
        for (id, payload) in unfinished {
            guard let key = normalizedURLKey(savedURL(fromPayload: payload)), keys.contains(key) else { continue }
            closed.append(id)
        }
        if !closed.isEmpty {
            try IngestionJobLocalTable
                .where { $0.id.in(closed) }
                .update {
                    $0.status = IngestionJob.Status.completed.rawValue
                    $0.claimedAt = nil as Date?
                    $0.processedAt = #bind(now as Date?)
                }
                .execute(db)
        }
        // No capture is coming any more. Restored from the trash, the article
        // should offer Refresh and not wait for one.
        try setProvisionalCapture(
            db,
            id: itemID,
            failureMessage: ProvisionalContentStatus.failureMessage("It was deleted while it was being saved."),
            now: now
        )
    }

    /// The URL a `.url` job saves, spelled as its article's `sourceURL` is.
    static func savedURL(fromPayload payload: String) -> String {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(string: trimmed)?.absoluteString ?? trimmed
    }

    /// Records how a provisional article's capture is going. Does nothing to
    /// an article that has been captured.
    static func setProvisionalCapture(_ db: Database, id: UUID, failureMessage: String?, now: Date) throws {
        let status: String = failureMessage == nil
            ? ProvisionalContentStatus.capturePending
            : ProvisionalContentStatus.captureFailed
        try SavedItemContentLocalTable
            .where { $0.itemID.eq(id) }
            .where { $0.localStatus.in(ProvisionalContentStatus.all) }
            .update {
                $0.localStatus = status
                $0.localError = #bind(failureMessage)
                $0.updatedAt = now
            }
            .execute(db)
    }

    /// Recovers jobs whose drain never came back to them: the app was
    /// terminated while they ran. Those with attempts left are queued again;
    /// the rest are reported as failed, and so is an article that was
    /// waiting for its capture from one of them.
    static func recoverStaleClaims(_ db: Database, now: Date, kind: IngestionJob.Kind? = nil) throws {
        let staleBefore = now.addingTimeInterval(-600)
        let claimed: [IngestionJobLocalTable] = try IngestionJobLocalTable
            .where { $0.status.eq(IngestionJob.Status.processing.rawValue) }
            .where { $0.claimedAt < #bind(staleBefore as Date?) }
            .fetchAll(db)
        let stale = claimed.filter { job in kind.map { $0.rawValue == job.kind } ?? true }
        guard !stale.isEmpty else { return }

        let retried: [UUID] = stale.filter { $0.attemptCount < IngestionJob.maximumAttempts }.map(\.id)
        try IngestionJobLocalTable
            .where { $0.id.in(retried) }
            .update {
                $0.status = IngestionJob.Status.queued.rawValue
                $0.claimedAt = nil as Date?
            }
            .execute(db)

        let message = "Import interrupted before it could finish."
        let failed = stale.filter { $0.attemptCount >= IngestionJob.maximumAttempts }
        let failedIDs: [UUID] = failed.map(\.id)
        try IngestionJobLocalTable
            .where { $0.id.in(failedIDs) }
            .update {
                $0.status = IngestionJob.Status.failed.rawValue
                $0.claimedAt = nil as Date?
                $0.lastError = #bind(message as String?)
            }
            .execute(db)
        for job in failed where job.kind == IngestionJob.Kind.url.rawValue {
            guard let id = try provisionalItemID(db, sourceURL: savedURL(fromPayload: job.payload)) else { continue }
            try setProvisionalCapture(
                db,
                id: id,
                failureMessage: ProvisionalContentStatus.failureMessage(message),
                now: now
            )
        }
    }

    /// Folds a provisional article into the one the library already had.
    ///
    /// Only the rendered page can say that two addresses are the same
    /// article, and by then the text has been saved as an article of its
    /// own. The older one is kept, listed where the new save was, with what
    /// the reader did to either.
    static func mergeProvisionalItem(_ db: Database, id provisionalID: UUID, into itemID: UUID) throws {
        guard let provisional = try SavedItemSyncTable.find(provisionalID).fetchOne(db),
              let existing = try SavedItemSyncTable.find(itemID).fetchOne(db)
        else { return }
        let isStarred: Bool = provisional.isStarred || existing.isStarred
        let position: Int? = provisional.lastReadBlockIndex ?? existing.lastReadBlockIndex
        try SavedItemSyncTable
            .find(itemID)
            .update {
                $0.createdAt = #bind(provisional.createdAt)
                $0.isRead = #bind(provisional.isRead)
                $0.isStarred = #bind(isStarred)
                $0.lastReadBlockIndex = #bind(position)
            }
            .execute(db)

        let existingTagIDs: [UUID] = try ItemTagSyncTable
            .where { $0.itemID.eq(itemID) }
            .select(\.tagID)
            .fetchAll(db)
        try ItemTagSyncTable
            .where { $0.itemID.eq(provisionalID) }
            .where { !$0.tagID.in(existingTagIDs) }
            .update { $0.itemID = #bind(itemID) }
            .execute(db)
        try deleteItemRows(db, ids: [provisionalID])
    }

    /// Deletes items and everything stored under their IDs.
    ///
    /// Content sync tables key their `id` on the item's ID and have no
    /// foreign keys, so they must be deleted explicitly or their rows
    /// (including multi-hundred-MB website zips) outlive the item in both the
    /// local database and CloudKit.
    static func deleteItemRows(_ db: Database, ids: [UUID]) throws {
        try ItemTagSyncTable.where { $0.itemID.in(ids) }.delete().execute(db)
        try SavedArticleCaptureChunkSyncTable.where { $0.itemID.in(ids) }.delete().execute(db)
        try SavedArticleCaptureSyncTable.where { $0.itemID.in(ids) }.delete().execute(db)
        try SavedWebsiteArchiveSyncTable.where { $0.id.in(ids) }.delete().execute(db)
        try SavedPDFContentSyncTable.where { $0.id.in(ids) }.delete().execute(db)
        try SavedTextContentSyncTable.where { $0.id.in(ids) }.delete().execute(db)
        try SavedAssetManifestSyncTable.where { $0.itemID.in(ids) }.delete().execute(db)
        try ItemStorageLocalTable.where { $0.itemID.in(ids) }.delete().execute(db)
        try SavedItemSyncTable.where { $0.id.in(ids) }.delete().execute(db)
    }
}

// MARK: - Following a save

/// Where an article's local content stands.
public struct ItemContentStatus: Equatable, Sendable {
    public var processingState: ProcessingState
    public var processingError: String?
    public var captureVersion: Int
    /// Whether the article is still the text saved ahead of its capture.
    public var isProvisional: Bool

    public init(
        processingState: ProcessingState,
        processingError: String? = nil,
        captureVersion: Int = 0,
        isProvisional: Bool = false
    ) {
        self.processingState = processingState
        self.processingError = processingError
        self.captureVersion = captureVersion
        self.isProvisional = isProvisional
    }
}

extension StowerRepository {
    static func _contentStatusUpdates(
        database: any DatabaseWriter
    ) -> @Sendable (UUID) -> AsyncThrowingStream<ItemContentStatus, any Error> {
        { id in
            let observation = ValueObservation
                .tracking { db -> ItemContentStatus? in
                    let row: (String, String?, Int)? = try SavedItemContentLocalTable
                        .where { $0.itemID.eq(id) }
                        .select { ($0.localStatus, $0.localError, $0.captureVersion) }
                        .fetchOne(db)
                    guard let (status, error, captureVersion) = row else { return nil }
                    return ItemContentStatus(
                        processingState: processingState(fromStatus: status),
                        processingError: error,
                        captureVersion: captureVersion,
                        isProvisional: ProvisionalContentStatus.all.contains(status)
                    )
                }
                .removeDuplicates()
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        for try await status in observation.values(in: database) {
                            if let status { continuation.yield(status) }
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }
}
