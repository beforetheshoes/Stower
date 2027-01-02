import Foundation
import SQLiteData

/// What a library row says about an article besides its own details.
public struct LibraryRowNote: Equatable, Sendable {
    /// The point of the article's brief.
    public var point: String?
    /// A fact about the library that bears on reading it.
    public var reason: LibraryRowReason?

    public init(point: String? = nil, reason: LibraryRowReason? = nil) {
        self.point = point
        self.reason = reason
    }
}

/// Counted from the library, never guessed.
public enum LibraryRowReason: Equatable, Sendable {
    case starredAuthor(String, count: Int)
    case relatedToStarred(count: Int)
    case starredSite(String, count: Int)

    public var text: String {
        switch self {
        case let .starredAuthor(author, count):
            count == 1 ? "You starred an article by \(author)" : "You starred \(count) articles by \(author)"
        case .relatedToStarred(let count):
            count == 1 ? "Related to an article you starred" : "Related to \(count) articles you starred"
        case let .starredSite(site, count):
            "You starred \(count) articles from \(site)"
        }
    }
}

extension LibraryQueries {
    /// One starred article says something about its author, and little about
    /// a large site.
    private static let minimumStarredFromSite = 3

    /// The notes for the rows that have one.
    static func rowNotes(_ db: Database, items: [SavedItem]) throws -> [UUID: LibraryRowNote] {
        var notes = [UUID: LibraryRowNote]()
        let points = try ArticleBriefLocalTable
            .where { $0.itemID.in(items.map(\.id)) && $0.point.neq("") }
            .select { ($0.itemID, $0.point) }
            .fetchAll(db)
        for (itemID, point) in points {
            notes[itemID, default: LibraryRowNote()].point = point
        }

        let unread = items.filter { !$0.isRead && !$0.isStarred && $0.deletedAt == nil }
        guard !unread.isEmpty else { return notes }
        let starred = try StarredSources(
            SavedItemSyncTable
                .where { $0.isStarred && $0.deletedAt.is(nil) }
                .select { ($0.author, $0.siteName) }
                .fetchAll(db)
        )
        let related = Dictionary(
            uniqueKeysWithValues: try RelatedArticleLocalTable
                .group(by: \.itemID)
                .where { $0.itemID.in(unread.map(\.id)) }
                .join(SavedItemSyncTable.where { $0.isStarred && $0.deletedAt.is(nil) }) { $0.relatedID.eq($1.id) }
                .select { related, items in (related.itemID, items.id.count()) }
                .fetchAll(db)
        )
        for item in unread {
            guard let reason = starred.author(item.author, siteName: item.siteName)
                ?? related[item.id].map({ .relatedToStarred(count: $0) })
                ?? starred.site(item.siteName)
            else { continue }
            notes[item.id, default: LibraryRowNote()].reason = reason
        }
        return notes
    }

    private struct StarredSources {
        private var authors = [String: Int]()
        private var sites = [String: Int]()

        init(_ starred: [(String?, String?)]) {
            for (author, siteName) in starred {
                let site = Self.name(siteName)
                if let site { sites[site.lowercased(), default: 0] += 1 }
                // Pages without a byline often give the site as the author.
                if let author = Self.name(author), author.lowercased() != site?.lowercased() {
                    authors[author.lowercased(), default: 0] += 1
                }
            }
        }

        func author(_ author: String?, siteName: String?) -> LibraryRowReason? {
            guard let author = Self.name(author), author.lowercased() != Self.name(siteName)?.lowercased(),
                  let count = authors[author.lowercased()]
            else { return nil }
            return .starredAuthor(author, count: count)
        }

        func site(_ siteName: String?) -> LibraryRowReason? {
            guard let site = Self.name(siteName), let count = sites[site.lowercased()],
                  count >= minimumStarredFromSite
            else { return nil }
            return .starredSite(site, count: count)
        }

        private static func name(_ raw: String?) -> String? {
            let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return name.isEmpty ? nil : name
        }
    }
}
