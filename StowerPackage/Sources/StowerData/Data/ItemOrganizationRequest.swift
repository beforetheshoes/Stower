import Foundation
import SQLiteData

/// How one article is filed, with every tag it could be given. Observed by
/// the reader, which is opened from a snapshot of the article that may not
/// carry its tags, and that does not follow changes made in the list.
public struct ItemOrganizationRequest: FetchKeyRequest {
    public struct Value: Equatable, Sendable {
        /// Nil until the article has been read, and once it is gone.
        public let filing: ItemFiling?
        public let tags: [Tag]

        public init(filing: ItemFiling? = nil, tags: [Tag] = []) {
            self.filing = filing
            self.tags = tags
        }
    }

    public var itemID: UUID

    public init(itemID: UUID) {
        self.itemID = itemID
    }

    public func fetch(_ db: Database) throws -> Value {
        let tags = try LibraryQueries.fetchTags(db)
        guard let (isStarred, deletedAt) = try SavedItemSyncTable
            .where({ $0.id.eq(itemID) })
            .select({ ($0.isStarred, $0.deletedAt) })
            .fetchOne(db)
        else { return Value(tags: tags) }
        let tagIDs = try ItemTagSyncTable
            .where { $0.itemID.eq(itemID) }
            .select(\.tagID)
            .fetchAll(db)
        return Value(
            filing: ItemFiling(isStarred: isStarred, isInTrash: deletedAt != nil, tagIDs: Set(tagIDs)),
            tags: tags
        )
    }
}

public struct ItemFiling: Equatable, Sendable {
    public var isStarred: Bool
    public var isInTrash: Bool
    public var tagIDs: Set<UUID>

    public init(isStarred: Bool = false, isInTrash: Bool = false, tagIDs: Set<UUID> = []) {
        self.isStarred = isStarred
        self.isInTrash = isInTrash
        self.tagIDs = tagIDs
    }
}
