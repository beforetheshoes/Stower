import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// A save that fails is given a fair second chance, and stops being reported
/// once the page has been saved another way.
@Suite(.dependencies { $0.controlRepositoryWrites() })
struct FailedSaveRecoveryTests {
    private let now = Date(timeIntervalSince1970: 30_000)
    private let source = "https://example.com/post"

    private func result(url: String) -> IngestionResult {
        IngestionResult(
            title: "A Post",
            sourceURL: url,
            canonicalURL: url,
            excerpt: "The text of the post.",
            author: nil,
            publishedAt: nil,
            siteName: "Example",
            heroImageURL: nil,
            readingTimeMinutes: 1,
            hasRichMedia: false,
            renderFormat: .structuredV1,
            processingState: .ready,
            processingError: nil,
            document: ReaderDocument(title: "A Post", blocks: [.paragraph([.text("The text of the post.")])]),
            plainText: "The text of the post.",
            media: [],
            embeds: []
        )
    }

    /// Queues a save of `url` and fails it until it is reported.
    private func failSave(of url: String, in repository: StowerRepository) async throws {
        try await repository.enqueueIngestionJob(.url, url)
        while let job = try await repository.claimNextIngestionJob(now) {
            try await repository.failIngestionJob(job.id, "No connection.", now)
        }
    }

    // MARK: - Persistence

    @Test
    func refreshingAnArticleClosesItsFailedSave() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        let item = try await repository.createItemFromIngestion(result(url: source))
        try await failSave(of: source, in: repository)
        try await failSave(of: "https://example.com/another", in: repository)
        #expect(try await repository.fetchFailedIngestionJobs().count == 2)

        _ = try await repository.updateItemFromIngestion(item.id, result(url: source))

        let stillFailed = try await repository.fetchFailedIngestionJobs()
        #expect(stillFailed.map(\.payload) == ["https://example.com/another"])
    }

    @Test
    func aRefreshThatOnlyGotPartOfThePageLeavesTheFailedSaveReported() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        let item = try await repository.createItemFromIngestion(result(url: source))
        try await failSave(of: source, in: repository)
        var partial = result(url: source)
        partial.processingState = .partial
        partial.processingError = "Some pictures could not be saved."

        _ = try await repository.updateItemFromIngestion(item.id, partial)

        #expect(try await repository.fetchFailedIngestionJobs().count == 1)
    }

    // MARK: - Notice

    @MainActor
    @Test
    func theNoticeAboutAFailedSaveGoesOnceARefreshHasSavedThePage() async throws {
        let item = SavedItem(title: "A Post", content: "Body", renderFormat: .structuredV1)
        let failed = IngestionJob(kind: .url, payload: source, status: .failed, attemptCount: 3)
        var state = AppFeature.State()
        state.reader = ReaderFeature.State(item: item, appearance: state.cachedAppearance)
        state.ingestion.failedImports = FailedImport.list(from: [failed])

        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            // The refresh has closed the failed save by the time it reports.
            $0.stowerRepository.fetchFailedIngestionJobs = { [] }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.reader(.presented(.retryFinished(item))))
        await store.receive(\.ingestion.failedImportsLoaded) {
            $0.ingestion.failedImports = []
        }
    }

    // MARK: - Retrying

    @Test
    func aSaveThatCannotReachTheNetworkWaitsBeforeEachFurtherAttempt() async throws {
        let pauses = try await pausesTaken(whenEverySaveThrows: URLError(.cannotFindHost))

        // Two waits for three attempts: none after the last, which would only
        // hold up the saves queued after it.
        #expect(pauses == [IngestionRetry.connectivityPause, IngestionRetry.connectivityPause])
    }

    @Test
    func aSaveThePageItselfRefusesIsRetriedStraightAway() async throws {
        let pauses = try await pausesTaken(whenEverySaveThrows: URLError(.badServerResponse))

        #expect(pauses.isEmpty)
    }

    /// Runs the queue over one save that fails all its attempts, and returns
    /// the waits the queue took between them.
    private func pausesTaken(whenEverySaveThrows error: URLError) async throws -> [Duration] {
        let pauses = LockIsolated<[Duration]>([])
        let attempts = LockIsolated(0)
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        try await repository.enqueueIngestionJob(.url, source)
        try await withDependencies {
            $0.continuousClock = AnyClock(PauseRecordingClock(pauses: pauses))
            $0.articleSaveClient.save = { _ in
                attempts.withValue { $0 += 1 }
                throw error
            }
            $0.stowerRepository = repository
        } operation: {
            @Dependency(\.urlIngestionClient)
            var ingestionClient
            @Dependency(\.pdfIngestionClient)
            var pdfIngestionClient
            @Dependency(\.textIngestionClient)
            var textIngestionClient
            try await processIngestionJobs(
                repository: repository,
                ingestionClient: ingestionClient,
                pdfIngestionClient: pdfIngestionClient,
                textIngestionClient: textIngestionClient,
                ingestionCoordinator: IngestionCoordinator { try await $0() }
            ) { now }
        }
        #expect(attempts.value == IngestionJob.maximumAttempts)
        return pauses.value
    }
}

/// A clock that returns from every sleep at once and keeps a note of how
/// long each one was asked to be.
struct PauseRecordingClock: Clock {
    struct Instant: InstantProtocol {
        var offset: Duration = .zero

        func advanced(by duration: Duration) -> Self {
            Self(offset: offset + duration)
        }

        func duration(to other: Self) -> Duration {
            other.offset - offset
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    let pauses: LockIsolated<[Duration]>

    var now: Instant { Instant() }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try Task.checkCancellation()
        pauses.withValue { $0.append(deadline.offset) }
    }
}
