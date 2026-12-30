import ComposableArchitecture
import CustomDump
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// A save can name a tag. It waits in the queue with the save, and goes on
/// the article as soon as there is one.
@Suite(.dependencies { $0.controlRepositoryWrites() })
struct TaggedSaveTests {
    private let source = "https://example.com/post?utm_source=share"
    private let database: any DatabaseWriter
    private let repository: StowerRepository

    init() throws {
        database = try StowerDatabase.makeDatabase()
        repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
    }

    private func result(state: ProcessingState = .ready, body: String = "The text of the post.") -> IngestionResult {
        IngestionResult(
            title: "A Post",
            sourceURL: source,
            canonicalURL: "https://example.com/post",
            excerpt: body,
            author: nil,
            publishedAt: nil,
            siteName: "Example",
            heroImageURL: nil,
            readingTimeMinutes: 1,
            hasRichMedia: false,
            renderFormat: .structuredV1,
            processingState: state,
            processingError: nil,
            document: ReaderDocument(title: "A Post", blocks: [.paragraph([.text(body)])]),
            plainText: body,
            media: [],
            embeds: []
        )
    }

    private func tagNames(of itemID: UUID) async throws -> [String] {
        let ids = try await repository.fetchTagIDs(itemID)
        return try await repository.fetchTags().filter { ids.contains($0.id) }.map(\.name)
    }

    private func onlyArticle() async throws -> SavedItem {
        let items = try await repository.fetchLibrary(.all)
        #expect(items.count == 1)
        return try #require(items.first)
    }

    // MARK: - The name

    @Test(arguments: [
        ("Reading", "Reading"),
        ("  To  read \n later ", "To read later"),
        ("Café & crème", "Café & crème"),
        (String(repeating: "a", count: 80), String(repeating: "a", count: SaveTag.maximumLength)),
        (String(repeating: "a", count: SaveTag.maximumLength - 1) + " b", String(repeating: "a", count: SaveTag.maximumLength - 1)),
        ("", nil),
        (" \n\t", nil),
        (nil, nil),
    ] as [(String?, String?)])
    func aTagNameIsTidiedBeforeItIsUsed(raw: String?, expected: String?) {
        #expect(SaveTag.name(from: raw) == expected)
    }

    // MARK: - Asking for one

    @Test
    func aLinkCanNameATag() throws {
        let article = try #require(URL(string: "https://example.com/article?tag=theirs"))
        func link(_ query: String) throws -> BrowserExtensionLink? {
            BrowserExtensionLink(
                try #require(URL(string: "stower://save?url=https%3A%2F%2Fexample.com%2Farticle%3Ftag%3Dtheirs\(query)"))
            )
        }

        #expect(try link("&tag=To%20read") == .save(article, tag: "To read"))
        #expect(try link("&tag=%20%20") == .save(article))
        #expect(try link("&tag=") == .save(article))
        #expect(try link("&tag") == .save(article))
        #expect(try link("") == .save(article))
    }

    @Test
    func theShortcutCanNameATag() async throws {
        let captured = LockIsolated<[String?]>([])
        let url = try #require(URL(string: "https://example.com/article"))
        try await withDependencies {
            $0.appIntentIngestionClient.enqueueURL = { _, tag in captured.withValue { $0.append(tag) } }
        } operation: {
            _ = try await SaveURLToStowerIntent(url: url).perform()
            _ = try await SaveURLToStowerIntent(url: url, tag: " To read ").perform()
            _ = try await SaveURLToStowerIntent(url: url, tag: " ").perform()
        }
        #expect(captured.value == [nil, "To read", nil])
    }

    @Test
    @MainActor
    func aTaggedLinkIsQueuedWithItsTag() async throws {
        let url = try #require(URL(string: "https://example.com/reference"))
        let queued = LockIsolated<[[String]]>([])
        let store = TestStore(initialState: LibraryFeature.State()) {
            LibraryFeature()
        } withDependencies: {
            $0.stowerRepository.enqueueTaggedURL = { payload, tag in
                queued.withValue { $0.append([payload, tag]) }
                return UUID(1)
            }
        }

        await store.send(.saveExternalURL(url, tag: "Reading"))
        await store.receive(.urlQueued(url)) {
            $0.queuedSaveCount = 1
        }
        #expect(queued.value == [[url.absoluteString, "Reading"]])
    }

    // MARK: - Putting it on the article

    @Test
    func theTagIsOnTheArticleFromItsFirstText() async throws {
        let jobID = try await repository.enqueueTaggedURL(source, "Reading")
        let item = try #require(try await QueuedSave.$jobID.withValue(jobID) {
            try await repository.createProvisionalItem(result())
        })
        #expect(try await tagNames(of: item.id) == ["Reading"])

        try await drainIngestionQueue(of: repository) { _ in result(body: "The captured text.") }

        #expect(try await onlyArticle().processingState == .ready)
        #expect(try await tagNames(of: item.id) == ["Reading"])
        #expect(try await repository.fetchTags().map(\.name) == ["Reading"])
    }

    @Test
    func anExistingTagIsUsedWhateverItsCapitals() async throws {
        let existing = try await repository.createTag("Reading", "#336699")
        _ = try await repository.enqueueTaggedURL(source, "rEADING")

        try await drainIngestionQueue(of: repository) { _ in result() }

        let item = try await onlyArticle()
        #expect(try await repository.fetchTagIDs(item.id) == [existing.id])
        #expect(try await repository.fetchTags().map(\.name) == ["Reading"])
    }

    @Test
    func aSaveWithoutATagAddsNone() async throws {
        try await repository.enqueueIngestionJob(.url, source)
        try await drainIngestionQueue(of: repository) { _ in result() }

        #expect(try await tagNames(of: onlyArticle().id).isEmpty)
        #expect(try await repository.fetchTags().isEmpty)
    }

    @Test
    func theTagOutlastsFailedAttemptsAndARelaunch() async throws {
        struct Failure: Error {}
        _ = try await repository.enqueueTaggedURL(source, "Reading")
        try await drainIngestionQueue(of: repository) { _ in throw Failure() }
        #expect(try await repository.fetchFailedIngestionJobs().count == 1)

        // The app as it starts again, with only the database to go by.
        let relaunched = StowerRepository.live(database: database, cloudSyncClient: .noop)
        try await relaunched.retryFailedIngestionJobs()
        try await drainIngestionQueue(of: relaunched) { _ in result() }

        #expect(try await tagNames(of: onlyArticle().id) == ["Reading"])
    }

    @Test
    func savingAQueuedLinkAgainWithAnotherTagKeepsBoth() async throws {
        let first = try await repository.enqueueTaggedURL(source, "One")
        let second = try await repository.enqueueTaggedURL(source, "Two")
        let third = try await repository.enqueueTaggedURL(source, "one")
        #expect(Set([first, second, third]).count == 1)

        try await drainIngestionQueue(of: repository) { [repository, source] _ in
            // And once more while the page is being fetched.
            _ = try await repository.enqueueTaggedURL(source, "Three")
            return result()
        }

        #expect(try await tagNames(of: onlyArticle().id) == ["One", "Three", "Two"])
    }

    @Test
    func aTagAskedForJustBeforeTheSaveEndsIsStillAdded() async throws {
        let jobID = try await repository.enqueueTaggedURL(source, "One")
        _ = try await repository.claimNextIngestionJob(Date(timeIntervalSince1970: 1_700_001_000))
        let item = try await QueuedSave.$jobID.withValue(jobID) {
            try await repository.createItemFromIngestion(result())
        }
        _ = try await repository.enqueueTaggedURL(source, "Two")

        try await repository.completeIngestionJob(jobID, Date(timeIntervalSince1970: 1_700_001_001))

        #expect(try await tagNames(of: item.id) == ["One", "Two"])
    }

    @Test
    func aTagRemovedWhileThePageIsStillBeingFetchedStaysRemoved() async throws {
        let jobID = try await repository.enqueueTaggedURL(source, "Reading")
        let item = try #require(try await QueuedSave.$jobID.withValue(jobID) {
            try await repository.createProvisionalItem(result())
        })
        let tagID = try #require(try await repository.fetchTagIDs(item.id).first)
        try await repository.removeTag(item.id, tagID)

        try await drainIngestionQueue(of: repository) { _ in result(body: "The captured text.") }

        #expect(try await tagNames(of: item.id).isEmpty)
    }

    @Test(arguments: [true, false])
    func aSaveHeldForTheSitesCheckKeepsItsTag(savedAgain: Bool) async throws {
        let held = try await repository.enqueueTaggedURL(source, "Reading")
        _ = try await repository.claimNextIngestionJob(Date(timeIntervalSince1970: 1_700_001_000))
        try await repository.holdIngestionJobForVerification(held)

        if savedAgain {
            try await repository.enqueueIngestionJob(.url, source)
            try await drainIngestionQueue(of: repository) { _ in result() }
        } else {
            // The check was passed, and the page on screen is saved.
            _ = try await QueuedSave.$jobID.withValue(held) {
                try await repository.createItemFromIngestion(result())
            }
        }

        #expect(try await tagNames(of: onlyArticle().id) == ["Reading"])
    }

    // MARK: - Articles already saved

    @Test
    func aTagForAnArticleAlreadySavedIsAddedAndNothingElseChanges() async throws {
        let item = try await repository.createItemFromIngestion(result())
        let kept = try await repository.createTag("Kept", nil)
        try await repository.addTag(item.id, kept.id)
        let before = try await repository.loadItem(item.id)
        _ = try await repository.enqueueTaggedURL(source, "Added")

        try await drainIngestionQueue(of: repository) { _ in
            Issue.record("An article that is already saved is not fetched again.")
            return result(body: "Saved again.")
        }

        #expect(try await repository.loadItem(item.id) == before)
        #expect(try await tagNames(of: item.id) == ["Added", "Kept"])
        #expect(try await repository.fetchFailedIngestionJobs().isEmpty)
    }

    @Test
    func aTagIsAddedToAnIncompleteArticleEvenIfItsPageCannotBeFetched() async throws {
        struct Failure: Error {}
        let item = try await repository.createItemFromIngestion(result(state: .partial))
        _ = try await repository.enqueueTaggedURL(source, "Reading")

        try await drainIngestionQueue(of: repository) { _ in throw Failure() }

        #expect(try await tagNames(of: item.id) == ["Reading"])
    }
}
