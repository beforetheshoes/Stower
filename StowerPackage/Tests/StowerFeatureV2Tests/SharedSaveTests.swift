import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// "Open in Stower" in the share sheet: the link it opens the app with, what
/// the queued save has become, and showing it.
@Suite(.dependencies { $0.controlRepositoryWrites() })
struct SharedSaveTests {
    private let source = "https://example.com/post?utm_source=share"
    private let database: any DatabaseWriter
    private let repository: StowerRepository

    init() throws {
        database = try StowerDatabase.makeDatabase()
        repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
    }

    private func result(url: String?, canonical: String? = nil) -> IngestionResult {
        IngestionResult(
            title: "A Post",
            sourceURL: url,
            canonicalURL: canonical,
            excerpt: "Text",
            author: nil,
            publishedAt: nil,
            siteName: "Example",
            heroImageURL: nil,
            readingTimeMinutes: 1,
            hasRichMedia: false,
            renderFormat: .structuredV1,
            processingState: .ready,
            processingError: nil,
            document: ReaderDocument(title: "A Post", blocks: [.paragraph([.text("Text")])]),
            plainText: "Text",
            media: [],
            embeds: []
        )
    }

    private func progress(of jobID: UUID) async throws -> QueuedSaveProgress {
        try await database.read { try StowerRepository.queuedSaveProgress($0, jobID: jobID) }
    }

    // MARK: - The link

    @Test(arguments: ["stower", "stower-dev"])
    func theAppReadsTheLinkTheExtensionWrites(scheme: String) throws {
        let link = SharedSaveLink(jobID: UUID(7))
        let url = try #require(link.url(scheme: scheme))
        #expect(url.absoluteString == "\(scheme)://open?job=\(UUID(7).uuidString)")
        #expect(SharedSaveLink(url) == link)
        #expect(BrowserExtensionLink(url) == nil)
    }

    @Test(arguments: [
        "stower://open",
        "stower://open?job=nonsense",
        "stower://save?job=00000000-0000-0000-0000-000000000007",
        "other://open?job=00000000-0000-0000-0000-000000000007",
    ])
    func otherLinksAreNotShares(_ value: String) throws {
        #expect(SharedSaveLink(try #require(URL(string: value))) == nil)
    }

    // MARK: - What a save became

    @Test
    func sharingALinkThatIsAlreadyQueuedFollowsTheSameSave() async throws {
        let first = try await repository.enqueueSave(.url, source)
        let second = try await repository.enqueueSave(.url, source)
        #expect(first == second)
    }

    @Test
    func aSaveCanBeOpenedAsSoonAsItsTextIsThere() async throws {
        let jobID = try await repository.enqueueSave(.url, source)
        #expect(try await progress(of: jobID) == .saving)

        let item = try #require(try await QueuedSave.$jobID.withValue(jobID) {
            try await repository.createProvisionalItem(result(url: source, canonical: "https://example.com/post"))
        })

        #expect(try await progress(of: jobID) == .saved(itemID: item.id))
    }

    @Test
    func anArticleAlreadyInTheLibraryNeedsNoWait() async throws {
        let item = try await repository.createItemFromIngestion(result(url: source))
        let jobID = try await repository.enqueueSave(.url, source)
        #expect(try await progress(of: jobID) == .saved(itemID: item.id))
    }

    @Test
    func sharedTextIsFoundThroughItsJob() async throws {
        let jobID = try await repository.enqueueSave(.text, "Some text")
        #expect(try await progress(of: jobID) == .saving)

        try await withDependencies {
            $0.stowerRepository = repository
        } operation: {
            @Dependency(\.urlIngestionClient)
            var ingestionClient
            @Dependency(\.pdfIngestionClient)
            var pdfIngestionClient
            try await processIngestionJobs(
                repository: repository,
                ingestionClient: ingestionClient,
                pdfIngestionClient: pdfIngestionClient,
                textIngestionClient: .live,
                ingestionCoordinator: IngestionCoordinator { try await $0() }
            ) { Date(timeIntervalSince1970: 1_700_001_000) }
        }

        let item = try #require(try await repository.fetchLibrary(.all).first)
        #expect(try await progress(of: jobID) == .saved(itemID: item.id))
    }

    @Test
    func thereIsNothingToOpenForASaveThatEndedWithoutAnArticle() async throws {
        let held = try await repository.enqueueSave(.url, source)
        _ = try await repository.claimNextIngestionJob(Date(timeIntervalSince1970: 1_700_001_000))
        try await repository.holdIngestionJobForVerification(held)
        #expect(try await progress(of: held) == .stopped)
        #expect(try await progress(of: UUID(99)) == .stopped)

        let jobID = try await repository.enqueueSave(.url, "https://example.com/deleted")
        let item = try #require(try await QueuedSave.$jobID.withValue(jobID) {
            try await repository.createProvisionalItem(result(url: "https://example.com/deleted"))
        })
        try await repository.deleteItem(item.id)
        #expect(try await progress(of: jobID) == .stopped)
    }

    @Test
    func followingASaveReportsTheArticleWhenItArrives() async throws {
        let jobID = try await repository.enqueueSave(.url, source)
        var updates = repository.queuedSaveUpdates(jobID).makeAsyncIterator()
        #expect(try await updates.next() == .saving)
        let item = try #require(try await QueuedSave.$jobID.withValue(jobID) {
            try await repository.createProvisionalItem(result(url: source))
        })
        #expect(try await updates.next() == .saved(itemID: item.id))
    }

    // MARK: - Showing it

    @MainActor
    private func makeStore(
        updates: AsyncThrowingStream<QueuedSaveProgress, any Error>,
        state: AppFeature.State = AppFeature.State()
    ) -> TestStoreOf<AppFeature> {
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.date.now = Date(timeIntervalSince1970: 1000)
            $0.stowerRepository.queuedSaveUpdates = { _ in updates }
        }
        store.exhaustivity = .off
        return store
    }

    @Test
    @MainActor
    func theSharedArticleReplacesTheOneThatWasOpen() async {
        var state = AppFeature.State()
        state.reader = ReaderFeature.State(itemID: UUID(1), appearance: state.cachedAppearance)
        state.library.openItemID = UUID(1)
        state.isSettingsPresented = true
        let (updates, continuation) = AsyncThrowingStream<QueuedSaveProgress, any Error>.makeStream()
        let store = makeStore(updates: updates, state: state)

        await store.send(.sharedSaveOpened(UUID(5))) {
            $0.sharedSaveToOpen = UUID(5)
            $0.reader = nil
            $0.library.openItemID = nil
            $0.isSettingsPresented = false
        }
        // The app's own return to the last article must not get in first.
        await store.send(.lastArticleRestored(UUID(1)))
        #expect(store.state.reader == nil)

        continuation.yield(.saving)
        continuation.yield(.saved(itemID: UUID(2)))
        await store.receive(.sharedSaveProgressed(.saved(itemID: UUID(2)))) {
            $0.sharedSaveToOpen = nil
            $0.library.openItemID = UUID(2)
        }
        #expect(store.state.reader?.itemID == UUID(2))
        #expect(store.state.readerQueue == [UUID(2)])
        await store.skipInFlightEffects(strict: false)
    }

    @Test
    @MainActor
    func openingSomethingElseMeanwhileWins() async {
        let (updates, continuation) = AsyncThrowingStream<QueuedSaveProgress, any Error>.makeStream()
        let store = makeStore(updates: updates)
        let other = SavedItem(title: "Other", content: "Body")

        await store.send(.sharedSaveOpened(UUID(5)))
        await store.send(.library(.openItem(other))) {
            $0.sharedSaveToOpen = nil
        }
        continuation.yield(.saved(itemID: UUID(2)))
        await store.receive(.sharedSaveProgressed(.saved(itemID: UUID(2))))
        #expect(store.state.reader?.itemID == other.id)
        await store.skipInFlightEffects(strict: false)
    }

    @Test
    @MainActor
    func leavingTheAppStopsWaiting() async {
        let (updates, _) = AsyncThrowingStream<QueuedSaveProgress, any Error>.makeStream()
        let store = makeStore(updates: updates)
        await store.send(.sharedSaveOpened(UUID(5)))
        await store.send(.sceneDidEnterBackground) {
            $0.sharedSaveToOpen = nil
        }
        await store.skipInFlightEffects(strict: false)
    }

    /// The link is delivered before the scene is active again.
    @Test
    @MainActor
    func aLinkThatArrivesBeforeTheActivationIsFollowedAfterIt() async {
        var state = AppFeature.State()
        state.isSceneInBackground = true
        let (updates, continuation) = AsyncThrowingStream<QueuedSaveProgress, any Error>.makeStream()
        continuation.yield(.saved(itemID: UUID(2)))
        let store = makeStore(updates: updates, state: state)

        await store.send(.sharedSaveOpened(UUID(5)))
        #expect(store.state.reader == nil)
        await store.send(.sceneDidBecomeActive)
        await store.receive(.sharedSaveProgressed(.saved(itemID: UUID(2))))
        #expect(store.state.reader?.itemID == UUID(2))
        await store.skipInFlightEffects(strict: false)
    }
}
