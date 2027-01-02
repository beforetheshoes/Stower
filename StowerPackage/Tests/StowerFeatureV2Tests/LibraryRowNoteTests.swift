import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import SwiftUI
import Testing

@Suite(.dependencies { $0.controlRepositoryWrites() })
struct LibraryRowNoteTests {
    private func makeRepository() throws -> (any DatabaseWriter, StowerRepository) {
        let database = try StowerDatabase.makeDatabase()
        return (database, StowerRepository.live(database: database, cloudSyncClient: .noop))
    }

    private func save(
        _ title: String,
        in repository: StowerRepository,
        author: String? = nil,
        siteName: String? = nil,
        isStarred: Bool = false
    ) async throws -> UUID {
        var result = IngestionResult.sharedText("Text of \(title).")
        result.title = title
        result.author = author
        result.siteName = siteName
        let id = try await repository.createItemFromIngestion(result).id
        if isStarred { try await repository.setStarred(id, true) }
        return id
    }

    private func notes(
        _ database: any DatabaseWriter,
        filter: LibraryFilter = .unread
    ) async throws -> [UUID: LibraryRowNote] {
        try await database.read { try LibraryRequest(filter: filter).fetch($0).notesByID }
    }

    @Test
    func aRowCarriesThePointOfItsBrief() async throws {
        let (database, repository) = try makeRepository()
        let withBrief = try await save("One", in: repository)
        let failed = try await save("Two", in: repository)
        let source = try #require(try await repository.loadBriefSource(withBrief))
        try await repository.saveBrief(source, 1, ArticleBrief(point: "The point.", takeaways: []))
        let failedSource = try #require(try await repository.loadBriefSource(failed))
        try await repository.saveBriefFailure(failedSource, 1, true)

        #expect(try await notes(database) == [withBrief: LibraryRowNote(point: "The point.")])
        // The list keeps it once the article has been read.
        try await repository.setReadStatus(withBrief, true)
        #expect(try await notes(database, filter: .read) == [withBrief: LibraryRowNote(point: "The point.")])
    }

    @Test
    func aStarredAuthorIsAReasonForUnreadArticlesOnly() async throws {
        let (database, repository) = try makeRepository()
        _ = try await save("Loved", in: repository, author: "Jo Lind", isStarred: true)
        let new = try await save("New", in: repository, author: " jo lind ")
        let other = try await save("Other", in: repository, author: "Sam Reed")
        let found = try await notes(database)
        #expect(found[new]?.reason == .starredAuthor("jo lind", count: 1))
        #expect(found[other] == nil)

        try await repository.setReadStatus(new, true)
        #expect(try await notes(database, filter: .read)[new] == nil)
    }

    @Test
    func aStarredArticleIsNotItsOwnReason() async throws {
        let (database, repository) = try makeRepository()
        _ = try await save("Loved", in: repository, author: "Jo Lind", siteName: "Harbor News", isStarred: true)
        #expect(try await notes(database).isEmpty)
    }

    @Test
    func aSiteIsAReasonOnceSeveralOfItsArticlesAreStarred() async throws {
        let (database, repository) = try makeRepository()
        for number in 1...2 {
            _ = try await save("Starred \(number)", in: repository, siteName: "Harbor News", isStarred: true)
        }
        let new = try await save("New", in: repository, siteName: "Harbor News")
        #expect(try await notes(database)[new] == nil)
        _ = try await save("Starred 3", in: repository, siteName: "Harbor News", isStarred: true)
        #expect(try await notes(database)[new]?.reason == .starredSite("Harbor News", count: 3))
    }

    @Test
    func anAuthorThatIsOnlyTheSiteNameIsCountedAsTheSite() async throws {
        let (database, repository) = try makeRepository()
        _ = try await save("Starred", in: repository, author: "Harbor News", siteName: "Harbor News", isStarred: true)
        let new = try await save("New", in: repository, author: "Harbor News", siteName: "Harbor News")
        #expect(try await notes(database)[new] == nil)
    }

    @Test
    func reasonsReadAsPlainFacts() {
        #expect(LibraryRowReason.starredAuthor("Jo Lind", count: 1).text == "You starred an article by Jo Lind")
        #expect(LibraryRowReason.starredAuthor("Jo Lind", count: 2).text == "You starred 2 articles by Jo Lind")
        #expect(
            LibraryRowReason.starredSite("Harbor News", count: 3).text == "You starred 3 articles from Harbor News"
        )
    }

    // MARK: The line under the title

    @Test
    func aBriefComesBeforeTheStandfirst() {
        let item = SavedItem(title: "One", content: "", excerpt: "The publisher's own line.")
        let line = LibraryRowLine(item: item, note: LibraryRowNote(point: "The point."))
        #expect(line == .brief("The point."))
        #expect(line?.accessibilityText == "AI summary: The point.")
        #expect(LibraryRowLine(item: item, note: nil) == .standfirst("The publisher's own line."))
    }

    /// Saves without a standfirst keep the first 220 characters of their
    /// text, which stop in the middle of a sentence.
    @Test
    func theOpeningOfTheTextIsNotAStandfirst() {
        let opening = String(repeating: "word ", count: 44)
        #expect(opening.count == 220)
        #expect(LibraryRowLine(item: SavedItem(title: "One", content: "", excerpt: opening), note: nil) == nil)
        let trimmed = opening.trimmingCharacters(in: .whitespaces)
        #expect(LibraryRowLine(item: SavedItem(title: "One", content: "", excerpt: trimmed), note: nil) == nil)
        #expect(LibraryRowLine(item: SavedItem(title: "One", content: ""), note: nil) == nil)
    }

    #if os(macOS)
    /// A brief's point is often a little too long for two lines.
    @Test(arguments: LibraryDisplayStyle.allCases, [true, false])
    @MainActor
    func theLineHasRoomForThreeLinesOfText(displayStyle: LibraryDisplayStyle, isBrief: Bool) {
        func height(lines: Int) -> CGFloat {
            let text = (1...lines).map { "Line \($0)" }.joined(separator: "\n")
            let row = LibraryItemRow(
                item: SavedItem(title: "One", content: "", excerpt: isBrief ? nil : text),
                query: "",
                tags: [],
                displayStyle: displayStyle,
                note: isBrief ? LibraryRowNote(point: text) : nil
            )
            return NSHostingController(rootView: row).sizeThatFits(in: CGSize(width: 360, height: 1000)).height
        }
        // A text that is cut off can come out a point lower.
        #expect(height(lines: 3) > height(lines: 2) + 5)
        #expect(height(lines: 4) <= height(lines: 3))
    }
    #endif
}
