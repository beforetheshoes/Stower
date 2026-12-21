import ComposableArchitecture
import CustomDump
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// A save works on the library long after it was queued. The article may
/// have been deleted, refreshed, starred or read by the time it finishes.
@Suite(.dependencies { $0.controlRepositoryWrites() })
struct QueuedSaveTests {
    private let source = "https://example.com/post?utm_source=share"
    private let database: any DatabaseWriter
    private let repository: StowerRepository

    init() throws {
        database = try StowerDatabase.makeDatabase()
        repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
    }

    private func result(
        url: String? = nil,
        canonical: String? = "https://example.com/post",
        body: String = "The text of the post."
    ) -> IngestionResult {
        IngestionResult(
            title: "A Post",
            sourceURL: url ?? source,
            canonicalURL: canonical,
            excerpt: body,
            author: nil,
            publishedAt: nil,
            siteName: "Example",
            heroImageURL: nil,
            readingTimeMinutes: 1,
            hasRichMedia: false,
            renderFormat: .structuredV1,
            processingState: .ready,
            processingError: nil,
            document: ReaderDocument(title: "A Post", blocks: [.paragraph([.text(body)])]),
            plainText: body,
            media: [],
            embeds: []
        )
    }

    /// Runs the import queue with `capture` standing in for the web page.
    private func drain(
        pauses: LockIsolated<[Duration]> = LockIsolated([]),
        capture: @escaping @Sendable (URL) async throws -> IngestionResult
    ) async throws {
        try await withDependencies {
            $0.stowerRepository = repository
            $0.articleSaveClient = .live
            $0.urlIngestionClient = URLIngestionClient(ingest: capture)
            $0.continuousClock = AnyClock(PauseRecordingClock(pauses: pauses))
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
            ) { Date(timeIntervalSince1970: 1_700_001_000) }
        }
    }

    private func jobs() async throws -> [IngestionJobLocalTable] {
        try await database.read { try IngestionJobLocalTable.all.fetchAll($0) }
    }

    // MARK: - Deleting

    @Test(arguments: [true, false])
    func anArticleDeletedWhileItIsBeingSavedStaysDeleted(permanently: Bool) async throws {
        let item = try #require(try await repository.createProvisionalItem(result()))
        try await repository.enqueueIngestionJob(.url, source)

        try await drain { [repository] _ in
            if permanently {
                try await repository.permanentlyDelete(item.id)
            } else {
                try await repository.deleteItem(item.id)
            }
            return result(body: "The captured text.")
        }

        #expect(try await repository.fetchLibrary(.all).isEmpty)
        let trashed = try await repository.fetchLibrary(.recentlyDeleted)
        #expect(trashed.map(\.id) == (permanently ? [] : [item.id]))
        // Neither run again nor reported as a failure.
        #expect(try await jobs().map(\.status) == ["completed"])
    }

    @Test
    func textFetchedAfterTheArticleWasDeletedIsNotSaved() async throws {
        let item = try #require(try await repository.createProvisionalItem(result()))
        try await repository.enqueueIngestionJob(.url, source)
        let jobID = try #require(try await jobs().first?.id)
        try await repository.permanentlyDelete(item.id)

        let late = try await QueuedSave.$jobID.withValue(jobID) {
            try await repository.createProvisionalItem(result())
        }

        #expect(late == nil)
        #expect(try await repository.fetchLibrary(.all).isEmpty)
    }

    @Test
    func anArticleRestoredFromTheTrashDoesNotWaitForACaptureThatIsNotComing() async throws {
        let item = try #require(try await repository.createProvisionalItem(result()))
        try await repository.enqueueIngestionJob(.url, source)

        try await repository.deleteItem(item.id)
        try await repository.restoreFromTrash(item.id)

        let restored = try #require(try await repository.loadItem(item.id))
        #expect(restored.processingState == .partial)
        #expect(restored.processingError != nil)
    }

    @Test
    func deletingAnArticleLeavesOtherSavesQueued() async throws {
        let item = try #require(try await repository.createProvisionalItem(result()))
        try await repository.enqueueIngestionJob(.url, "https://example.com/another")

        try await repository.deleteItem(item.id)

        #expect(try await jobs().map(\.status) == ["queued"])
    }

    // MARK: - Finishing

    @Test
    func aCaptureOfAnArticleTheLibraryAlreadyHasDoesNotLeaveTwo() async throws {
        let existing = try await repository.createItemFromIngestion(
            result(url: "https://example.com/articles/1", canonical: "https://example.com/articles/1")
        )
        let kept = try await repository.createTag("Kept", nil)
        let added = try await repository.createTag("Added", nil)
        try await repository.addTag(existing.id, kept.id)
        // Its plain HTML did not say it was the same article.
        let provisional = try #require(try await repository.createProvisionalItem(result(canonical: nil)))
        #expect(provisional.id != existing.id)
        try await repository.setStarred(provisional.id, true)
        try await repository.saveReadingProgress(provisional.id, 4)
        try await repository.addTag(provisional.id, kept.id)
        try await repository.addTag(provisional.id, added.id)

        let finished = try await repository.createItemFromIngestion(
            result(canonical: "https://example.com/articles/1", body: "The captured text.")
        )

        #expect(finished.id == existing.id)
        #expect(finished.isStarred)
        #expect(finished.lastReadBlockIndex == 4)
        #expect(try await repository.fetchLibrary(.all).map(\.id) == [existing.id])
        #expect(try await Set(repository.fetchTagIDs(existing.id)) == [kept.id, added.id])
        let document = try #require(try await repository.loadReaderDocument(existing.id))
        expectNoDifference(document.blocks, [.paragraph([.text("The captured text.")])])
    }

    @Test
    func refreshingAnArticleThatIsStillBeingSavedKeepsWhatTheReaderDid() async throws {
        try await repository.enqueueIngestionJob(.url, source)
        let item = try #require(try await repository.createProvisionalItem(result()))
        try await repository.setStarred(item.id, true)
        try await repository.saveReadingProgress(item.id, 3)

        // A refresh that fails leaves it known as unfinished.
        try await repository.updateLocalContentStatus(item.id, "downloading", nil)
        #expect(try await repository.loadItem(item.id)?.processingState == .extracting)
        try await repository.updateLocalContentStatus(item.id, "failed", "No connection.")
        #expect(try await repository.loadItem(item.id)?.processingState == .partial)
        // One that succeeds finishes it ahead of the queued save.
        _ = try await repository.updateItemFromIngestion(item.id, result(body: "Refreshed text."))

        try await drain { _ in result(body: "The captured text.") }

        let finished = try #require(try await repository.loadItem(item.id))
        #expect(finished.isStarred)
        #expect(finished.lastReadBlockIndex == 3)
        #expect(finished.processingState == .ready)
        #expect(try await repository.fetchLibrary(.all).count == 1)
    }

    @Test
    func savingAnOlderArticleAgainThroughTheQueueStartsItAfresh() async throws {
        let item = try await repository.createItemFromIngestion(result())
        try await repository.setStarred(item.id, true)
        try await repository.enqueueIngestionJob(.url, source)

        try await drain { _ in result(body: "Saved again.") }

        #expect(try await repository.loadItem(item.id)?.isStarred == false)
    }

    // MARK: - Interruptions

    @Test(arguments: [true, false])
    func aSaveInterruptedOnItsLastAttemptIsReportedOnItsArticle(claimsByKind: Bool) async throws {
        let item = try #require(try await repository.createProvisionalItem(result()))
        let started = Date(timeIntervalSince1970: 1000)
        try await database.write { [source] db in
            try IngestionJobLocalTable.insert {
                IngestionJobLocalTable(
                    id: UUID(900),
                    kind: "url",
                    payload: " \(source)\n",
                    createdAt: started,
                    status: "processing",
                    claimedAt: started,
                    attemptCount: 3
                )
            }
            .execute(db)
        }

        let later = started.addingTimeInterval(3600)
        if claimsByKind {
            #expect(try await repository.claimNextIngestionJobOfKind(.url, later) == nil)
        } else {
            #expect(try await repository.claimNextIngestionJob(later) == nil)
        }

        #expect(try await jobs().map(\.status) == ["failed"])
        let loaded = try #require(try await repository.loadItem(item.id))
        #expect(loaded.processingState == .partial)
        #expect(loaded.processingError?.contains("interrupted") == true)
    }

    // MARK: - No connection

    @Test
    func aSaveThatCannotReachTheNetworkDoesNotHoldUpTheOthers() async throws {
        try await repository.enqueueIngestionJob(.url, "https://unreachable.example/a")
        try await repository.enqueueIngestionJob(.url, "https://example.com/b")
        let events = LockIsolated<[String]>([])
        let pauses = LockIsolated<[Duration]>([])

        try await drain(pauses: pauses) { url in
            events.withValue { $0.append("\(url.lastPathComponent) after \(pauses.value.count) pauses") }
            guard url.host == "example.com" else { throw URLError(.cannotFindHost) }
            return result(url: url.absoluteString, canonical: url.absoluteString)
        }

        expectNoDifference(
            events.value,
            ["a after 0 pauses", "b after 0 pauses", "a after 1 pauses", "a after 2 pauses"]
        )
        #expect(try await Set(jobs().map(\.status)) == ["completed", "failed"])
    }

    @Test
    func savesWaitingForAConnectionAreReleasedWhenTheQueueIsCutShort() async throws {
        try await repository.enqueueIngestionJob(.url, "https://unreachable.example/a")
        let coordinator = IngestionCoordinator { try await $0() }

        await #expect(throws: CancellationError.self) {
            try await withDependencies {
                $0.stowerRepository = repository
                $0.articleSaveClient.save = { _ in throw URLError(.notConnectedToInternet) }
                $0.continuousClock = AnyClock(CancelledClock())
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
                    ingestionCoordinator: coordinator
                ) { Date(timeIntervalSince1970: 1_700_001_000) }
            }
        }

        let interrupted = await coordinator.takeInterrupted()
        #expect(try await interrupted == Set(jobs().map(\.id)))
    }
}

/// A clock whose sleeps are cut short, as they are when the app leaves.
private struct CancelledClock: Clock {
    typealias Instant = PauseRecordingClock.Instant

    var now: Instant { Instant() }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        throw CancellationError()
    }
}
