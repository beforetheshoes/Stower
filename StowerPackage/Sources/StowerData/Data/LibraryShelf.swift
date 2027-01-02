import Foundation
import SQLiteData

/// The day a shelf of older saves is for.
public struct LibraryShelfDay: Equatable, Sendable {
    public var date: Date
    /// The day where the reader is, such as 2027-01-02.
    public var key: String
    /// The first day whose articles may not come back yet.
    var earliestRecentKey: String

    public init(_ date: Date, calendar: Calendar) {
        self.date = date
        key = Self.key(date, calendar)
        earliestRecentKey = Self.key(date.addingTimeInterval(-Self.daysBeforeReturning * Self.oneDay), calendar)
    }

    static let oneDay: TimeInterval = 24 * 60 * 60
    private static let daysBeforeReturning = 14.0

    private static func key(_ date: Date, _ calendar: Calendar) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }
}

/// An older save the library offers again.
public struct ShelfArticle: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var siteName: String?
    public var point: String?
    public var savedAt: Date
    public var isStarred: Bool

    public init(
        id: UUID,
        title: String,
        savedAt: Date,
        siteName: String? = nil,
        point: String? = nil,
        isStarred: Bool = false
    ) {
        self.id = id
        self.title = title
        self.siteName = siteName
        self.point = point
        self.savedAt = savedAt
        self.isStarred = isStarred
    }
}

/// The shelf for one day, as it was chosen. What has since been deleted,
/// dismissed or finished is left out, and nothing takes its place.
public struct LibraryShelfRequest: FetchKeyRequest {
    public var dayKey: String

    public init(dayKey: String) {
        self.dayKey = dayKey
    }

    public func fetch(_ db: Database) throws -> [ShelfArticle] {
        try LibraryShelfLocalTable
            .where { $0.shownOn.eq(dayKey) && !$0.isDismissed }
            .join(SavedItemSyncTable.where { $0.deletedAt.is(nil) && (!$0.isRead || $0.isStarred) }) {
                $0.itemID.eq($1.id)
            }
            .leftJoin(ArticleBriefLocalTable.all) { $1.id.eq($2.itemID) }
            .order { shelf, _, _ in shelf.position }
            .select { _, items, briefs in
                (items.id, items.title, items.siteName, briefs.point, items.createdAt, items.isStarred)
            }
            .fetchAll(db)
            .map { id, title, siteName, point, savedAt, isStarred in
                ShelfArticle(
                    id: id,
                    title: title,
                    savedAt: savedAt,
                    siteName: siteName,
                    point: point.flatMap { $0.isEmpty ? nil : $0 },
                    isStarred: isStarred
                )
            }
    }
}

extension RelatedRepository {
    static let shelfSize = 3
    private static let daysUnread = 30.0
    private static let daysSinceStarredRead = 90.0
    /// What was opened this recently counts as recent reading.
    private static let daysOfRecentReading = 14.0

    static func prepareShelf(_ day: LibraryShelfDay, in database: any DatabaseWriter) async throws {
        @Dependency(\.withRandomNumberGenerator)
        var withRandomNumberGenerator
        let isChosen = try await database.read { db in
            try LibraryShelfLocalTable.where { $0.shownOn.eq(day.key) }.fetchCount(db) > 0
        }
        guard !isChosen else { return }
        let (candidates, related) = try await database.read { db in
            (try shelfCandidates(day, db), try relatedToRecentReading(day, db))
        }
        // Ones that go with recent reading come first, and otherwise chance
        // decides, so that the whole library gets its turn.
        let shuffled = withRandomNumberGenerator { candidates.shuffled(using: &$0) }
        let chosen = (shuffled.filter(related.contains) + shuffled.filter { !related.contains($0) })
            .prefix(shelfSize)
        guard !chosen.isEmpty else { return }
        try Task.checkCancellation()
        try await database.write { db in
            for (position, itemID) in chosen.enumerated() {
                try LibraryShelfLocalTable
                    .upsert {
                        LibraryShelfLocalTable(
                            itemID: itemID,
                            shownOn: day.key,
                            position: position,
                            isDismissed: false
                        )
                    }
                    .execute(db)
            }
        }
    }

    /// Unread for a month, or starred and not read for three.
    private static func shelfCandidates(_ day: LibraryShelfDay, _ db: Database) throws -> [UUID] {
        let unreadSince = day.date.addingTimeInterval(-daysUnread * LibraryShelfDay.oneDay)
        let readBefore = day.date.addingTimeInterval(-daysSinceStarredRead * LibraryShelfDay.oneDay)
        // The library syncs when an article was last changed and not when it
        // was read. This device knows when it was opened.
        return try SavedItemSyncTable
            .where {
                $0.deletedAt.is(nil)
                    && !$0.id.in(
                        LibraryShelfLocalTable
                            .where { $0.isDismissed || $0.shownOn > day.earliestRecentKey }
                            .select(\.itemID)
                    )
            }
            .where { items in
                let isForgotten = !items.isRead
                    && items.createdAt < unreadSince
                    && !items.id.in(opened(since: unreadSince))
                let wasReadLongAgo = !items.id.in(opened(since: readBefore))
                    && (items.updatedAt < readBefore || items.id.in(opened(since: .distantPast)))
                return isForgotten || (items.isRead && items.isStarred && wasReadLongAgo)
            }
            // So that the same chance picks the same articles.
            .order(by: \.id)
            .select(\.id)
            .fetchAll(db)
    }

    private static func opened(since date: Date) -> Select<UUID, ItemStorageLocalTable, ()> {
        ItemStorageLocalTable
            .where { ($0.lastOpenedAt ?? Date.distantPast) > date }
            .select(\.itemID)
    }

    private static func relatedToRecentReading(_ day: LibraryShelfDay, _ db: Database) throws -> Set<UUID> {
        let recently = day.date.addingTimeInterval(-daysOfRecentReading * LibraryShelfDay.oneDay)
        return Set(
            try RelatedArticleLocalTable
                .where {
                    $0.relatedID.in(opened(since: recently))
                }
                .select(\.itemID)
                .fetchAll(db)
        )
    }
}
