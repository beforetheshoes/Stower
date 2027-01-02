import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

@Suite(.dependencies { $0.controlRepositoryWrites() })
struct RelatedArticlesTests {
    private func makeRepository() throws -> (any DatabaseWriter, StowerRepository) {
        let database = try StowerDatabase.makeDatabase()
        return (database, StowerRepository.live(database: database, cloudSyncClient: .noop))
    }

    private func save(_ title: String, in repository: StowerRepository) async throws -> UUID {
        var result = IngestionResult.sharedText("The text of \(title).")
        result.title = title
        return try await repository.createItemFromIngestion(result).id
    }

    /// Alike by as much as `second` leans the same way as the first axis.
    private func topics(_ subject: String?, leaning second: Float = 0) -> ArticleTopics {
        let first = (1 - second * second).squareRoot()
        return ArticleTopics(subject: subject, topics: ["t"], meaning: [first, second], topicMeaning: [first, second])
    }

    // MARK: How alike

    @Test
    func sharingASubjectAloneIsNotEnough() {
        let space = topics("space")
        #expect(space.isRelated(to: topics("space", leaning: 0.3)))
        #expect(!space.isRelated(to: topics("space", leaning: 0.95)))
        #expect(!space.isRelated(to: .none))
        #expect(!ArticleTopics.none.isRelated(to: .none))
    }

    // MARK: Filing

    @Test
    func anArticleIsFiledFromItsBriefOrItsOpening() async throws {
        let (_, repository) = try makeRepository()
        let id = try await save("Lamp", in: repository)
        #expect(
            try await repository.related.nextUnfiled(1, [])
                == TopicSource(itemID: id, title: "Lamp", text: "The text of Lamp.")
        )
        let source = try #require(try await repository.loadBriefSource(id))
        try await repository.saveBrief(source, 1, ArticleBrief(point: "A lamp.", takeaways: ["It is lit."], kind: .news))
        #expect(try await repository.related.nextUnfiled(1, [])?.text == "A lamp.\nIt is lit.")
        #expect(try await repository.related.nextUnfiled(1, [id]) == nil)

        try await repository.related.file([id: .none], 1)
        #expect(try await repository.related.nextUnfiled(1, []) == nil)
        // A newer way of filing does every article again.
        #expect(try await repository.related.nextUnfiled(2, [])?.itemID == id)
    }

    @Test
    func relatedArticlesAreFoundFromEitherSideBestFirst() async throws {
        let (_, repository) = try makeRepository()
        let moon = try await save("Moon", in: repository)
        let comet = try await save("Comet", in: repository)
        let asteroid = try await save("Asteroid", in: repository)
        let bread = try await save("Bread", in: repository)
        try await repository.related.file([moon: topics("space"), bread: topics("food", leaning: 1)], 1)
        try await repository.related.file(
            [comet: topics("space", leaning: 0.4), asteroid: topics("space", leaning: 0.2)],
            1
        )

        #expect(try await repository.related.articles(moon, 3).map(\.title) == ["Asteroid", "Comet"])
        #expect(try await repository.related.articles(moon, 1).map(\.title) == ["Asteroid"])
        #expect(try await repository.related.articles(comet, 3).map(\.title) == ["Asteroid", "Moon"])
        #expect(try await repository.related.articles(bread, 3).isEmpty)

        try await repository.deleteItem(asteroid)
        #expect(try await repository.related.articles(moon, 3).map(\.title) == ["Comet"])

        // Filed again as something else, it lets go of its old company.
        try await repository.related.file([comet: topics("food", leaning: 1)], 1)
        #expect(try await repository.related.articles(moon, 3).isEmpty)
        #expect(try await repository.related.articles(bread, 3).map(\.title) == ["Comet"])
    }

    @Test
    func anArticleRemovedBeforeItIsFiledIsLeftOut() async throws {
        let (database, repository) = try makeRepository()
        let id = try await save("Kept", in: repository)
        try await repository.related.file([id: topics("space"), UUID(99): topics("space")], 1)
        #expect(try await repository.related.articles(id, 3).isEmpty)
        #expect(try await database.read { try ArticleTopicsLocalTable.fetchCount($0) } == 1)
    }

    @Test
    func vectorsSurviveStorage() throws {
        let topics = ArticleTopics(subject: nil, topics: ["a"], meaning: [0.25, -1, 3.5], topicMeaning: [])
        let row = ArticleTopicsLocalTable(itemID: UUID(1), version: 1, topics, updatedAt: .distantPast)
        #expect(row.articleTopics == topics)
    }

    @Test
    func anInboxRowCountsTheStarredArticlesItGoesWith() async throws {
        let (database, repository) = try makeRepository()
        let new = try await save("New", in: repository)
        let first = try await save("First", in: repository)
        let second = try await save("Second", in: repository)
        try await repository.related.file([new: topics("space"), first: topics("space"), second: topics("space")], 1)
        try await repository.setStarred(first, true)
        func reason() async throws -> LibraryRowReason? {
            try await database.read { db in try LibraryRequest(filter: .unread).fetch(db).notesByID[new]?.reason }
        }
        #expect(try await reason()?.text == "Related to an article you starred")
        try await repository.setStarred(second, true)
        #expect(try await reason() == .relatedToStarred(count: 2))
    }

    // MARK: Naming topics

    @Test
    func aPlainAnswerIsReadWithOrWithoutItsLabels() {
        #expect(
            TopicNamer.parse("Subject: Space.\nTopics: Comets, dust , Utah desert.")
                == NamedTopics(subject: "space", topics: ["comets", "dust", "utah desert"])
        )
        #expect(TopicNamer.parse("cars, law, security") == NamedTopics(subject: nil, topics: ["cars", "law", "security"]))
        #expect(TopicNamer.parse("Subject: haberdashery\nTopics: hats")?.subject == nil)
        #expect(TopicNamer.parse("I'm sorry, but I can't help with that.") == nil)
        #expect(TopicNamer.parse("") == nil)
    }

    @Test
    func aRefusalFallsBackToPlainTextAndABusyModelDoesNot() async throws {
        let source = TopicSource(itemID: UUID(1), title: "Cars", text: "A law.")
        let refused = TopicNamer { _ in throw BriefModelError.refused } plain: { _ in "Topics: cars, law" }
        #expect(try await refused.name(source) == NamedTopics(subject: nil, topics: ["cars", "law"]))
        let silent = TopicNamer { _ in throw BriefModelError.refused } plain: { _ in throw BriefModelError.refused }
        #expect(try await silent.name(source) == nil)
        let busy = TopicNamer { _ in throw BriefModelError.rateLimited(until: nil) } plain: { _ in "Topics: cars" }
        await #expect(throws: BriefModelError.rateLimited(until: nil)) { try await busy.name(source) }
    }

    @Test
    func onlyEnglishIsCompared() {
        #expect(ArticleMeaning.isEnglish("The keeper climbed the tower before dawn to light the lamp."))
        #expect(!ArticleMeaning.isEnglish("Der Wärter stieg vor Sonnenaufgang auf den Turm, um die Lampe anzuzünden."))
    }

    // MARK: After the article

    @Test
    func aTapOnTheListNamesItsArticle() throws {
        let url = try #require(URL(string: "stower-reader://related?item=\(UUID(7).uuidString)"))
        #expect(ReaderRelatedSection.itemID(from: url) == UUID(7))
        let junk = try #require(URL(string: "stower-reader://related?item=7"))
        #expect(ReaderRelatedSection.itemID(from: junk) == nil)
    }
}
