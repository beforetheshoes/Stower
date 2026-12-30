import CustomDump
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// Saving an article the library already has must not cost the reader the
/// copy they have or what they did with it.
@Suite(.dependencies { $0.controlRepositoryWrites() })
struct SavedArticleProtectionTests {
    private let source = "https://example.com/post?utm_source=share"
    private let database: any DatabaseWriter
    private let repository: StowerRepository

    init() throws {
        database = try StowerDatabase.makeDatabase()
        repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
    }

    private func result(
        url: String? = "https://example.com/post?utm_source=share",
        canonical: String? = "https://example.com/post",
        state: ProcessingState = .ready,
        body: String = "The text of the post.",
        capture: WebCaptureArtifact? = nil
    ) -> IngestionResult {
        IngestionResult(
            title: "A Post",
            sourceURL: url,
            canonicalURL: canonical,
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
            embeds: [],
            webCapture: capture
        )
    }

    private func text(of itemID: UUID) async throws -> String? {
        try await repository.loadItem(itemID)?.content
    }

    /// Reads an article: starred, read, some way in, and tagged.
    private func use(_ itemID: UUID) async throws -> StowerData.Tag {
        try await repository.setStarred(itemID, true)
        try await repository.saveReadingProgress(itemID, 3)
        try await repository.setReadStatus(itemID, true)
        let tag = try await repository.createTag("Kept", nil)
        try await repository.addTag(itemID, tag.id)
        return tag
    }

    // MARK: - Left alone

    @Test
    func anArticleKnownOnlyByWhatItsPageSaysIsLeftAlone() async throws {
        // Another address of the same article, which only the page can tell.
        let item = try await repository.createItemFromIngestion(result())
        let tag = try await use(item.id)
        let before = try await repository.loadItem(item.id)
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("saved-again-\(UUID())")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let package = staging.appendingPathComponent("capture.zip")
        try Data("package".utf8).write(to: package)
        let artifact = WebCaptureArtifact(
            captureID: UUID(5),
            stagedPackageURL: package,
            sha256: "",
            byteCount: 7,
            completeness: .complete
        )
        let elsewhere = "https://m.example.com/p/1"
        try await repository.enqueueIngestionJob(.url, elsewhere)

        try await drainIngestionQueue(of: repository) { _ in
            result(url: elsewhere, body: "Saved again.", capture: artifact)
        }

        #expect(try await repository.fetchLibrary(.all).map(\.id) == [item.id])
        #expect(try await repository.loadItem(item.id) == before)
        #expect(try await repository.fetchTagIDs(item.id) == [tag.id])
        #expect(try await repository.fetchFailedIngestionJobs().isEmpty)
        // Nothing keeps the copy that was not needed.
        #expect(try await repository.loadArticleCapture(item.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test
    func aFileImportedAgainIsLeftAlone() async throws {
        let file = result(url: nil, canonical: "pdf-sha256:abc")
        let item = try await repository.createItemFromIngestion(file)
        _ = try await use(item.id)
        let before = try await repository.loadItem(item.id)

        let again = try await repository.createItemFromIngestion(file)

        #expect(again == before)
        #expect(try await repository.loadItem(item.id) == before)
    }

    @Test
    func itsTextIsNotFetchedAheadOfTheQueue() async throws {
        let item = try await repository.createItemFromIngestion(result())
        let url = try #require(URL(string: source))

        let text = try await withDependencies {
            $0.stowerRepository = repository
            $0.readableTextClient.fetch = { _ in
                Issue.record("An article that is already saved is not fetched again.")
                return nil
            }
        } operation: {
            try await ArticleSaveClient.live.saveReadableText(url)
        }

        #expect(text == nil)
        #expect(try await repository.fetchLibrary(.all).map(\.id) == [item.id])
    }

    @Test
    func anArticleWhoseCopyIsStillComingFromICloudIsLeftToIt() async throws {
        let id = StowerRepository.stableItemID(from: "https://example.com/post")
        try await database.write { [source] db in
            try SavedItemSyncTable.insert {
                SavedItemSyncTable(id: id, title: "A Post", sourceURL: source, isStarred: true)
            }
            .execute(db)
            try SavedArticleCaptureSyncTable.insert {
                SavedArticleCaptureSyncTable(id: UUID(8), itemID: id, captureID: UUID(9))
            }
            .execute(db)
        }
        try await repository.enqueueIngestionJob(.url, source)

        try await drainIngestionQueue(of: repository) { _ in
            Issue.record("Its copy is in iCloud already.")
            return result()
        }

        #expect(try await repository.loadItem(id)?.isStarred == true)
    }

    // MARK: - Still captured

    @Test(arguments: [ProcessingState.partial, .failed])
    func anIncompleteArticleIsCapturedAndKeepsWhatTheReaderDid(state: ProcessingState) async throws {
        let item = try await repository.createItemFromIngestion(result(state: state, body: "Part of it."))
        let tag = try await use(item.id)
        let before = try #require(try await repository.loadItem(item.id))
        try await repository.enqueueIngestionJob(.url, source)

        try await drainIngestionQueue(of: repository) { _ in result(body: "All of it.") }

        #expect(try await repository.fetchLibrary(.all).map(\.id) == [item.id])
        let after = try #require(try await repository.loadItem(item.id))
        #expect(after.processingState == .ready)
        #expect(after.content == "All of it.")
        #expect(after.isStarred)
        #expect(after.isRead)
        #expect(after.lastReadBlockIndex == before.lastReadBlockIndex)
        #expect(after.createdAt == before.createdAt)
        #expect(try await repository.fetchTagIDs(item.id) == [tag.id])
    }

    @Test
    func anArticleWithNoCopyAnywhereIsCapturedAndKeepsItsStar() async throws {
        let id = StowerRepository.stableItemID(from: "https://example.com/post")
        let saved = Date(timeIntervalSince1970: 100)
        try await database.write { [source] db in
            try SavedItemSyncTable.insert {
                SavedItemSyncTable(id: id, title: "A Post", sourceURL: source, createdAt: saved, isStarred: true)
            }
            .execute(db)
        }
        try await repository.enqueueIngestionJob(.url, source)

        try await drainIngestionQueue(of: repository) { _ in result(body: "The captured text.") }

        let item = try #require(try await repository.loadItem(id))
        #expect(item.isStarred)
        #expect(item.createdAt == saved)
        #expect(item.content == "The captured text.")
    }

    @Test
    func refreshStillReplacesTheArticle() async throws {
        let item = try await repository.createItemFromIngestion(result())
        _ = try await use(item.id)
        let url = try #require(URL(string: source))

        _ = try await withDependencies {
            $0.stowerRepository = repository
            $0.urlIngestionClient = URLIngestionClient { _ in result(body: "The page as it is now.") }
        } operation: {
            try await ArticleSaveClient.live.refresh(item.id, url)
        }

        #expect(try await text(of: item.id) == "The page as it is now.")
        #expect(try await repository.loadItem(item.id)?.isStarred == true)
    }

    @Test
    func savingADeletedArticleBringsItBack() async throws {
        let item = try await repository.createItemFromIngestion(result())
        try await repository.deleteItem(item.id)
        try await repository.enqueueIngestionJob(.url, source)

        try await drainIngestionQueue(of: repository) { _ in result(body: "Saved again.") }

        #expect(try await repository.fetchLibrary(.recentlyDeleted).isEmpty)
        #expect(try await repository.fetchLibrary(.all).map(\.id) == [item.id])
        #expect(try await text(of: item.id) == "Saved again.")
    }

    // MARK: - Cut short

    @Test(arguments: [true, false])
    func aSaveCutShortBeforeItsCopyWasInPlaceIsFinished(retried: Bool) async throws {
        // The article was written, and the app quit before the page itself
        // was installed.
        let jobID = try await repository.enqueueSave(.url, source)
        _ = try await repository.claimNextIngestionJob(Date(timeIntervalSince1970: 1_700_001_000))
        let item = try await QueuedSave.$jobID.withValue(jobID) {
            try await repository.createItemFromIngestion(result())
        }
        try await repository.setStarred(item.id, true)
        if retried {
            try await repository.releaseIngestionJobs([jobID])
        } else {
            // It failed for good, and the reader saves the article again.
            for _ in 0..<3 {
                try await repository.failIngestionJob(jobID, "No space left.", Date(timeIntervalSince1970: 1_700_001_000))
                _ = try await repository.claimNextIngestionJob(Date(timeIntervalSince1970: 1_700_001_000))
            }
            #expect(try await repository.fetchFailedIngestionJobs().map(\.id) == [jobID])
            #expect(try await repository.enqueueSave(.url, source) != jobID)
        }

        try await drainIngestionQueue(of: repository) { _ in result(body: "The whole page.") }

        #expect(try await text(of: item.id) == "The whole page.")
        #expect(try await repository.loadItem(item.id)?.isStarred == true)
    }

    @Test
    func aSaveCutShortAfterFindingTheArticleDoesNotFetchIt() async throws {
        let item = try await repository.createItemFromIngestion(result())
        let jobID = try await repository.enqueueSave(.url, source)
        _ = try await repository.claimNextIngestionJob(Date(timeIntervalSince1970: 1_700_001_000))
        let kept = try await QueuedSave.$jobID.withValue(jobID) {
            try await repository.keepSavedArticle(source, nil)
        }
        #expect(kept?.id == item.id)
        // The app quits here.
        try await repository.releaseIngestionJobs([jobID])

        try await drainIngestionQueue(of: repository) { _ in
            Issue.record("An article that is already saved is not fetched again.")
            return result(body: "Saved again.")
        }

        #expect(try await text(of: item.id) == "The text of the post.")
    }
}
