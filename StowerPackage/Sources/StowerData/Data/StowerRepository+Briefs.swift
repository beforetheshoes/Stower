import Dependencies
import Foundation
import SQLiteData

/// Briefs are kept with the prompt version and the hash of the text they were
/// made from, as summaries are, so an old one is never shown for new text.
extension StowerRepository {
    /// How often the same text is tried before it is left without a brief.
    static let maximumBriefAttempts = 3

    static func _loadBriefSource(database: any DatabaseWriter) -> @Sendable (UUID) async throws -> BriefSource? {
        { id in
            let found = try await database.read { db -> (item: SavedItemSyncTable, content: BriefContent)? in
                guard let item = try SavedItemSyncTable.find(id).fetchOne(db),
                      let content = try SavedItemContentLocalTable
                          .where({ $0.itemID.eq(id) })
                          .select({
                              BriefContent.Columns(
                                  plainText: $0.plainText,
                                  documentJSON: $0.documentJSON,
                                  updatedAt: $0.updatedAt
                              )
                          })
                          .fetchOne(db)
                else { return nil }
                return (item, content)
            }
            guard let (item, content) = found else { return nil }
            var document = try? JSONDecoder().decode(ReaderDocument.self, from: Data(content.documentJSON.utf8))
            if let blocks = document?.blocks { document?.blocks = sanitizeLoadedBlocks(blocks) }
            return BriefSource(
                itemID: id,
                title: item.title,
                author: item.author,
                siteName: item.siteName,
                document: document,
                plainText: content.plainText,
                contentHash: sha256Hex(content.plainText),
                contentUpdatedAt: content.updatedAt
            )
        }
    }

    static func _loadBrief(database: any DatabaseWriter) -> @Sendable (UUID, Int) async throws -> SavedBrief? {
        { id, promptVersion in
            try await database.read { db in
                guard let row = try ArticleBriefLocalTable.find(id).fetchOne(db),
                      row.promptVersion == promptVersion,
                      !row.point.isEmpty,
                      let plainText = try SavedItemContentLocalTable
                          .where({ $0.itemID.eq(id) })
                          .select(\.plainText)
                          .fetchOne(db),
                      row.contentHash == sha256Hex(plainText)
                else { return nil }
                return SavedBrief(
                    brief: ArticleBrief(
                        point: row.point,
                        takeaways: row.takeaways,
                        kind: row.kind.flatMap(ArticleBrief.Kind.init(rawValue:))
                    ),
                    generatedAt: row.updatedAt
                )
            }
        }
    }

    static func _saveBrief(
        database: any DatabaseWriter
    ) -> @Sendable (BriefSource, Int, ArticleBrief) async throws -> Void {
        { source, promptVersion, brief in
            @Dependency(\.date.now)
            var now
            try await database.write { db in
                // The article may have been deleted while the model was busy.
                guard try SavedItemSyncTable.find(source.itemID).fetchOne(db) != nil else { return }
                try ArticleBriefLocalTable
                    .upsert {
                        ArticleBriefLocalTable.Draft(
                            itemID: source.itemID,
                            promptVersion: promptVersion,
                            contentHash: source.contentHash,
                            contentUpdatedAt: source.contentUpdatedAt,
                            kind: brief.kind?.rawValue,
                            point: brief.point,
                            takeaways: brief.takeaways,
                            failedAttempts: 0,
                            updatedAt: now
                        )
                    }
                    .execute(db)
            }
        }
    }

    static func _saveBriefFailure(
        database: any DatabaseWriter
    ) -> @Sendable (BriefSource, Int, Bool) async throws -> Void {
        { source, promptVersion, isFinal in
            @Dependency(\.date.now)
            var now
            try await database.write { db in
                guard try SavedItemSyncTable.find(source.itemID).fetchOne(db) != nil else { return }
                let row = try ArticleBriefLocalTable.find(source.itemID).fetchOne(db)
                let isSameArticle = row?.contentHash == source.contentHash && row?.promptVersion == promptVersion
                // One made in the reader meanwhile is better than none.
                if isSameArticle, row?.point.isEmpty == false {
                    return
                }
                let earlier = isSameArticle ? row?.failedAttempts ?? 0 : 0
                try ArticleBriefLocalTable
                    .upsert {
                        ArticleBriefLocalTable.Draft(
                            itemID: source.itemID,
                            promptVersion: promptVersion,
                            contentHash: source.contentHash,
                            contentUpdatedAt: source.contentUpdatedAt,
                            kind: nil,
                            point: "",
                            takeaways: [],
                            failedAttempts: isFinal ? maximumBriefAttempts : earlier + 1,
                            updatedAt: now
                        )
                    }
                    .execute(db)
            }
        }
    }

    // MARK: The queue

    /// Unread articles without a brief for their present text, newest first.
    /// Compares when the text was written and never reads it: see
    /// `keepUnchangedBrief`.
    static func briefCandidates(
        promptVersion: Int,
        excluding tried: [UUID]
    ) -> some SelectStatement<UUID, SavedItemSyncTable, ()> {
        SavedItemSyncTable
            .where {
                $0.deletedAt.is(nil) && !$0.isRead && !$0.id.in(tried)
                    && !($0.canonicalURL ?? "").like("\(SavedItem.importedBookURLPrefix)%")
            }
            .where {
                $0.id.in(
                    // Answered by the index on status alone. Going article by
                    // article would read through each one's text.
                    SavedItemContentLocalTable
                        .where { contents in
                            contents.localStatus.in(briefableStatuses)
                                && !ArticleBriefLocalTable
                                    .where {
                                        $0.itemID.eq(contents.itemID)
                                            && $0.promptVersion.eq(promptVersion)
                                            && $0.contentUpdatedAt.eq(contents.updatedAt)
                                            && ($0.point.neq("") || $0.failedAttempts >= maximumBriefAttempts)
                                    }
                                    .exists()
                        }
                        .select(\.itemID)
                )
            }
            .order { $0.createdAt.desc() }
            .limit(1)
            .select(\.id)
    }

    /// The text is all there, whether or not the offline copy was made.
    private static let briefableStatuses = [
        "available",
        "partial",
        ProvisionalContentStatus.captureFailed,
    ]

    static func _nextBriefCandidate(
        database: any DatabaseWriter
    ) -> @Sendable (Int, [UUID]) async throws -> UUID? {
        { promptVersion, tried in
            try await database.read { db in
                try briefCandidates(promptVersion: promptVersion, excluding: tried).fetchOne(db)
            }
        }
    }

    /// Accepts a row made from the same text that has since been written
    /// again. True when there is nothing more to do for the article.
    static func _keepUnchangedBrief(
        database: any DatabaseWriter
    ) -> @Sendable (UUID, Int) async throws -> Bool {
        { id, promptVersion in
            let current = try await database.read { db -> (contentHash: String, updatedAt: Date)? in
                guard let row = try ArticleBriefLocalTable.find(id).fetchOne(db),
                      row.promptVersion == promptVersion,
                      !row.point.isEmpty || row.failedAttempts >= maximumBriefAttempts,
                      let (plainText, updatedAt) = try SavedItemContentLocalTable
                          .where({ $0.itemID.eq(id) })
                          .select({ ($0.plainText, $0.updatedAt) })
                          .fetchOne(db),
                      row.contentHash == sha256Hex(plainText)
                else { return nil }
                return (row.contentHash, updatedAt)
            }
            guard let current else { return false }
            try await database.write { db in
                try ArticleBriefLocalTable
                    .where { $0.itemID.eq(id) && $0.contentHash.eq(current.contentHash) }
                    .update { $0.contentUpdatedAt = #bind(current.updatedAt) }
                    .execute(db)
            }
            return true
        }
    }
}

@Selection
private struct BriefContent: Sendable {
    let plainText: String
    let documentJSON: String
    let updatedAt: Date
}
