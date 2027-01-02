import ComposableArchitecture
import CustomDump
import DependenciesTestSupport
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// An article opened while it is still being saved turns into its finished
/// capture without being closed and opened again.
@MainActor
@Suite
struct ReaderFinishedCaptureTests {
    private let early = ReaderDocument(
        title: "A Post",
        blocks: ["One", "Two", "Three", "Four"].map { .paragraph([.text($0)]) }
    )
    private let captured = ReaderDocument(
        title: "A Post",
        blocks: ["One", "A caption", "Two", "Three", "Four"].map { .paragraph([.text($0)]) }
    )
    private let item = SavedItem(
        title: "A Post",
        content: "",
        id: UUID(1),
        sourceURL: "https://example.com/post",
        processingState: .extracting
    )

    private func store(
        clock: TestClock<Duration>,
        finished: SavedItem,
        saved: LockIsolated<[Int]> = LockIsolated([])
    ) -> TestStoreOf<ReaderFeature> {
        var state = ReaderFeature.State(item: item)
        state.document = early
        state.currentBlockIndex = 2
        let store = TestStore(initialState: state) {
            ReaderFeature()
        } withDependencies: { [captured] in
            $0.continuousClock = clock
            $0.stowerRepository.loadItem = { _ in finished }
            $0.stowerRepository.loadReaderDocument = { _ in captured }
            $0.stowerRepository.loadSourceHTML = { _ in "<html></html>" }
            $0.readerSpeechClient.start = { _, _ in AsyncThrowingStream { _ in } }
            $0.readerSpeechClient.stop = {}
            $0.stowerRepository.saveReadingProgress = { _, index in saved.withValue { $0.append(index) } }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)
        return store
    }

    private var finishedItem: SavedItem {
        var finished = item
        finished.processingState = .ready
        finished.captureVersion = 1
        finished.title = "A Post, Captured"
        return finished
    }

    @Test
    func theFinishedCaptureReplacesTheTextAndKeepsThePlace() async {
        let clock = TestClock()
        let saved = LockIsolated<[Int]>([])
        let store = store(clock: clock, finished: finishedItem, saved: saved)

        await store.send(.contentStatusChanged(ItemContentStatus(processingState: .extracting, isProvisional: true)))
        // The document is recorded first and the offline copy a moment later.
        await store.send(.contentStatusChanged(ItemContentStatus(processingState: .ready)))
        await clock.advance(by: .milliseconds(500))
        #expect(store.state.document == early)
        await store.send(.contentStatusChanged(ItemContentStatus(processingState: .ready, captureVersion: 1)))
        await clock.advance(by: .seconds(1))

        await store.receive(\.finishedCaptureLoaded)
        #expect(store.state.document == captured)
        #expect(store.state.item?.title == "A Post, Captured")
        #expect(store.state.item?.captureVersion == 1)
        // "Three" is one further down in the capture.
        #expect(store.state.currentBlockIndex == 3)
        #expect(store.state.item?.lastReadBlockIndex == 3)
        await store.finish()
        #expect(saved.value == [3])
    }

    @Test
    func aFailedCaptureIsShownWithoutReplacingTheText() async {
        let store = store(clock: TestClock(), finished: finishedItem)

        await store.send(
            .contentStatusChanged(
                ItemContentStatus(processingState: .partial, processingError: "Only the text.", isProvisional: true)
            )
        )

        #expect(store.state.item?.processingState == .partial)
        #expect(store.state.item?.processingError == "Only the text.")
        #expect(store.state.document == early)
        await store.finish()
    }

    @Test
    func theTextIsNotReplacedWhileItIsBeingReadAloud() async {
        let clock = TestClock()
        let store = store(clock: clock, finished: finishedItem)
        await store.send(.contentStatusChanged(ItemContentStatus(processingState: .extracting, isProvisional: true)))
        let passages = ReaderSpeechTextBuilder.speechBlocks(document: early)
        await store.send(.speech(.listenTapped(blocks: passages, title: "")))
        #expect(store.state.speech.isSpeaking)

        await store.send(.contentStatusChanged(ItemContentStatus(processingState: .ready, captureVersion: 1)))
        await clock.advance(by: .seconds(5))
        #expect(store.state.document == early)

        await store.send(.speech(.stopTapped))
        await clock.advance(by: .seconds(1))
        await store.receive(\.finishedCaptureLoaded)
        #expect(store.state.document == captured)
        await store.finish()
    }

    @Test
    func anArticleThatWasNotBeingSavedIsLeftAlone() async {
        var ready = item
        ready.processingState = .ready
        let store = TestStore(initialState: ReaderFeature.State(item: ready)) { ReaderFeature() }

        await store.send(.contentStatusChanged(ItemContentStatus(processingState: .ready, captureVersion: 2)))
        await store.finish()
    }

    @Test(.dependencies { $0.controlRepositoryWrites() })
    func theRepositoryReportsEachStageOfASave() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        let source = "https://example.com/post"
        let result = IngestionResult(
            title: "A Post",
            sourceURL: source,
            canonicalURL: source,
            excerpt: "Text",
            author: nil,
            publishedAt: nil,
            siteName: nil,
            heroImageURL: nil,
            readingTimeMinutes: 1,
            hasRichMedia: false,
            renderFormat: .structuredV1,
            processingState: .ready,
            processingError: nil,
            document: early,
            plainText: "Text",
            media: [],
            embeds: []
        )
        let provisional = try #require(try await repository.createProvisionalItem(result))
        var updates = repository.contentStatusUpdates(provisional.id).makeAsyncIterator()

        #expect(try await updates.next() == ItemContentStatus(processingState: .extracting, isProvisional: true))
        _ = try await repository.createItemFromIngestion(result)
        #expect(try await updates.next() == ItemContentStatus(processingState: .ready))
        try await repository.markArticleCaptureInstalled(provisional.id, UUID(7), 1)
        #expect(try await updates.next() == ItemContentStatus(processingState: .ready, captureVersion: 1))
    }

    @Test
    func thePlaceIsFoundByWhatThePassageSays() {
        func document(_ texts: [String]) -> ReaderDocument {
            ReaderDocument(
                title: "",
                blocks: texts.map { $0.isEmpty ? .horizontalRule : .paragraph([.text($0)]) }
            )
        }
        let old = document(["A", "B", "", "C", "B"])
        func moved(_ index: Int, _ texts: [String]) -> Int {
            ReaderPositionMapping.index(of: index, in: old, movedTo: document(texts))
        }
        #expect(moved(3, ["A", "x", "y", "B", "", "C"]) == 5)
        // A rule says nothing, so it is placed by the passage before it.
        #expect(moved(2, ["x", "A", "B", "", "C"]) == 3)
        // Of two that say the same, the nearer one.
        #expect(moved(4, ["A", "B", "", "C", "x", "B"]) == 5)
        #expect(moved(3, ["Something", "else"]) == 1)
        #expect(moved(0, ["x", "A"]) == 0)
        #expect(ReaderPositionMapping.index(of: 3, in: nil, movedTo: old) == 3)
    }
}
