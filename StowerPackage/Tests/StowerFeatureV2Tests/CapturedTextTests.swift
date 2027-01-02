import ComposableArchitecture
import CustomDump
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// An article saved on another device arrives as one package: its pages for
/// the reader, and its text for Listen, search and everything else.
@Suite(.dependencies { $0.controlRepositoryWrites() })
struct CapturedTextTests {
    private let source = "https://example.com/story"
    private let document = ReaderDocument(title: "Story", blocks: [.paragraph([.text("The body of the story.")])])

    private func makeRepository() throws -> (any DatabaseWriter, StowerRepository) {
        let database = try StowerDatabase.makeDatabase()
        return (database, StowerRepository.live(database: database, cloudSyncClient: .noop))
    }

    /// An article as sync delivers it: its row and its capture, no content.
    private func syncedArticle(
        in database: any DatabaseWriter,
        repository: StowerRepository,
        completeness: WebCaptureCompleteness = .complete
    ) async throws -> UUID {
        let source = self.source
        // Files are shared by all tests, so these IDs have to be their own.
        let itemID = UUID()
        let now = Date(timeIntervalSince1970: 1000)
        try await database.write { db in
            try SavedItemSyncTable
                .insert {
                    SavedItemSyncTable.Draft(
                        id: itemID,
                        title: "Story",
                        sourceURL: source,
                        createdAt: now,
                        updatedAt: now,
                        isArchived: false
                    )
                }
                .execute(db)
        }
        let artifact = try ArticleCapturePackage.stage(
            captureID: UUID(),
            sourceURL: try #require(URL(string: source)),
            content: ArticleCapturePackage.Content(
                readerArchive: Data("reader".utf8),
                originalArchive: Data("original".utf8),
                document: document,
                plainText: "The body of the story."
            ),
            completeness: completeness,
            warnings: completeness == .partial ? ["Two images are missing."] : []
        )
        defer { try? FileManager.default.removeItem(at: artifact.stagedPackageURL.deletingLastPathComponent()) }
        let (manifest, chunks) = try ArticleCapturePackage.makeChunks(from: artifact, itemID: itemID)
        try await repository.saveArticleCapture(manifest, chunks)
        #expect(try await repository.enqueueHydrationJobsForMissingContent() == 1)
        return itemID
    }

    private func hydrate(_ itemID: UUID, in repository: StowerRepository) async throws {
        let url = try #require(URL(string: source))
        try await repository.updateLocalContentStatus(itemID, "downloading", nil)
        _ = try await withDependencies {
            $0.stowerRepository = repository
        } operation: {
            try await ArticleSaveClient.live.hydrate(itemID, url)
        }
    }

    /// An article installed by a version that left its text in the package.
    private func articleInstalledWithoutText(
        in database: any DatabaseWriter,
        repository: StowerRepository,
        status: String = "available"
    ) async throws -> UUID {
        let itemID = try await syncedArticle(in: database, repository: repository)
        try await hydrate(itemID, in: repository)
        try await database.write { db in
            try SavedItemContentLocalTable
                .find(itemID)
                .update {
                    $0.documentJSON = ""
                    $0.plainText = ""
                    $0.localStatus = status
                }
                .execute(db)
        }
        return itemID
    }

    @Test
    func anArticleFromAnotherDeviceCanBeListenedToAndSearched() async throws {
        let (database, repository) = try makeRepository()
        let itemID = try await syncedArticle(in: database, repository: repository)
        defer { AssetArchiver.deleteArchive(for: itemID) }

        try await hydrate(itemID, in: repository)

        let item = try await repository.loadItem(itemID)
        let loaded = try await repository.loadReaderDocument(itemID)
        expectNoDifference(loaded, document)
        #expect(ReaderSpeechTextBuilder.speechBlocks(item: item, document: loaded).map(\.text) == ["The body of the story."])
        let row = try await database.read { db in try SavedItemContentLocalTable.find(itemID).fetchOne(db) }
        #expect(row?.plainText == "The body of the story.")
        #expect(row?.progressUnitCount == 1)
    }

    /// It used to look as though it were still downloading until the next launch.
    @Test(arguments: [
        (WebCaptureCompleteness.complete, ProcessingState.ready),
        (.partial, .partial),
    ])
    func anArticleFromAnotherDeviceIsFinishedOnceItArrives(
        completeness: WebCaptureCompleteness,
        expected: ProcessingState
    ) async throws {
        let (database, repository) = try makeRepository()
        let itemID = try await syncedArticle(in: database, repository: repository, completeness: completeness)
        defer { AssetArchiver.deleteArchive(for: itemID) }

        try await hydrate(itemID, in: repository)

        #expect(try await repository.loadItem(itemID)?.processingState == expected)
    }

    @MainActor
    @Test
    func openingAnArticleThatArrivedWithoutItsTextBringsItBack() async throws {
        let (database, repository) = try makeRepository()
        let itemID = try await articleInstalledWithoutText(in: database, repository: repository)
        defer { AssetArchiver.deleteArchive(for: itemID) }
        let item = try #require(try await repository.loadItem(itemID))
        let store = TestStore(initialState: ReaderFeature.State(item: item)) {
            ReaderFeature()
        } withDependencies: {
            $0.stowerRepository = repository
            $0.stowerRepository.contentStatusUpdates = { _ in AsyncThrowingStream { $0.finish() } }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.load)
        await store.receive(\.loaded)

        expectNoDifference(store.state.document, document)
        await store.finish()
    }

    @Test
    func articlesInstalledWithoutTheirTextGetItOnce() async throws {
        let (database, repository) = try makeRepository()
        let whole = try await articleInstalledWithoutText(in: database, repository: repository)
        let incomplete = try await articleInstalledWithoutText(in: database, repository: repository, status: "partial")
        let withText = try await repository.createItemFromIngestion(.sharedText("A note."))
        defer { [whole, incomplete].forEach(AssetArchiver.deleteArchive(for:)) }
        #expect(try await Set(repository.fetchItemsMissingCapturedText()) == [whole, incomplete])

        try await CapturedText.recordMissing(in: repository)

        for itemID in [whole, incomplete] {
            let recorded = try await repository.loadReaderDocument(itemID)
            expectNoDifference(recorded, document)
        }
        #expect(try await repository.loadItem(whole)?.processingState == .ready)
        #expect(try await repository.loadItem(incomplete)?.processingState == .partial)
        #expect(try await repository.loadReaderDocument(withText.id)?.blocks == [.paragraph([.text("A note.")])])
        #expect(try await repository.fetchItemsMissingCapturedText().isEmpty)
    }

    @Test
    func anArticleWhoseFilesAreGoneIsLeftAsItIs() async throws {
        let (database, repository) = try makeRepository()
        let itemID = try await articleInstalledWithoutText(in: database, repository: repository)
        AssetArchiver.deleteArchive(for: itemID)

        try await CapturedText.recordMissing(in: repository)

        #expect(try await repository.loadReaderDocument(itemID) == nil)
        #expect(try await repository.loadItem(itemID)?.processingState == .ready)
    }

    @Test
    func textThatIsAlreadyThereIsKept() async throws {
        let (database, repository) = try makeRepository()
        let itemID = try await articleInstalledWithoutText(in: database, repository: repository)
        defer { AssetArchiver.deleteArchive(for: itemID) }
        let kept = ReaderDocument(title: "Story", blocks: [.paragraph([.text("Kept.")])])
        try await repository.saveReaderDocument(itemID, kept, "Kept.")

        try await CapturedText.record(for: itemID, in: repository)

        let row = try await database.read { db in try SavedItemContentLocalTable.find(itemID).fetchOne(db) }
        #expect(row?.plainText == "Kept.")
        let loaded = try await repository.loadReaderDocument(itemID)
        expectNoDifference(loaded, kept)
    }

    /// Articles that arrived from another device without their text get it
    /// at the next launch, not only when they are opened.
    @MainActor
    @Test(.dependencies { try $0.bootstrapStowerDatabase(enableSync: false) })
    func startupLooksForArticlesWithoutTheirText() async {
        let looked = LockIsolated(0)
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.cloudSyncClient = .noop
            $0.stowerRepository.fetchItemsMissingCapturedText = {
                looked.withValue { $0 += 1 }
                return []
            }
            $0.continuousClock = ImmediateClock()
            $0.date.now = Date(timeIntervalSince1970: 1000)
            $0.uuid = .incrementing
            $0.syncDiagnosticsClient = .noop
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(AppFeature.Action.onAppear)
        await store.receive(AppFeature.Action.startupFinished)
        await store.finish()

        #expect(looked.value == 1)
    }
}
