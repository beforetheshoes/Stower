import Dependencies
import Foundation
import SQLiteData

/// Saves held back because the site wants to check that a person is asking.
///
/// Trying one again by itself can only meet the same check, so it is neither
/// retried nor reported as failed. It stays listed, link and all, until the
/// user passes the check or removes it.
extension StowerRepository {
    static func _holdIngestionJobForVerification(
        database: any DatabaseWriter
    ) -> @Sendable (UUID) async throws -> Void {
        { id in
            try await database.write { db in
                // Closed while it ran, because its article was deleted.
                guard let row = try IngestionJobLocalTable.find(id).fetchOne(db),
                      row.status != IngestionJob.Status.completed.rawValue
                else { return }
                try IngestionJobLocalTable
                    .find(id)
                    .update {
                        $0.status = IngestionJob.Status.needsVerification.rawValue
                        $0.claimedAt = nil as Date?
                        $0.lastError = nil as String?
                    }
                    .execute(db)
            }
        }
    }

    static func _dismissIngestionJob(
        database: any DatabaseWriter
    ) -> @Sendable (UUID, Date) async throws -> Void {
        { id, now in
            try await database.write { db in
                try IngestionJobLocalTable
                    .find(id)
                    .update {
                        $0.status = IngestionJob.Status.dismissed.rawValue
                        $0.claimedAt = nil as Date?
                        $0.processedAt = #bind(now as Date?)
                    }
                    .execute(db)
            }
        }
    }

    /// Closes the held saves of a page that has now been saved, or is being
    /// saved again, so its link is not listed beside the article. Returns the
    /// tags they asked for.
    @discardableResult
    static func closeHeldSaves(_ db: Database, matching keys: [String?], now: Date) throws -> [String] {
        let keys = Set(keys.compactMap(\.self))
        guard !keys.isEmpty else { return [] }
        let held: [(UUID, String, [String])] = try IngestionJobLocalTable
            .where { $0.status.eq(IngestionJob.Status.needsVerification.rawValue) }
            .select { ($0.id, $0.payload, $0.tags) }
            .fetchAll(db)
        let closed = held.filter { _, payload, _ in
            normalizedURLKey(savedURL(fromPayload: payload)).map(keys.contains) ?? false
        }
        guard !closed.isEmpty else { return [] }
        let matching: [UUID] = closed.map(\.0)
        try IngestionJobLocalTable
            .where { $0.id.in(matching) }
            .update {
                $0.status = IngestionJob.Status.completed.rawValue
                $0.claimedAt = nil as Date?
                $0.processedAt = #bind(now as Date?)
            }
            .execute(db)
        return closed.reduce(into: []) { tags, save in tags = merging(save.2, into: tags) }
    }
}
