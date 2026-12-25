import CryptoKit
import Dependencies
import Foundation
import SQLiteData

extension StowerRepository {
    /// Maps an `IngestionResult.processingState` to the string value stored
    /// in `savedItemContentLocalTables.localStatus`. Previously all call
    /// sites hardcoded `"available"`, which meant a parse that came back
    /// with zero content still got persisted as "ready to read" — leaving
    /// the reader on a blank screen for anything that couldn't be extracted.
    private static func localStatus(for state: ProcessingState) -> String {
        switch state {
        case .ready:
            return "available"
        case .partial:
            return "partial"
        case .failed:
            return "failed"
        case .extracting:
            return "downloading"
        case .queued:
            return "notDownloaded"
        }
    }

    static func _createItemFromIngestion(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (IngestionResult) async throws -> SavedItem {
        { (result: IngestionResult) async throws -> SavedItem in
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            @Dependency(\.uuid)
            var uuid
            let item: SavedItem = try await database.write { db -> SavedItem in
                let savedSince = try queuedSaveDate(db)
                try closeHeldSaves(
                    db,
                    matching: [normalizedURLKey(result.sourceURL), normalizedURLKey(result.canonicalURL)],
                    now: now
                )
                // The article's text may already be in the library, saved
                // ahead of this capture so it could be read meanwhile. The
                // capture finishes that row where it is: writing a fresh one
                // would reset what the reader did in the meantime (read
                // state, star, position), and under a different ID whenever
                // the rendered page names another canonical URL.
                if let unfinishedID = try unfinishedItemID(db, result: result, savedSince: savedSince) {
                    try updateCapturedMetadata(db, id: unfinishedID, result: result, now: now)
                    try persistLocalContentAndCaches(
                        db: db,
                        itemID: unfinishedID,
                        result: result,
                        now: now,
                        uuid: uuid,
                        updateLocalStatus: localStatus(for: result.processingState)
                    )
                    try recordSavedItem(db, itemID: unfinishedID)
                    if let sync = try SavedItemSyncTable.find(unfinishedID).fetchOne(db) {
                        let local = try SavedItemContentLocalTable.find(unfinishedID).fetchOne(db)
                        return toDomain(sync: sync, local: local)
                    }
                }
                let url = result.canonicalURL ?? result.sourceURL
                // Items saved before IDs were derived from the URL carry a
                // random ID. Re-saving such a URL must refresh that row, not
                // add a second one beside it.
                let itemID = try existingLiveItemID(db, matching: url) ?? stableItemID(from: url)
                let syncDraft = makeSyncDraft(id: itemID, result: result, now: now)
                try SavedItemSyncTable.upsert { syncDraft }.execute(db)
                try persistLocalContentAndCaches(db: db, itemID: itemID, result: result, now: now, uuid: uuid, updateLocalStatus: localStatus(for: result.processingState))
                try recordSavedItem(db, itemID: itemID)
                // Read back the just-written local row so the returned
                // SavedItem carries the correct processingState (.ready)
                // instead of defaulting to .queued from a nil local. Without
                // this, the library card stays on "Queued" until the
                // sidebar re-queries the DB.
                let local = try SavedItemContentLocalTable.find(itemID).fetchOne(db)
                return toDomain(from: syncDraft, local: local, inferredContent: result.plainText)
            }
            scheduleSync()
            return item
        }
    }

    static func _updateItemFromIngestion(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID, IngestionResult) async throws -> SavedItem? {
        { (id: UUID, result: IngestionResult) async throws -> SavedItem? in
            @Dependency(\.date.now)
            var now
            @Dependency(\.uuid)
            var uuid
            try await database.write { db in
                guard try SavedItemSyncTable.find(id).fetchOne(db) != nil else { return }
                try updateCapturedMetadata(db, id: id, result: result, now: now)
                try closeHeldSaves(
                    db,
                    matching: [normalizedURLKey(result.sourceURL), normalizedURLKey(result.canonicalURL)],
                    now: now
                )
                if result.processingError == nil {
                    try settleFailedSaves(db: db, itemID: id, now: now)
                }
                try persistLocalContentAndCaches(db: db, itemID: id, result: result, now: now, uuid: uuid, updateLocalStatus: localStatus(for: result.processingState))
            }
            scheduleSync()
            return try await database.read { db -> SavedItem? in
                guard let sync: SavedItemSyncTable = try SavedItemSyncTable.find(id).fetchOne(db) else { return nil }
                let local: SavedItemContentLocalTable? = try SavedItemContentLocalTable.find(id).fetchOne(db)
                return toDomain(sync: sync, local: local)
            }
        }
    }

    static func _hydrateItemContent(database: any DatabaseWriter) -> @Sendable (UUID, IngestionResult) async throws -> Void {
        { (id: UUID, result: IngestionResult) async throws in
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            @Dependency(\.uuid)
            var uuid
            try await database.write { db in
                guard try SavedItemSyncTable.find(id).fetchOne(db) != nil else { return }
                try persistLocalContentAndCaches(db: db, itemID: id, result: result, now: now, uuid: uuid, updateLocalStatus: localStatus(for: result.processingState))
            }
        }
    }

    static func _saveRenderFormat(database: any DatabaseWriter) -> @Sendable (UUID, RenderFormat) async throws -> Void {
        { (id: UUID, format: RenderFormat) async throws in
            try await database.write { db in
                try SavedItemContentLocalTable
                    .find(id)
                    .update { $0.renderFormat = format.rawValue }
                    .execute(db)
            }
        }
    }

    static func _updateLocalContentStatus(database: any DatabaseWriter) -> @Sendable (UUID, String, String?) async throws -> Void {
        { (id: UUID, status: String, message: String?) async throws in
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            try await database.write { db in
                guard let row = try SavedItemContentLocalTable.find(id).fetchOne(db) else { return }
                // An article whose capture has not landed stays known as one
                // while it is refreshed: its text is still all there is, and
                // the queued capture has to recognise it.
                if ProvisionalContentStatus.all.contains(row.localStatus), ["downloading", "failed"].contains(status) {
                    try setProvisionalCapture(
                        db,
                        id: id,
                        failureMessage: status == "failed"
                            ? ProvisionalContentStatus.failureMessage(message ?? "")
                            : nil,
                        now: now
                    )
                    return
                }
                try SavedItemContentLocalTable
                    .find(id)
                    .update {
                        $0.localStatus = status
                        // While it downloads, an incomplete article keeps
                        // what it is missing, in case the app quits first.
                        if status != "downloading" || message != nil {
                            $0.localError = #bind(message)
                        }
                        $0.updatedAt = now
                    }
                    .execute(db)
            }
        }
    }
}

// MARK: - Provisional articles

/// Local content statuses of an article whose text was saved ahead of its
/// full capture.
///
/// Capturing a page means rendering it, waiting for its images and archiving
/// it twice, behind whatever else the ingestion queue is doing. The text is
/// a single request away, so it is saved first and the article can be read
/// while the rest is fetched. These statuses mark such a row until the
/// capture replaces its content.
public enum ProvisionalContentStatus {
    /// The text is readable; the offline capture has not finished.
    public static let capturePending = "provisional"
    /// The text is readable; the offline capture failed.
    public static let captureFailed = "provisionalFailed"

    static let all = [capturePending, captureFailed]

    /// What the reader is told about an article that only has its text.
    public static func failureMessage(_ reason: String) -> String {
        "Only the text was saved; the offline copy could not be made. \(reason)"
            .trimmingCharacters(in: .whitespaces)
    }
}

extension StowerRepository {
    static func _createProvisionalItem(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (IngestionResult) async throws -> SavedItem? {
        { result in
            @Dependency(\.date.now)
            var now
            @Dependency(\.uuid)
            var uuid
            let item: SavedItem? = try await database.write { db in
                do {
                    _ = try queuedSaveDate(db)
                } catch is SaveCancelledError {
                    return nil
                }
                let url = result.canonicalURL ?? result.sourceURL
                // An article already in the library is left exactly as it
                // is: saving it again refreshes it through the capture, and
                // text fetched without rendering the page must never replace
                // a capture.
                guard try existingLiveItemID(db, matching: url) == nil,
                      try liveItemID(db, sourceURL: result.sourceURL) == nil
                else { return nil }

                let itemID = stableItemID(from: url)
                let syncDraft = makeSyncDraft(id: itemID, result: result, now: now)
                try SavedItemSyncTable.upsert { syncDraft }.execute(db)
                try persistLocalContentAndCaches(
                    db: db,
                    itemID: itemID,
                    result: result,
                    now: now,
                    uuid: uuid,
                    updateLocalStatus: ProvisionalContentStatus.capturePending
                )
                try recordSavedItem(db, itemID: itemID)
                let local = try SavedItemContentLocalTable.find(itemID).fetchOne(db)
                return toDomain(from: syncDraft, local: local, inferredContent: result.plainText)
            }
            if item != nil {
                scheduleSync()
            }
            return item
        }
    }

    static func _markProvisionalCapture(
        database: any DatabaseWriter
    ) -> @Sendable (String, String?) async throws -> Void {
        { sourceURL, failureMessage in
            @Dependency(\.date.now)
            var now
            // Most saves have no provisional row, and finding that out
            // should not cost a write lock on the shared database.
            let hasProvisionalItem = try await database.read { db in
                try provisionalItemID(db, sourceURL: sourceURL) != nil
            }
            guard hasProvisionalItem else { return }
            try await database.write { db in
                guard let id = try provisionalItemID(db, sourceURL: sourceURL) else { return }
                try setProvisionalCapture(db, id: id, failureMessage: failureMessage, now: now)
            }
        }
    }

    /// The article this capture finishes, if part of it is in the library
    /// already: its text saved ahead of the capture, or a row that arrived
    /// after the save was asked for and so came from the same request (an
    /// interrupted attempt, a Refresh made while the save was queued).
    ///
    /// An article that was there before the save is not one: saving a URL
    /// again starts it afresh.
    private static func unfinishedItemID(
        _ db: Database,
        result: IngestionResult,
        savedSince: Date?
    ) throws -> UUID? {
        let existingID = try existingLiveItemID(db, matching: result.canonicalURL ?? result.sourceURL)
        if let provisionalID = try provisionalItemID(db, sourceURL: result.sourceURL) {
            guard let existingID, existingID != provisionalID else { return provisionalID }
            try mergeProvisionalItem(db, id: provisionalID, into: existingID)
            return existingID
        }
        guard let savedSince,
              let id = try existingID ?? liveItemID(db, sourceURL: result.sourceURL),
              let createdAt = try SavedItemSyncTable.find(id).select(\.createdAt).fetchOne(db),
              createdAt >= savedSince
        else { return nil }
        return id
    }

    /// The live article saved from exactly this URL whose capture has not
    /// replaced its provisional text yet.
    static func provisionalItemID(_ db: Database, sourceURL: String?) throws -> UUID? {
        guard let sourceURL else { return nil }
        return try SavedItemSyncTable
            .where { $0.sourceURL.is(sourceURL) && $0.deletedAt.is(nil) }
            .join(SavedItemContentLocalTable.all) { $0.id.eq($1.itemID) }
            .where { $1.localStatus.in(ProvisionalContentStatus.all) }
            .select { items, _ in items.id }
            .fetchOne(db)
    }

    /// A live article saved from exactly this URL, if there is one.
    static func liveItemID(_ db: Database, sourceURL: String?) throws -> UUID? {
        guard let sourceURL else { return nil }
        return try SavedItemSyncTable
            .where { $0.sourceURL.is(sourceURL) && $0.deletedAt.is(nil) }
            .select(\.id)
            .fetchOne(db)
    }

    /// Rewrites the columns a capture produces and leaves the rest (read
    /// state, star, reading position, creation date) alone.
    static func updateCapturedMetadata(_ db: Database, id: UUID, result: IngestionResult, now: Date) throws {
        try SavedItemSyncTable
            .find(id)
            .update {
                $0.title = String(result.title.prefix(500))
                $0.sourceURL = #bind(result.sourceURL)
                $0.canonicalURL = #bind(result.canonicalURL)
                $0.excerpt = #bind(result.excerpt.map { String($0.prefix(500)) })
                $0.heroImageURL = #bind(result.heroImageURL)
                $0.author = #bind(result.author.map { String($0.prefix(200)) })
                $0.publishedAt = #bind(result.publishedAt)
                $0.siteName = #bind(result.siteName.map { String($0.prefix(200)) })
                $0.readingTimeMinutes = #bind(result.readingTimeMinutes)
                $0.hasRichMedia = result.hasRichMedia
                $0.updatedAt = now
            }
            .execute(db)
    }
}

extension StowerRepository {
    /// The ID of a live item whose URL normalizes to the same key as `url`,
    /// preferring the deterministic ID when several rows match.
    static func existingLiveItemID(_ db: Database, matching url: String?) throws -> UUID? {
        guard let key = normalizedURLKey(url) else { return nil }
        let stableID = stableItemID(from: url)
        // Runs inside every ingest write.
        //
        // Fast path: an item saved from this URL before has the URL's
        // deterministic ID, so one primary-key lookup settles the common
        // re-save without looking at any other row.
        let stable = try SavedItemSyncTable
            .where { $0.id.eq(stableID) && $0.deletedAt.is(nil) }
            .select { ($0.canonicalURL, $0.sourceURL) }
            .fetchOne(db)
        if let stable, normalizedURLKey(stable.0 ?? stable.1) == key {
            return stableID
        }

        // Otherwise look for a row saved under a different ID (an older
        // build, or a URL that normalizes to the same key). Normalization is
        // done in Swift, so SQL narrows to rows that could match and only
        // those come off disk.
        //
        // The narrowing has to be a superset. For a plain ASCII host, a row
        // that normalizes to the same key spells the host the same way
        // apart from letter case — which LIKE ignores for ASCII — or
        // percent-encodes part of it, so every row containing a `%` stays in
        // as well. A host with anything else in it (an internationalized
        // name) is not narrowed at all.
        var live = SavedItemSyncTable.where { $0.deletedAt.is(nil) }
        if let host = URLComponents(string: key)?.host,
           !host.isEmpty,
           host.utf8.allSatisfy({ $0 < 0x80 }) {
            let hostPattern = "%" + LibraryQueries.escapeLikePattern(host) + "%"
            let percentPattern = "%\\%%"
            live = live.where {
                ($0.canonicalURL ?? "").like(hostPattern, escape: "\\")
                    || ($0.sourceURL ?? "").like(hostPattern, escape: "\\")
                    || ($0.canonicalURL ?? "").like(percentPattern, escape: "\\")
                    || ($0.sourceURL ?? "").like(percentPattern, escape: "\\")
            }
        }
        let candidates = try live
            .select {
                LiveItemURLRow.Columns(
                    id: $0.id,
                    canonicalURL: $0.canonicalURL,
                    sourceURL: $0.sourceURL,
                    createdAt: $0.createdAt
                )
            }
            .fetchAll(db)
            .filter { normalizedURLKey($0.canonicalURL ?? $0.sourceURL) == key }
        if candidates.contains(where: { $0.id == stableID }) {
            return stableID
        }
        return candidates.max { $0.createdAt < $1.createdAt }?.id
    }
}

/// The columns `existingLiveItemID` matches on.
@Selection
struct LiveItemURLRow {
    var id: UUID
    var canonicalURL: String?
    var sourceURL: String?
    var createdAt: Date
}
