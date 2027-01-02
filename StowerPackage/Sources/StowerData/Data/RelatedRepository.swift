import Foundation
import SQLiteData

/// Which of the library's articles go together. Worked out on this device
/// when an article is filed, so that showing them is only a lookup.
public struct RelatedRepository: Sendable {
    /// The newest article that has not been filed, read or not, leaving out
    /// the ones given.
    public var nextUnfiled: @Sendable (_ version: Int, _ tried: [UUID]) async throws -> TopicSource?
    /// Files articles and links each with the ones it is related to.
    public var file: @Sendable (_ filed: [UUID: ArticleTopics], _ version: Int) async throws -> Void
    /// The articles most like this one, best first.
    public var articles: @Sendable (_ itemID: UUID, _ limit: Int) async throws -> [RelatedArticle]
    /// Chooses the day's shelf of older saves, unless it has been chosen.
    public var prepareShelf: @Sendable (_ day: LibraryShelfDay) async throws -> Void
    /// Takes an article off the shelf for good, on this device.
    public var dismissFromShelf: @Sendable (_ itemID: UUID) async throws -> Void
}

extension RelatedRepository {
    static let none = Self(
        nextUnfiled: { _, _ in nil },
        file: { _, _ in },
        articles: { _, _ in [] },
        prepareShelf: { _ in },
        dismissFromShelf: { _ in }
    )

    static func live(database: any DatabaseWriter) -> Self {
        Self(
            nextUnfiled: { version, tried in
                try await database.read { db in
                    guard let id = try unfiled(version: version, excluding: tried).fetchOne(db) else { return nil }
                    return try topicSource(id, db)
                }
            },
            file: { filed, version in
                try await file(filed, version: version, in: database)
            },
            articles: { itemID, limit in
                try await database.read { db in try related(to: itemID, limit: limit, db) }
            },
            prepareShelf: { day in
                try await prepareShelf(day, in: database)
            },
            dismissFromShelf: { itemID in
                try await database.write { db in
                    try LibraryShelfLocalTable
                        .insert {
                            LibraryShelfLocalTable(itemID: itemID, shownOn: "", position: 0, isDismissed: true)
                        } onConflict: {
                            $0.itemID
                        } doUpdate: { row, _ in
                            row.isDismissed = true
                        }
                        .execute(db)
                }
            }
        )
    }

    // MARK: Filing

    /// Articles with their text here and no topics yet, newest first. Like
    /// `briefCandidates`, it never reads the text to find one.
    static func unfiled(
        version: Int,
        excluding tried: [UUID]
    ) -> some SelectStatement<UUID, SavedItemSyncTable, ()> {
        SavedItemSyncTable
            .where {
                $0.deletedAt.is(nil) && !$0.id.in(tried)
                    && !($0.canonicalURL ?? "").like("\(SavedItem.importedBookURLPrefix)%")
                    && !$0.id.in(
                        ArticleTopicsLocalTable.where { $0.version.eq(version) }.select(\.itemID)
                    )
                    && $0.id.in(
                        SavedItemContentLocalTable
                            .where { $0.localStatus.in(StowerRepository.briefableStatuses) }
                            .select(\.itemID)
                    )
            }
            .order { $0.createdAt.desc() }
            .limit(1)
            .select(\.id)
    }

    /// Enough of an article to tell what it is about.
    private static let openingLength = 1000

    private static func topicSource(_ id: UUID, _ db: Database) throws -> TopicSource? {
        guard let title = try SavedItemSyncTable.find(id).select(\.title).fetchOne(db) else { return nil }
        if let brief = try ArticleBriefLocalTable.find(id).fetchOne(db), !brief.point.isEmpty {
            return TopicSource(
                itemID: id,
                title: title,
                text: ([brief.point] + brief.takeaways).joined(separator: "\n")
            )
        }
        let opening = try SavedItemContentLocalTable
            .where { $0.itemID.eq(id) }
            .select { $0.plainText.substr(1, openingLength) }
            .fetchOne(db)
        return TopicSource(itemID: id, title: title, text: opening ?? "")
    }

    private static func file(
        _ filed: [UUID: ArticleTopics],
        version: Int,
        in database: any DatabaseWriter
    ) async throws {
        @Dependency(\.date.now)
        var now
        var known = try await database.read { db in
            try ArticleTopicsLocalTable
                .where { $0.version.eq(version) && !$0.itemID.in(Array(filed.keys)) }
                .fetchAll(db)
        }
        .map { ($0.itemID, $0.articleTopics) }

        var pairs = [RelatedArticleLocalTable]()
        for (itemID, topics) in filed {
            for (otherID, other) in known where topics.isRelated(to: other) {
                let likeness = Double(topics.likeness(to: other))
                pairs.append(RelatedArticleLocalTable(itemID: itemID, relatedID: otherID, likeness: likeness))
                pairs.append(RelatedArticleLocalTable(itemID: otherID, relatedID: itemID, likeness: likeness))
            }
            known.append((itemID, topics))
        }
        try Task.checkCancellation()
        try await database.write { [pairs] db in
            let ids = Array(filed.keys)
            // An article that was deleted in the meantime has no row to refer to.
            let present = Set(try SavedItemSyncTable.select(\.id).fetchAll(db))
            try RelatedArticleLocalTable
                .where { $0.itemID.in(ids) || $0.relatedID.in(ids) }
                .delete()
                .execute(db)
            for (itemID, topics) in filed where present.contains(itemID) {
                try ArticleTopicsLocalTable
                    .upsert { ArticleTopicsLocalTable(itemID: itemID, version: version, topics, updatedAt: now) }
                    .execute(db)
            }
            for pair in pairs where present.contains(pair.itemID) && present.contains(pair.relatedID) {
                try RelatedArticleLocalTable.insert { pair }.execute(db)
            }
        }
    }

    // MARK: Reading

    private static func related(to itemID: UUID, limit: Int, _ db: Database) throws -> [RelatedArticle] {
        try RelatedArticleLocalTable
            .where { $0.itemID.eq(itemID) }
            .join(SavedItemSyncTable.where { $0.deletedAt.is(nil) }) { $0.relatedID.eq($1.id) }
            .leftJoin(ArticleBriefLocalTable.all) { $1.id.eq($2.itemID) }
            .order { related, _, _ in related.likeness.desc() }
            .limit(limit)
            .select { _, items, briefs in (items.id, items.title, items.siteName, briefs.point) }
            .fetchAll(db)
            .map { id, title, siteName, point in
                RelatedArticle(
                    id: id,
                    title: title,
                    siteName: siteName,
                    point: point.flatMap { $0.isEmpty ? nil : $0 }
                )
            }
    }
}

extension ArticleTopicsLocalTable {
    init(itemID: UUID, version: Int, _ topics: ArticleTopics, updatedAt: Date) {
        self.init(
            itemID: itemID,
            version: version,
            subject: topics.subject,
            topics: topics.topics,
            meaning: Self.data(topics.meaning),
            topicMeaning: Self.data(topics.topicMeaning),
            updatedAt: updatedAt
        )
    }

    var articleTopics: ArticleTopics {
        ArticleTopics(
            subject: subject,
            topics: topics,
            meaning: Self.vector(meaning),
            topicMeaning: Self.vector(topicMeaning)
        )
    }

    private static func data(_ vector: [Float]) -> Data {
        vector.withUnsafeBytes { Data($0) }
    }

    private static func vector(_ data: Data) -> [Float] {
        let size = MemoryLayout<Float>.size
        return data.withUnsafeBytes { bytes in
            (0..<bytes.count / size).map { bytes.loadUnaligned(fromByteOffset: $0 * size, as: Float.self) }
        }
    }
}
