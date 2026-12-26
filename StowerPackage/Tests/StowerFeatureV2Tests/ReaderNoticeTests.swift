import ComposableArchitecture
import CustomDump
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// The notice above an article that could not be saved whole.
@Suite(.dependencies { $0.controlRepositoryWrites() })
@MainActor
struct ReaderNoticeTests {
    private let warning = "Some images had not finished loading when the page was saved."

    private func ingestion(error: String?) -> IngestionResult {
        var result = IngestionResult.sharedText("The text of the article.")
        result.processingState = .partial
        result.processingError = error
        return result
    }

    private func makeRepository() throws -> (any DatabaseWriter, StowerRepository) {
        let database = try StowerDatabase.makeDatabase()
        return (database, StowerRepository.live(database: database, cloudSyncClient: .noop))
    }

    /// Opens the article as the library does, and waits for its notice.
    private func open(_ item: SavedItem, in repository: StowerRepository) async -> TestStoreOf<ReaderFeature> {
        let store = TestStore(initialState: ReaderFeature.State(item: item)) {
            ReaderFeature()
        } withDependencies: {
            $0.stowerRepository = repository
            $0.stowerRepository.contentStatusUpdates = { _ in AsyncThrowingStream { $0.finish() } }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)
        await store.send(.load)
        if item.processingState == .partial { await store.receive(\.noticeLoaded) }
        return store
    }

    @Test
    func aClosedNoticeStaysClosedForThatArticle() async throws {
        let (_, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(ingestion(error: warning))
        let other = try await repository.createItemFromIngestion(ingestion(error: warning))

        let first = await open(item, in: repository)
        expectNoDifference(first.state.notice, ReaderNotice(message: warning))
        await first.send(.noticeCloseButtonTapped) { $0.notice?.isDismissed = true }
        await first.finish()

        let second = await open(item, in: repository)
        expectNoDifference(second.state.notice, ReaderNotice(message: warning, isDismissed: true))
        await second.finish()

        let elsewhere = await open(other, in: repository)
        expectNoDifference(elsewhere.state.notice, ReaderNotice(message: warning))
        await elsewhere.finish()
    }

    @Test
    func anotherProblemIsReportedAfterTheFirstWasClosed() async throws {
        let (_, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(ingestion(error: warning))
        try await repository.dismissNotice(item.id, warning)

        _ = try await repository.updateItemFromIngestion(item.id, ingestion(error: warning))
        let same = try #require(try await repository.loadItem(item.id))
        let unchanged = await open(same, in: repository)
        #expect(unchanged.state.notice?.isDismissed == true)
        await unchanged.finish()

        _ = try await repository.updateItemFromIngestion(item.id, ingestion(error: "This article is for members only."))
        let refreshed = try #require(try await repository.loadItem(item.id))
        let changed = await open(refreshed, in: repository)
        expectNoDifference(changed.state.notice, ReaderNotice(message: "This article is for members only."))
        await changed.finish()
    }

    @Test
    func aCompleteRefreshTakesTheNoticeAway() async throws {
        let (_, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(ingestion(error: warning))
        let store = await open(item, in: repository)

        var complete = item
        complete.processingState = .ready
        complete.processingError = nil
        await store.send(.retryFinished(complete))
        await store.receive(\.load)
        #expect(store.state.notice == nil)
        await store.finish()
    }

    /// The page an article was captured from is shown before its text, which
    /// hid that the text on screen stayed the old one without a capture.
    @Test
    func aRefreshShowsWhatItSaved() async throws {
        let (_, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(ingestion(error: warning))
        let store = await open(item, in: repository)
        var result = ingestion(error: nil)
        result.document.blocks = [.paragraph([.text("What the refresh found.")])]
        let refreshed = try #require(try await repository.updateItemFromIngestion(item.id, result))

        await store.send(.switchRenderMode(.webView))
        await store.send(.retryFinished(refreshed))
        await store.receive(\.load)
        await store.receive(\.loaded)

        #expect(store.state.document?.blocks == result.document.blocks)
        #expect(store.state.effectiveRenderFormat != .webView)
        await store.finish()
    }

    @Test
    func theMenuTellsWhatIsMissingAndRefreshes() async throws {
        let (_, repository) = try makeRepository()
        var item = try await repository.createItemFromIngestion(ingestion(error: warning))
        item.sourceURL = "https://example.com/post"
        try await repository.dismissNotice(item.id, warning)
        let store = await open(item, in: repository)
        let refreshed = LockIsolated(0)
        store.dependencies.articleSaveClient.refresh = { [item] _, _ in
            refreshed.withValue { $0 += 1 }
            return ArticleSaveResult(item: item, state: .partial)
        }

        await store.send(.missingContentButtonTapped)
        expectNoDifference(store.state.alert?.message, TextState(warning))
        await store.send(.alert(.presented(.refreshButtonTapped)))
        await store.receive(\.retryExtractionTapped)
        await store.receive(\.retryFinished)
        #expect(refreshed.value == 1)
        await store.finish()
    }

    @Test
    func deletingAnArticleForgetsItsNotice() async throws {
        let (database, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(ingestion(error: warning))
        try await repository.dismissNotice(item.id, warning)
        #expect(try await database.read { try DismissedNoticeLocalTable.fetchCount($0) } == 1)

        try await repository.permanentlyDelete(item.id)
        #expect(try await database.read { try DismissedNoticeLocalTable.fetchCount($0) } == 0)

        // The reader may still be open on it.
        try await repository.dismissNotice(item.id, warning)
        #expect(try await repository.dismissedNotice(item.id) == nil)
    }

    @Test
    func theNoticeScrollsAwayNoFurtherThanItsHeight() {
        let session = ReaderWebSession()
        session.noticeHeight = 90
        session.pageScrolled(to: -40)
        #expect(session.noticeOffset == 0)
        session.pageScrolled(to: 30)
        #expect(session.noticeOffset == 30)
        session.pageScrolled(to: 4000)
        #expect(session.noticeOffset == 90)
    }
}
