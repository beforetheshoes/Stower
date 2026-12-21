import Dependencies
import Foundation
import SQLiteData

// MARK: - Filter-aware reads + list-bucket mutations

extension StowerRepository {
    // MARK: Filtered fetch

    static func _fetchLibraryFiltered(
        database: any DatabaseWriter
    ) -> @Sendable (LibraryFilter) async throws -> [SavedItem] {
        { (filter: LibraryFilter) async throws -> [SavedItem] in
            try await database.read { db -> [SavedItem] in
                try LibraryQueries.fetchItems(db, filter: filter, query: "", oldestFirst: false)
            }
        }
    }

    // MARK: Mutations

    static func _setReadStatus(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID, Bool) async throws -> Void {
        { (id: UUID, isRead: Bool) async throws in
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            try await database.write { db in
                try SavedItemSyncTable
                    .find(id)
                    .update {
                        $0.isRead = #bind(isRead)
                        $0.updatedAt = #bind(now)
                    }
                    .execute(db)
            }
            scheduleSync()
        }
    }

    static func _setStarred(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID, Bool) async throws -> Void {
        { (id: UUID, isStarred: Bool) async throws in
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            try await database.write { db in
                try SavedItemSyncTable
                    .find(id)
                    .update {
                        $0.isStarred = #bind(isStarred)
                        $0.updatedAt = #bind(now)
                    }
                    .execute(db)
            }
            scheduleSync()
        }
    }

    static func _softDeleteItem(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID) async throws -> Void {
        { (id: UUID) async throws in
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            try await database.write { db in
                try closeUnfinishedSaves(db, itemID: id, now: now)
                try SavedItemSyncTable
                    .find(id)
                    .update {
                        $0.deletedAt = #bind(Date?.some(now))
                        $0.updatedAt = #bind(now)
                    }
                    .execute(db)
            }
            scheduleSync()
        }
    }

    static func _restoreFromTrash(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID) async throws -> Void {
        { (id: UUID) async throws in
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            try await database.write { db in
                try SavedItemSyncTable
                    .find(id)
                    .update {
                        $0.deletedAt = #bind(nil)
                        $0.updatedAt = #bind(now)
                    }
                    .execute(db)
            }
            scheduleSync()
        }
    }

    static func _permanentlyDelete(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID) async throws -> Void {
        { (id: UUID) async throws in
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            try await database.write { db in
                try closeUnfinishedSaves(db, itemID: id, now: now)
                try deleteItemRows(db, ids: [id])
            }
            scheduleSync()
        }
    }

    /// Deletes trash items older than the 30-day retention window.
    /// Returns the IDs that were purged so callers can clean up on-disk assets.
    static func _purgeOldTrash(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable () async throws -> [UUID] {
        {
            @Dependency(\.date.now)
            var now
            let cutoff = now.addingTimeInterval(-30 * 24 * 3600)
            let purged: [UUID] = try await database.write { db -> [UUID] in
                // Do the filter in-memory — expressing `"deletedAt" < cutoff`
                // in StructuredQueries is fussy because deletedAt is Date?.
                // The trash bucket is small so the overhead is negligible.
                let trashed: [SavedItemSyncTable] = try SavedItemSyncTable
                    .where { $0.deletedAt.isNot(nil) }
                    .fetchAll(db)
                let expired = trashed.filter { ($0.deletedAt ?? .distantFuture) < cutoff }
                let ids = expired.map(\.id)
                if !ids.isEmpty {
                    try deleteItemRows(db, ids: ids)
                }
                return ids
            }
            if !purged.isEmpty {
                scheduleSync()
            }
            return purged
        }
    }

    // MARK: List counts

    static func _fetchListCounts(
        database: any DatabaseWriter
    ) -> @Sendable () async throws -> LibraryListCounts {
        {
            try await database.read { db -> LibraryListCounts in
                try LibraryQueries.fetchListCounts(db)
            }
        }
    }
}
