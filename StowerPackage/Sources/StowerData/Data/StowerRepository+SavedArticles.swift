import Dependencies
import Foundation
import SQLiteData

/// Saving something the library may already have.
///
/// An article with its copy in place is left exactly as it is, whichever way
/// it is saved again: a second look at the page could only lose what the
/// reader did with it, or replace a good copy with a worse one. Refresh is
/// how the reader asks for the page as it is now.
extension StowerRepository {
    /// The article already saved from this address, if its copy is in place,
    /// so that the page need not be fetched. What the save asked for besides
    /// the page, its tag, is added. Throws when the save has been closed.
    static func _keepSavedArticle(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (_ sourceURL: String, _ canonicalURL: String?) async throws -> SavedItem? {
        { sourceURL, canonicalURL in
            @Dependency(\.date.now)
            var now
            @Dependency(\.uuid)
            var uuid
            // Most saves are of something new, and finding that out should
            // not cost a write lock on the shared database.
            let isKnown = try await database.read { db in
                try savedArticleID(db, sourceURL: sourceURL, canonicalURL: canonicalURL) != nil
            }
            guard isKnown else { return nil }
            let item: SavedItem? = try await database.write { db in
                _ = try queuedSaveDate(db)
                guard let id = try savedArticleID(db, sourceURL: sourceURL, canonicalURL: canonicalURL) else {
                    return nil
                }
                guard try hasCopy(db, itemID: id) else {
                    // Still to be captured, which may fail. The tag need not
                    // wait for that.
                    try recordSavedItem(db, itemID: id, now: now, uuid: uuid)
                    return nil
                }
                return try keep(
                    db,
                    itemID: id,
                    sourceURL: sourceURL,
                    canonicalURL: canonicalURL,
                    now: now,
                    uuid: uuid
                )
            }
            scheduleSync()
            return item
        }
    }

    /// Ends a save with the article the library already has.
    static func keep(
        _ db: Database,
        itemID: UUID,
        sourceURL: String?,
        canonicalURL: String?,
        now: Date,
        uuid: UUIDGenerator
    ) throws -> SavedItem? {
        if let provisionalID = try provisionalItemID(db, sourceURL: sourceURL), provisionalID != itemID {
            try mergeProvisionalItem(db, id: provisionalID, into: itemID)
        }
        let tags = try closeHeldSaves(
            db,
            matching: [normalizedURLKey(sourceURL), normalizedURLKey(canonicalURL)],
            now: now
        )
        try recordSavedItem(db, itemID: itemID, now: now, uuid: uuid, addingTags: tags)
        if let jobID = QueuedSave.jobID {
            // Closed with the same write, or a save cut short right after it
            // would look like one that has a page left to install.
            try IngestionJobLocalTable
                .find(jobID)
                .where { $0.kind.eq(IngestionJob.Kind.url.rawValue) }
                .update {
                    $0.status = IngestionJob.Status.completed.rawValue
                    $0.claimedAt = nil as Date?
                    $0.processedAt = #bind(now as Date?)
                    $0.lastError = nil as String?
                }
                .execute(db)
        }
        guard let sync = try SavedItemSyncTable.find(itemID).fetchOne(db) else { return nil }
        return toDomain(sync: sync, local: try SavedItemContentLocalTable.find(itemID).fetchOne(db))
    }

    /// The live article saved from this address, or from another address of
    /// the same page. One that has its copy goes before one that does not.
    static func savedArticleID(_ db: Database, sourceURL: String?, canonicalURL: String?) throws -> UUID? {
        let candidates = try [
            existingLiveItemID(db, matching: canonicalURL ?? sourceURL),
            liveItemID(db, sourceURL: sourceURL),
        ]
        .compactMap(\.self)
        return try candidates.first { try hasCopy(db, itemID: $0) } ?? candidates.first
    }

    /// Whether everything there was to save of an article is saved: here, or
    /// in iCloud and on its way.
    static func hasCopy(_ db: Database, itemID: UUID) throws -> Bool {
        let local: (String, String?, Int)? = try SavedItemContentLocalTable
            .where { $0.itemID.eq(itemID) }
            .select { ($0.localStatus, $0.localError, $0.captureVersion) }
            .fetchOne(db)
        if let (status, error, captureVersion) = local {
            if status == "available" {
                return try captureVersion > 0 || !isBeingSaved(db, itemID: itemID)
            }
            // One with a copy installed is being refreshed, or was when the
            // app quit. One with an error is missing something.
            guard ["notDownloaded", "downloading"].contains(status), error == nil, captureVersion == 0 else {
                return false
            }
        }
        return try SavedArticleCaptureSyncTable.where { $0.itemID.eq(itemID) }.fetchCount(db) > 0
    }

    /// Whether a save of this article wrote its text and did not get to the
    /// end: it is still running, it was cut short, or it failed.
    private static func isBeingSaved(_ db: Database, itemID: UUID) throws -> Bool {
        try IngestionJobLocalTable
            .where { $0.kind.eq(IngestionJob.Kind.url.rawValue) && $0.itemID.is(itemID) }
            .where { $0.status.neq(IngestionJob.Status.completed.rawValue) }
            .fetchCount(db) > 0
    }

    // MARK: - Tags that came with a save

    static func addTags(_ db: Database, named names: [String], to itemID: UUID, now: Date, uuid: UUIDGenerator) throws {
        for name in names {
            let tag = try findOrCreateTag(db, name: name, colorHex: nil, now: now, uuid: uuid)
            try assignTag(db, tagID: tag.id, to: itemID, now: now, uuid: uuid)
        }
    }

    /// Adds names a job does not have yet, whatever their capitals.
    static func addTags(_ db: Database, named names: [String], toJob jobID: UUID) throws {
        guard let job = try IngestionJobLocalTable.find(jobID).fetchOne(db) else { return }
        let tags = merging(names, into: job.tags)
        guard tags != job.tags else { return }
        try IngestionJobLocalTable
            .find(jobID)
            .update { $0.tags = #bind(tags) }
            .execute(db)
    }

    static func merging(_ names: [String], into tags: [String]) -> [String] {
        names.reduce(into: tags) { tags, name in
            guard !tags.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
            tags.append(name)
        }
    }
}
