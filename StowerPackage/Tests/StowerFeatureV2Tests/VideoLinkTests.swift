import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// A link in a newsletter leads to the newsletter's own server, which sends
/// the reader on. That it is a YouTube video shows only on the way there.
@MainActor
@Suite(.serialized, .dependencies { $0.controlRepositoryWrites() })
struct VideoLinkTests {
    nonisolated private static let video = "https://www.youtube.com/watch?v=UyCY_q9NUEo&t=60s"

    nonisolated private static func stop(head: String = "", body: String = "") -> LocalSite.Page {
        LocalSite.Page(body: "<!doctype html><html><head><title>One moment</title>\(head)</head><body>\(body)</body></html>")
    }

    /// Answers without asking YouTube for anything.
    private static let youTube = YouTubeIngestionClient.make(
        fetch: { _ in throw URLError(.notConnectedToInternet) },
        downloadImage: { _ in throw URLError(.notConnectedToInternet) },
        imageStorageDirectory: FileManager.default.temporaryDirectory
    )

    @Test(
        .timeLimit(.minutes(1)),
        arguments: [
            LocalSite.Page(status: "302 Found", headers: ["Location: \(video)"]),
            stop(head: #"<meta http-equiv="refresh" content="0; url=\#(video)">"#),
            stop(body: "<p>Taking you there.</p><script>location.replace('\(video)')</script>"),
            stop(body: "<p>Taking you there.</p><script>setTimeout(() => location.replace('\(video)'), 300)</script>"),
        ]
    )
    func aLinkThatLeadsToAVideoSavesTheVideo(page: LocalSite.Page) async throws {
        let site = try LocalSite(["/c/abc": page])
        defer { site.stop() }
        let link = try await site.start().appending(path: "c/abc")

        let result = try await withDependencies {
            $0.urlSession = .shared
            $0.webArticleCaptureClient = .live
            $0.youTubeIngestionClient = Self.youTube
        } operation: {
            try await URLIngestionClient.live.ingest(link)
        }

        #expect(result.webCapture == nil)
        #expect(result.renderFormat == .structuredV1)
        #expect(result.sourceURL == link.absoluteString)
        #expect(result.canonicalURL == "https://www.youtube.com/watch?v=UyCY_q9NUEo")
        guard case .video(let media) = result.document.blocks.first else {
            Issue.record("The video is not what the article opens with.")
            return
        }
        #expect(media.providerVideoID == "UyCY_q9NUEo")
        #expect(media.sourceURL == Self.video)
    }

    @Test
    func theTextOfAVideoPageIsNotShownWhileTheVideoIsSaved() async throws {
        let paragraph = "<p>One of the world’s largest libraries closed its doors this week, and nobody can say quite why it did.</p>"
        let html = "<html><head><title>Video</title></head><body><article>\(String(repeating: paragraph, count: 12))</article></body></html>"
        let link = try #require(URL(string: "https://news.example.com/c/abc"))
        func text(from finalURL: URL) async throws -> IngestionResult? {
            try await ReadableTextClient.readableText(
                staged: StagedPageStore.Page(html: Data(html.utf8), finalURL: finalURL, textEncodingName: "utf-8"),
                sourceURL: link
            )
        }

        #expect(try await text(from: link) != nil)
        #expect(try await text(from: #require(URL(string: Self.video))) == nil)
    }

    /// Pages were saved as articles before links like this were recognised,
    /// and Refresh has to replace what the reader shows.
    @Test
    func refreshingAVideoSavedAsAPageReplacesThePage() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        let link = try #require(URL(string: "https://news.example.com/c/\(UUID().uuidString)"))
        var page = IngestionResult.sharedText("Chapters\n\nSuspicious closure")
        page.sourceURL = link.absoluteString
        page.canonicalURL = "https://www.youtube.com/watch?v=UyCY_q9NUEo"
        let item = try await repository.createItemFromIngestion(page)
        defer { try? FileManager.default.removeItem(at: AssetArchiver.archiveDirectory(for: item.id)) }

        let captureID = UUID()
        let bytes = Data("capture".utf8)
        try await repository.saveArticleCapture(
            WebCaptureManifest(
                itemID: item.id,
                captureID: captureID,
                sha256: ArticleCapturePackage.sha256(bytes),
                byteCount: bytes.count,
                chunkCount: 0
            ),
            []
        )
        try await repository.markArticleCaptureInstalled(item.id, captureID, 1)
        let directory = ArticleCapturePackage.captureDirectory(for: item.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: directory.appending(path: "reader.webarchive"))
        let itemStorage = ItemStorageClient.live(database: database)
        let store = InMemoryCloudAssetStore()
        let uploaded = AssetManifest(
            id: UUID(),
            itemID: item.id,
            kind: .capture,
            recordName: "capture-record",
            sha256: ArticleCapturePackage.sha256(bytes),
            byteCount: bytes.count,
            originalFilename: "capture.zip"
        )
        try await itemStorage.upsertManifest(uploaded)

        let refreshed = try await withDependencies {
            $0.stowerRepository = repository
            $0.itemStorageClient = itemStorage
            $0.cloudAssetClient = store.client
            $0.urlIngestionClient = URLIngestionClient { url in
                try await URLIngestionClient.articleOrVideo(from: url) {
                    throw try #require(VideoLinkError(URL(string: Self.video)))
                }
            }
            $0.youTubeIngestionClient = Self.youTube
        } operation: {
            try await ArticleSaveClient.live.refresh(item.id, link)
        }

        #expect(refreshed.item.id == item.id)
        #expect(refreshed.item.captureVersion == 0)
        #expect(refreshed.state == .ready)
        #expect(try await repository.loadArticleCapture(item.id) == nil)
        #expect(try await itemStorage.manifest(item.id, .capture) == nil)
        #expect(await store.deletedRecordNames == ["capture-record"])
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        let document = try #require(try await repository.loadReaderDocument(item.id))
        guard case .video = document.blocks.first else {
            Issue.record("The refreshed article does not open with the video.")
            return
        }
    }

    @Test
    func removingACaptureThatIsNotThereChangesNothing() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        let item = try await repository.createItemFromIngestion(.sharedText("No capture"))
        let before = try await repository.loadItem(item.id)

        #expect(try await repository.removeArticleCapture(item.id) == false)
        let after = try await repository.loadItem(item.id)
        expectNoDifference(after, before)
    }
}
