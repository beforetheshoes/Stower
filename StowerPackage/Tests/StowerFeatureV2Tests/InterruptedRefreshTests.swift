import ComposableArchitecture
import CustomDump
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// Stower quit while an article was being refreshed. Nothing is refreshing it
/// at the next launch, so it must not look as though something were.
@Suite(.dependencies { $0.controlRepositoryWrites() })
struct InterruptedRefreshTests {
    private let before = Date(timeIntervalSince1970: 20_000)
    private let launch = Date(timeIntervalSince1970: 30_000)
    private let source = "https://example.com/post"

    private func result(state: ProcessingState = .ready, error: String? = nil, body: String = "The text.") -> IngestionResult {
        IngestionResult(
            title: "A Post",
            sourceURL: source,
            canonicalURL: source,
            excerpt: body,
            author: nil,
            publishedAt: nil,
            siteName: "Example",
            heroImageURL: nil,
            readingTimeMinutes: 1,
            hasRichMedia: false,
            renderFormat: .structuredV1,
            processingState: state,
            processingError: error,
            document: ReaderDocument(title: "A Post", blocks: [.paragraph([.text(body)])]),
            plainText: body,
            media: [],
            embeds: []
        )
    }

    private func makeRepository() throws -> (any DatabaseWriter, StowerRepository) {
        let database = try StowerDatabase.makeDatabase()
        return (database, StowerRepository.live(database: database, cloudSyncClient: .noop))
    }

    private func at<R: Sendable>(_ date: Date, _ operation: () async throws -> R) async rethrows -> R {
        try await withDependencies { $0.date.now = date } operation: { try await operation() }
    }

    @Test
    func aSavedArticleIsReadyAgainWithItsSavedCopy() async throws {
        let (_, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(result())
        try await at(before) { try await repository.updateLocalContentStatus(item.id, "downloading", nil) }

        #expect(try await repository.settleInterruptedRefreshes(launch) == 1)

        #expect(try await repository.loadItem(item.id)?.processingState == .ready)
        let document = try #require(try await repository.loadReaderDocument(item.id))
        expectNoDifference(document.blocks, [.paragraph([.text("The text.")])])
    }

    @Test
    func anIncompleteArticleStillSaysWhatIsMissing() async throws {
        let (_, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(result(state: .partial, error: "Two images are missing."))
        try await at(before) { try await repository.updateLocalContentStatus(item.id, "downloading", nil) }

        _ = try await repository.settleInterruptedRefreshes(launch)

        let settled = try await repository.loadItem(item.id)
        #expect(settled?.processingState == .partial)
        #expect(settled?.processingError == "Two images are missing.")
    }

    @Test
    func aRefreshStartedSinceTheLaunchKeepsRunning() async throws {
        let (_, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(result())
        try await at(launch.addingTimeInterval(5)) {
            try await repository.updateLocalContentStatus(item.id, "downloading", nil)
        }

        #expect(try await repository.settleInterruptedRefreshes(launch) == 0)

        #expect(try await repository.loadItem(item.id)?.processingState == .extracting)
    }

    @Test
    func anArticleTheQueueWillFinishIsLeftToIt() async throws {
        let (_, repository) = try makeRepository()
        let item = try #require(try await at(before) { try await repository.createProvisionalItem(result()) })
        try await repository.enqueueIngestionJob(.url, source)

        #expect(try await repository.settleInterruptedRefreshes(launch) == 0)

        #expect(try await repository.loadItem(item.id)?.processingState == .extracting)
    }

    @Test
    func anArticleWithOnlyItsTextOffersRefreshAgain() async throws {
        let (_, repository) = try makeRepository()
        let item = try #require(try await at(before) { try await repository.createProvisionalItem(result()) })

        #expect(try await repository.settleInterruptedRefreshes(launch) == 1)

        let settled = try await repository.loadItem(item.id)
        #expect(settled?.processingState == .partial)
        #expect(settled?.processingError == ProvisionalContentStatus.failureMessage("The refresh was interrupted."))
    }

    @Test
    func anInterruptedDownloadCanBeDownloadedAgain() async throws {
        let (database, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(result())
        try await ItemStorageClient.live(database: database).setOffloaded(item.id, true)
        try await at(before) { try await repository.updateLocalContentStatus(item.id, "downloading", nil) }

        _ = try await repository.settleInterruptedRefreshes(launch)

        #expect(try await repository.loadItem(item.id)?.processingState == .queued)
    }
}
