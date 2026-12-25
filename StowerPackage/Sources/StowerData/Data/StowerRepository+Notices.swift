import Dependencies
import Foundation
import SQLiteData

extension StowerRepository {
    static func _dismissedNotice(database: any DatabaseWriter) -> @Sendable (UUID) async throws -> String? {
        { id in
            try await database.read { db in
                try DismissedNoticeLocalTable.find(id).select(\.message).fetchOne(db)
            }
        }
    }

    static func _dismissNotice(database: any DatabaseWriter) -> @Sendable (UUID, String) async throws -> Void {
        { id, message in
            @Dependency(\.date.now)
            var now
            try await database.write { db in
                // The article may have been deleted while it was open.
                guard try SavedItemSyncTable.find(id).fetchOne(db) != nil else { return }
                try DismissedNoticeLocalTable
                    .upsert { DismissedNoticeLocalTable.Draft(itemID: id, message: message, dismissedAt: now) }
                    .execute(db)
            }
        }
    }
}
