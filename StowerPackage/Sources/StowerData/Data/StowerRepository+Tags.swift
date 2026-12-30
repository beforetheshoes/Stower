import Dependencies
import Foundation
import SQLiteData

extension StowerRepository {
    // MARK: Fetch

    static func _fetchTags(
        database: any DatabaseWriter
    ) -> @Sendable () async throws -> [Tag] {
        {
            try await database.read { db -> [Tag] in
                let rows: [TagSyncTable] = try TagSyncTable
                    .order { $0.name }
                    .fetchAll(db)
                return rows.map(toDomain(tag:))
            }
        }
    }

    static func _fetchTagIDs(
        database: any DatabaseWriter
    ) -> @Sendable (UUID) async throws -> [UUID] {
        { (itemID: UUID) async throws -> [UUID] in
            try await database.read { db -> [UUID] in
                let junction: [ItemTagSyncTable] = try ItemTagSyncTable
                    .where { $0.itemID.eq(itemID) }
                    .fetchAll(db)
                return junction.map(\.tagID)
            }
        }
    }

    static func _fetchTagIDsByItem(
        database: any DatabaseWriter
    ) -> @Sendable ([UUID]) async throws -> [UUID: [UUID]] {
        { (itemIDs: [UUID]) async throws -> [UUID: [UUID]] in
            guard !itemIDs.isEmpty else { return [:] }
            return try await database.read { db -> [UUID: [UUID]] in
                let junctions: [ItemTagSyncTable] = try ItemTagSyncTable
                    .where { $0.itemID.in(itemIDs) }
                    .fetchAll(db)
                let result: [UUID: [UUID]] = junctions.reduce(into: [:]) { dict, row in
                    dict[row.itemID, default: []].append(row.tagID)
                }
                return result
            }
        }
    }

    // MARK: Mutations

    static func _reconcileOrphanedTagAssignments(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable () async throws -> Int {
        {
            // Find orphans in a read, ids only. This runs at startup and
            // after every CloudKit sync, and there is almost never anything
            // to remove — the old version took the write lock and loaded
            // every item row in full each time.
            let orphans: [UUID] = try await database.read { db in
                try ItemTagSyncTable
                    .where {
                        !$0.itemID.in(SavedItemSyncTable.select(\.id))
                            || !$0.tagID.in(TagSyncTable.select(\.id))
                    }
                    .select(\.id)
                    .fetchAll(db)
            }
            guard !orphans.isEmpty else { return 0 }

            let removed = try await database.write { db in
                // The orphan test is repeated so an assignment whose item or
                // tag arrived since the read is left alone.
                try ItemTagSyncTable
                    .where { $0.id.in(orphans) }
                    .where {
                        !$0.itemID.in(SavedItemSyncTable.select(\.id))
                            || !$0.tagID.in(TagSyncTable.select(\.id))
                    }
                    .delete()
                    .execute(db)
                return orphans.count
            }
            if removed > 0 { scheduleSync() }
            return removed
        }
    }

    /// Creates a tag, returning the existing row if a case-insensitive name
    /// match is already present (idempotent).
    static func _createTag(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (String, String?) async throws -> Tag {
        { (rawName: String, colorHex: String?) async throws -> Tag in
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            @Dependency(\.uuid)
            var uuid
            let tag: Tag = try await database.write { db -> Tag in
                try findOrCreateTag(db, name: trimmed, colorHex: colorHex, now: now, uuid: uuid)
            }
            scheduleSync()
            return tag
        }
    }

    static func findOrCreateTag(
        _ db: Database,
        name: String,
        colorHex: String?,
        now: Date,
        uuid: UUIDGenerator
    ) throws -> Tag {
        // Check for case-insensitive existing name.
        let existing: [TagSyncTable] = try TagSyncTable.all.fetchAll(db)
        if let hit = existing.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return toDomain(tag: hit)
        }
        let id = uuid()
        let draft = TagSyncTable.Draft(
            id: id,
            name: name,
            colorHex: colorHex,
            createdAt: now,
            updatedAt: now
        )
        try TagSyncTable.insert { draft }.execute(db)
        return Tag(
            name: name,
            id: id,
            colorHex: colorHex,
            createdAt: now,
            updatedAt: now
        )
    }

    static func _renameTag(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID, String) async throws -> Void {
        { (id: UUID, newName: String) async throws in
            let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            try await database.write { db in
                try TagSyncTable
                    .find(id)
                    .update {
                        $0.name = #bind(trimmed)
                        $0.updatedAt = #bind(now)
                    }
                    .execute(db)
            }
            scheduleSync()
        }
    }

    static func _deleteTag(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID) async throws -> Void {
        { (id: UUID) async throws in
            try await database.write { db in
                try ItemTagSyncTable.where { $0.tagID.eq(id) }.delete().execute(db)
                try TagSyncTable.find(id).delete().execute(db)
            }
            scheduleSync()
        }
    }

    static func _addTag(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID, UUID) async throws -> Void {
        { (itemID: UUID, tagID: UUID) async throws in
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            @Dependency(\.uuid)
            var uuid
            try await database.write { db in
                try assignTag(db, tagID: tagID, to: itemID, now: now, uuid: uuid)
            }
            scheduleSync()
        }
    }

    static func assignTag(_ db: Database, tagID: UUID, to itemID: UUID, now: Date, uuid: UUIDGenerator) throws {
        // Dedupe: the unique index would reject a duplicate, but we
        // pre-check so the caller sees a clean no-op on double-add.
        let existing: [ItemTagSyncTable] = try ItemTagSyncTable
            .where { $0.itemID.eq(itemID) && $0.tagID.eq(tagID) }
            .fetchAll(db)
        guard existing.isEmpty else { return }
        let draft = ItemTagSyncTable.Draft(
            id: uuid(),
            itemID: itemID,
            tagID: tagID,
            createdAt: now
        )
        try ItemTagSyncTable.insert { draft }.execute(db)
    }

    static func _removeTag(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID, UUID) async throws -> Void {
        { (itemID: UUID, tagID: UUID) async throws in
            try await database.write { db in
                try ItemTagSyncTable
                    .where { $0.itemID.eq(itemID) && $0.tagID.eq(tagID) }
                    .delete()
                    .execute(db)
            }
            scheduleSync()
        }
    }
}
