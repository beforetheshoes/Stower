import Foundation
import SQLiteData

extension StowerDatabase {
    /// Queues the rows iCloud does not have to be sent again, and returns
    /// their ids by table.
    ///
    /// SQLiteData notes a record as the last one the server had when it
    /// builds the request, before iCloud answers. When iCloud turns the
    /// record down for good, as it did while its production schema lacked the
    /// saved-page types, the note stays and nothing sends that row again.
    /// Only a record iCloud saved has a change tag, which tells them apart.
    ///
    /// Call this once the sync engine is running: a change made before that
    /// is not reliably queued.
    @discardableResult
    static func resendRecordsMissingFromICloud(in database: any DatabaseWriter) async throws -> [String: Set<UUID>] {
        let missing = try await database.read { db in
            var savedByICloud = [String: [UUID: Bool]]()
            // A row with no record yet is still in the engine's own queue.
            for (key, type, record) in try SyncMetadata
                .select({ ($0.recordPrimaryKey, $0.recordType, $0.lastKnownServerRecord) })
                .fetchAll(db) {
                guard let id = UUID(uuidString: key) else { continue }
                savedByICloud[type, default: [:]][id] = record.map { $0.recordChangeTag != nil } ?? true
            }
            var missing = [String: Set<UUID>]()
            func collect<T: PrimaryKeyedTable<UUID>>(_ rows: Where<T>) throws {
                let noted = savedByICloud[T.tableName] ?? [:]
                let ids = try rows.select(\.primaryKey).fetchAll(db).filter { noted[$0] != true }
                if !ids.isEmpty { missing[T.tableName] = Set(ids) }
            }
            try collect(SavedItemSyncTable.where { _ in true })
            try collect(TagSyncTable.where { _ in true })
            try collect(ItemTagSyncTable.where { _ in true })
            try collect(SavedPDFContentSyncTable.where { _ in true })
            try collect(SavedTextContentSyncTable.where { _ in true })
            try collect(SavedWebsiteArchiveSyncTable.where { _ in true })
            try collect(SavedAssetManifestSyncTable.where { _ in true })
            // Captures still held in chunks are left out, and so are their
            // chunks: moving the bytes to the asset store changes the row,
            // which sends it. Sent now, the bytes would be uploaded twice.
            try collect(SavedArticleCaptureSyncTable.where { $0.chunkCount.eq(0) })
            return missing
        }
        guard !missing.isEmpty else { return [:] }

        try await database.write { db in
            for (table, ids) in missing {
                // Changes nothing in the row, but the engine's triggers see
                // an update and queue the record.
                let list = ids.map { "\(bind: $0)" as QueryFragment }.joined(separator: ", ")
                try #sql("UPDATE \(quote: table) SET \"id\" = \"id\" WHERE \"id\" IN (\(list))").execute(db)
            }
        }
        return missing
    }
}
