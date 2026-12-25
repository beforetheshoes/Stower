import Dependencies
import Foundation
import SQLiteData

extension StowerRepository {
    /// Refreshing an article marks it as downloading until the new copy is
    /// saved. When the app quits first, nothing takes that mark back: a
    /// refresh is not a queued job, so the queue does not recover it.
    ///
    /// The saved copy was never touched, so the article returns to what it
    /// was. One that a queued job is still going to finish is left to the
    /// queue, and one marked since `launch` is being refreshed now.
    static func _settleInterruptedRefreshes(database: any DatabaseWriter) -> @Sendable (Date) async throws -> Int {
        { launch in
            @Dependency(\.date.now)
            var now
            // Nothing to settle is the usual case, and needs no write lock.
            let waiting = try await database.read { db in try interruptedRefreshes(db, before: launch) }
            guard !waiting.isEmpty else { return 0 }
            return try await database.write { [now] db in
                let ids = try interruptedRefreshes(db, before: launch)
                for id in ids {
                    try settleRefresh(db, id: id, now: now)
                }
                return ids.count
            }
        }
    }

    private static func interruptedRefreshes(_ db: Database, before launch: Date) throws -> [UUID] {
        let marked: [UUID] = try SavedItemContentLocalTable
            .where { $0.localStatus.in(["downloading", ProvisionalContentStatus.capturePending]) }
            .where { $0.updatedAt < launch }
            .select(\.itemID)
            .fetchAll(db)
        guard !marked.isEmpty else { return [] }

        let jobs: [(String, String)] = try IngestionJobLocalTable
            .where { $0.processedAt.is(nil) && $0.status.neq(IngestionJob.Status.failed.rawValue) }
            .select { ($0.kind, $0.payload) }
            .fetchAll(db)
        let queuedURLs = Set(
            jobs
                .filter { kind, _ in kind == IngestionJob.Kind.url.rawValue }
                .compactMap { _, payload in normalizedURLKey(savedURL(fromPayload: payload)) }
        )
        return try marked.filter { id in
            guard !jobs.contains(where: { _, payload in payload.contains(id.uuidString) }) else { return false }
            let item = try SavedItemSyncTable.find(id).select { ($0.sourceURL, $0.canonicalURL) }.fetchOne(db)
            return queuedURLs.isDisjoint(with: [item?.0, item?.1].compactMap(normalizedURLKey))
        }
    }

    private static func settleRefresh(_ db: Database, id: UUID, now: Date) throws {
        guard let row = try SavedItemContentLocalTable.find(id).fetchOne(db) else { return }
        guard row.localStatus != ProvisionalContentStatus.capturePending else {
            let message = ProvisionalContentStatus.failureMessage("The refresh was interrupted.")
            try setProvisionalCapture(db, id: id, failureMessage: message, now: now)
            return
        }
        let isOffloaded = try ItemStorageLocalTable.find(id).fetchOne(db)?.offloadedAt != nil
        let hasContent = row.captureID != nil || !row.documentJSON.isEmpty || !row.plainText.isEmpty
        let status = if isOffloaded || !hasContent {
            "notDownloaded"
        } else {
            row.localError == nil ? "available" : "partial"
        }
        try SavedItemContentLocalTable
            .find(id)
            .update {
                $0.localStatus = status
                $0.updatedAt = now
            }
            .execute(db)
    }
}
