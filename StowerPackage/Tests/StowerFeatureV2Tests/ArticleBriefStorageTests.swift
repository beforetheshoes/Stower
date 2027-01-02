import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
import Testing

@Suite(.dependencies { $0.controlRepositoryWrites() })
struct ArticleBriefStorageTests {
    private let brief = ArticleBrief(
        point: "The town reopened its harbor light.",
        takeaways: ["The lens took four winters.", "The tower opens on Sundays."],
        kind: .story
    )

    private func makeRepository() throws -> (any DatabaseWriter, StowerRepository) {
        let database = try StowerDatabase.makeDatabase()
        return (database, StowerRepository.live(database: database, cloudSyncClient: .noop))
    }

    @Test
    func aSourceCarriesTheArticleAndWhoWroteIt() async throws {
        let (_, repository) = try makeRepository()
        var result = IngestionResult.sharedText("The town reopened its harbor light.")
        result.title = "Harbor light"
        result.author = "Jo Lind"
        result.siteName = "Harbor News"
        let item = try await repository.createItemFromIngestion(result)

        let source = try #require(try await repository.loadBriefSource(item.id))
        #expect(source.title == "Harbor light")
        #expect(source.author == "Jo Lind")
        #expect(source.siteName == "Harbor News")
        #expect(source.plainText == "The town reopened its harbor light.")
        #expect(source.document?.blocks.isEmpty == false)
        #expect(try await repository.loadBriefSource(UUID()) == nil)
    }

    @Test
    func aBriefIsKeptForThatTextAndPromptOnly() async throws {
        let (database, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(.sharedText("The first text."))
        let source = try #require(try await repository.loadBriefSource(item.id))
        #expect(try await repository.loadBrief(item.id, 1) == nil)

        try await repository.saveBrief(source, 1, brief)
        #expect(try await repository.loadBrief(item.id, 1)?.brief == brief)
        #expect(try await repository.loadBrief(item.id, 2) == nil)

        try await database.write { db in
            try SavedItemContentLocalTable.find(item.id).update { $0.plainText = "Another text." }.execute(db)
        }
        #expect(try await repository.loadBrief(item.id, 1) == nil)
    }

    @Test
    func aNewBriefReplacesTheOldOne() async throws {
        let (database, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(.sharedText("The text."))
        let source = try #require(try await repository.loadBriefSource(item.id))
        try await repository.saveBrief(source, 1, brief)
        let second = ArticleBrief(point: "The light is back on.", takeaways: ["It shone on Monday."])
        try await repository.saveBrief(source, 1, second)
        #expect(try await repository.loadBrief(item.id, 1)?.brief == second)
        #expect(try await database.read { try ArticleBriefLocalTable.fetchCount($0) } == 1)
    }

    @Test
    func aFailureIsCountedButIsNeverABrief() async throws {
        let (database, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(.sharedText("The text."))
        let source = try #require(try await repository.loadBriefSource(item.id))
        try await repository.saveBriefFailure(source, 1, false)
        try await repository.saveBriefFailure(source, 1, false)
        #expect(try await repository.loadBrief(item.id, 1) == nil)
        #expect(try await database.read { try ArticleBriefLocalTable.find(item.id).fetchOne($0) }?.failedAttempts == 2)

        // A new prompt starts the count again.
        try await repository.saveBriefFailure(source, 2, false)
        #expect(try await database.read { try ArticleBriefLocalTable.find(item.id).fetchOne($0) }?.failedAttempts == 1)
    }

    @Test
    func aFailureDoesNotReplaceABriefForTheSameText() async throws {
        let (_, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(.sharedText("The text."))
        let source = try #require(try await repository.loadBriefSource(item.id))
        try await repository.saveBrief(source, 1, brief)
        try await repository.saveBriefFailure(source, 1, true)
        #expect(try await repository.loadBrief(item.id, 1)?.brief == brief)
    }

    @Test
    func deletingAnArticleDeletesItsBrief() async throws {
        let (database, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(.sharedText("The text."))
        let source = try #require(try await repository.loadBriefSource(item.id))
        try await repository.saveBrief(source, 1, brief)
        try await repository.permanentlyDelete(item.id)
        #expect(try await database.read { try ArticleBriefLocalTable.fetchCount($0) } == 0)

        // The model may still have been writing it.
        try await repository.saveBrief(source, 1, brief)
        #expect(try await database.read { try ArticleBriefLocalTable.fetchCount($0) } == 0)
    }

    @Test
    func resettingLocalDataRemovesBriefs() async throws {
        let (database, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(.sharedText("The text."))
        let source = try #require(try await repository.loadBriefSource(item.id))
        try await repository.saveBrief(source, 1, brief)
        try await repository.resetLocalData()
        #expect(try await database.read { try ArticleBriefLocalTable.fetchCount($0) } == 0)
    }
}
