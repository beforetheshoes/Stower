import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

@Suite(
    .dependencies {
        $0.controlRepositoryWrites()
        $0.withRandomNumberGenerator = WithRandomNumberGenerator(LCRNG(seed: 1))
    }
)
struct LibraryShelfTests {
    private static let day = 86_400.0
    private static let today = Date(timeIntervalSince1970: 400 * day)

    private static func shelfDay(_ days: Double = 0) -> LibraryShelfDay {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return LibraryShelfDay(today.addingTimeInterval(days * day), calendar: calendar)
    }

    private func makeRepository() throws -> (any DatabaseWriter, StowerRepository) {
        let database = try StowerDatabase.makeDatabase()
        return (database, StowerRepository.live(database: database, cloudSyncClient: .noop))
    }

    /// Saves an article, last touched as long ago as it was saved.
    private func save(
        _ title: String,
        daysAgo: Double,
        in database: any DatabaseWriter,
        isRead: Bool = false,
        isStarred: Bool = false,
        openedDaysAgo: Double? = nil
    ) async throws -> UUID {
        let id = UUID()
        let date = Self.today.addingTimeInterval(-daysAgo * Self.day)
        try await database.write { db in
            try SavedItemSyncTable.insert {
                SavedItemSyncTable(
                    id: id,
                    title: title,
                    createdAt: date,
                    updatedAt: date,
                    isRead: isRead,
                    isStarred: isStarred
                )
            }
            .execute(db)
            if let openedDaysAgo {
                let opened = Self.today.addingTimeInterval(-openedDaysAgo * Self.day)
                try ItemStorageLocalTable.insert { ItemStorageLocalTable(itemID: id, lastOpenedAt: opened) }.execute(db)
            }
        }
        return id
    }

    private func titles(_ database: any DatabaseWriter, _ day: LibraryShelfDay = shelfDay()) async throws -> Set<String> {
        Set(try await database.read { try LibraryShelfRequest(dayKey: day.key).fetch($0) }.map(\.title))
    }

    @Test
    func onlyOlderUnreadAndLongReadStarredArticlesAreOffered() async throws {
        let (database, repository) = try makeRepository()
        _ = try await save("Old unread", daysAgo: 40, in: database)
        _ = try await save("Starred long ago", daysAgo: 200, in: database, isRead: true, isStarred: true, openedDaysAgo: 120)
        _ = try await save("New", daysAgo: 10, in: database)
        _ = try await save("Opened last week", daysAgo: 60, in: database, openedDaysAgo: 7)
        _ = try await save("Read", daysAgo: 200, in: database, isRead: true)
        _ = try await save("Starred lately", daysAgo: 200, in: database, isRead: true, isStarred: true, openedDaysAgo: 30)
        let deleted = try await save("Deleted", daysAgo: 60, in: database)
        try await repository.deleteItem(deleted)

        try await repository.related.prepareShelf(Self.shelfDay())
        #expect(try await titles(database) == ["Old unread", "Starred long ago"])
    }

    @Test
    func threeAreChosenOnceADayAndStayAwayForTwoWeeks() async throws {
        let (database, repository) = try makeRepository()
        for number in 1...7 { _ = try await save("\(number)", daysAgo: 50, in: database) }
        try await repository.related.prepareShelf(Self.shelfDay())
        let first = try await titles(database)
        #expect(first.count == 3)
        try await repository.related.prepareShelf(Self.shelfDay())
        #expect(try await titles(database) == first)

        try await repository.related.prepareShelf(Self.shelfDay(1))
        let second = try await titles(database, Self.shelfDay(1))
        #expect(second.count == 3)
        #expect(second.isDisjoint(with: first))

        // Only one is left that has not been offered lately.
        try await repository.related.prepareShelf(Self.shelfDay(2))
        #expect(try await titles(database, Self.shelfDay(2)).count == 1)
        try await repository.related.prepareShelf(Self.shelfDay(20))
        #expect(try await titles(database, Self.shelfDay(20)).count == 3)
    }

    @Test
    func anArticleTurnedDownLeavesAGapAndDoesNotComeBack() async throws {
        let (database, repository) = try makeRepository()
        for number in 1...4 { _ = try await save("\(number)", daysAgo: 50, in: database) }
        try await repository.related.prepareShelf(Self.shelfDay())
        let shelf = try await database.read { try LibraryShelfRequest(dayKey: Self.shelfDay().key).fetch($0) }
        let turnedDown = try #require(shelf.first)
        try await repository.related.dismissFromShelf(turnedDown.id)
        try await repository.related.prepareShelf(Self.shelfDay())
        #expect(try await titles(database).count == 2)
        for day in stride(from: 15.0, through: 60, by: 15) {
            try await repository.related.prepareShelf(Self.shelfDay(day))
            #expect(try await !titles(database, Self.shelfDay(day)).contains(turnedDown.title))
        }
    }

    @Test
    func whatGoesWithRecentReadingComesFirst() async throws {
        let (database, repository) = try makeRepository()
        for number in 1...20 { _ = try await save("\(number)", daysAgo: 50, in: database) }
        let related = try await save("Related", daysAgo: 50, in: database)
        let recent = try await save("Recent", daysAgo: 5, in: database, isRead: true, openedDaysAgo: 1)
        let topics = ArticleTopics(subject: "space", topics: ["moon"], meaning: [1], topicMeaning: [1])
        try await repository.related.file([related: topics, recent: topics], 1)
        try await repository.related.prepareShelf(Self.shelfDay())
        let shelf = try await database.read { try LibraryShelfRequest(dayKey: Self.shelfDay().key).fetch($0) }
        #expect(shelf.first?.title == "Related")
        #expect(shelf.count == 3)
    }

    @Test
    func aFinishedArticleLeavesTheShelf() async throws {
        let (database, repository) = try makeRepository()
        let id = try await save("One", daysAgo: 50, in: database)
        try await repository.related.prepareShelf(Self.shelfDay())
        #expect(try await titles(database) == ["One"])
        try await repository.setReadStatus(id, true)
        #expect(try await titles(database).isEmpty)
    }

    // MARK: The shelf's place

    @MainActor
    @Test
    func theShelfIsOnlyAboveTheInbox() {
        var state = LibraryFeature.State()
        #expect(!state.showsShelf)
        state.shelf.$articles = Fetch(wrappedValue: [ShelfArticle(id: UUID(1), title: "One", savedAt: Self.today)])
            .projectedValue
        #expect(state.showsShelf)
        state.query = "moon"
        #expect(!state.showsShelf)
        state.query = ""
        state.filter = .starred
        #expect(!state.showsShelf)
        state.filter = .unread
        state.shelf.$isEnabled.withLock { $0 = false }
        #expect(!state.showsShelf)
    }

    @MainActor
    @Test
    func aCardSaysWhenItWasSaved() {
        let article = ShelfArticle(id: UUID(1), title: "One", savedAt: Self.today, siteName: "Harbor News", isStarred: true)
        #expect(LibraryShelfView.detail(article).hasPrefix("★ Saved "))
        #expect(LibraryShelfView.detail(article).hasSuffix(" · Harbor News"))
    }
}

/// The same numbers every time.
private struct LCRNG: RandomNumberGenerator {
    var seed: UInt64

    mutating func next() -> UInt64 {
        seed = 2_862_933_555_777_941_757 &* seed &+ 3_037_000_493
        return seed
    }
}
