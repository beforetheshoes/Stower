import Foundation
import GRDB
import SQLiteData

/// How a save the user asked for is going, for whoever is waiting to open
/// what it becomes.
public enum QueuedSaveProgress: Equatable, Sendable {
    /// Nothing to open yet.
    case saving
    /// There is an item to open. Its offline copy may still be on its way.
    case saved(itemID: UUID)
    /// The save ended, or is waiting for the user, with nothing to open.
    case stopped
}

extension StowerRepository {
    /// Notes which item the current save became, and puts the tags it asked
    /// for on that item. Each is added once: one the reader removes while the
    /// page is still being fetched stays removed.
    ///
    /// A write that is not made for a queued save has only `names` to add.
    static func recordSavedItem(
        _ db: Database,
        itemID: UUID,
        now: Date,
        uuid: UUIDGenerator,
        addingTags names: [String] = []
    ) throws {
        var names = names
        if let jobID = QueuedSave.jobID, let job = try IngestionJobLocalTable.find(jobID).fetchOne(db) {
            names = merging(job.tags, into: names)
            try IngestionJobLocalTable
                .find(jobID)
                .update {
                    $0.itemID = #bind(itemID as UUID?)
                    $0.tags = #bind([])
                }
                .execute(db)
        }
        try addTags(db, named: names, to: itemID, now: now, uuid: uuid)
    }

    static func _queuedSaveUpdates(
        database: any DatabaseWriter
    ) -> @Sendable (UUID) -> AsyncThrowingStream<QueuedSaveProgress, any Error> {
        { jobID in
            let observation = ValueObservation
                .tracking { db in try queuedSaveProgress(db, jobID: jobID) }
                .removeDuplicates()
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        for try await progress in observation.values(in: database) {
                            continuation.yield(progress)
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

    static func queuedSaveProgress(_ db: Database, jobID: UUID) throws -> QueuedSaveProgress {
        guard let job = try IngestionJobLocalTable.find(jobID).fetchOne(db) else { return .stopped }
        if let itemID = job.itemID,
           try SavedItemSyncTable.where({ $0.id.eq(itemID) && $0.deletedAt.is(nil) }).fetchCount(db) > 0 {
            return .saved(itemID: itemID)
        }
        if job.kind == IngestionJob.Kind.url.rawValue {
            // An article that was in the library before it was shared again
            // can be opened without waiting for the save to refresh it.
            let url = savedURL(fromPayload: job.payload)
            if let itemID = try liveItemID(db, sourceURL: url) ?? existingLiveItemID(db, matching: url) {
                return .saved(itemID: itemID)
            }
        }
        switch IngestionJob.Status(rawValue: job.status) {
        case .queued, .processing:
            return .saving
        case .completed, .dismissed, .failed, .needsVerification, nil:
            return .stopped
        }
    }
}
