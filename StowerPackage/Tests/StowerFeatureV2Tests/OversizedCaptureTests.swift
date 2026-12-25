import Dependencies
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// A capture over the size limit used to fail the whole save, although the
/// text was already in hand.
@Suite(.serialized)
struct OversizedCaptureTests {
    private static let limit = 3 * 1_048_576
    private static let html = "<!doctype html><article><p>The whole article text.</p></article>"

    private func image(_ name: String, _ byteCount: Int) -> WebArchiveFixture.Resource {
        // Random, as a photo is to a compressor.
        var data = Data(count: byteCount)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        return .init(url: "https://example.com/\(name)", mimeType: "image/jpeg", data: data)
    }

    private func install(
        reader: Data,
        original: Data,
        text: String = "The whole article text.",
        blocks: [ReaderBlock] = [.paragraph([.text("The whole article text.")])],
        check: (WebCaptureArtifact, _ reader: Data, _ original: Data) throws -> Void
    ) async throws {
        let itemID = UUID()
        defer { AssetArchiver.deleteArchive(for: itemID) }
        let artifact = try await ArticleCapturePackage.stageFitting(
            captureID: UUID(),
            sourceURL: try #require(URL(string: "https://example.com/post")),
            content: ArticleCapturePackage.Content(
                readerArchive: reader,
                originalArchive: original,
                document: ReaderDocument(title: "Story", blocks: blocks),
                plainText: text
            ),
            completeness: .complete,
            warnings: [],
            byteLimit: Self.limit
        )
        defer { try? FileManager.default.removeItem(at: artifact.stagedPackageURL.deletingLastPathComponent()) }
        #expect(artifact.byteCount <= Self.limit)
        try ArticleCapturePackage.install(artifact, for: itemID)
        #expect(ArticleCapturePackage.metadata(for: itemID)?.warnings == artifact.warnings)
        #expect(ArticleCapturePackage.metadata(for: itemID)?.completeness == artifact.completeness)
        try check(
            artifact,
            Data(contentsOf: try #require(ArticleCapturePackage.archiveURL(for: itemID, original: false))),
            Data(contentsOf: try #require(ArticleCapturePackage.archiveURL(for: itemID, original: true)))
        )
    }

    @Test
    func aCaptureThatFitsIsSavedWhole() async throws {
        let archive = try WebArchiveFixture.archive(html: Self.html, resources: [image("a.jpg", 1_000_000)])
        try await install(reader: archive, original: archive) { artifact, reader, original in
            #expect(artifact.completeness == .complete)
            #expect(artifact.warnings.isEmpty)
            #expect(reader == archive)
            #expect(original == archive)
        }
    }

    @Test
    func theOriginalPageGivesUpItsLargestImagesFirst() async throws {
        let images = [image("small.jpg", 200_000), image("large.jpg", 1_500_000)]
        let archive = try WebArchiveFixture.archive(html: Self.html, resources: images)
        try await install(reader: archive, original: archive) { artifact, reader, original in
            #expect(artifact.completeness == .partial)
            #expect(artifact.warnings == [ArticleCapturePackage.originalTrimmedWarning])
            #expect(reader == archive)
            let kept = try WebArchiveFixture.resources(in: original).map(\.url)
            #expect(kept == ["https://example.com/small.jpg"])
        }
    }

    @Test
    func theReaderKeepsItsTextAndTheImagesThatFit() async throws {
        let images = [image("small.jpg", 200_000), image("huge.jpg", 3_500_000)]
        let archive = try WebArchiveFixture.archive(html: Self.html, resources: images, frame: [image("ad.jpg", 400_000)])
        try await install(reader: archive, original: archive) { artifact, reader, _ in
            #expect(artifact.completeness == .partial)
            #expect(artifact.warnings == [ArticleCapturePackage.readerTrimmedWarning])
            let kept = try WebArchiveFixture.resources(in: reader).map(\.url)
            #expect(kept.contains("https://example.com/small.jpg"))
            #expect(!kept.contains("https://example.com/huge.jpg"))
            #expect(String(bytes: reader, encoding: .isoLatin1)?.contains("The whole article text.") == true)
        }
    }

    @Test
    func imagesWrittenIntoThePageItselfAreGivenUpBeforeItsText() async throws {
        let inline = "data:image/jpeg;base64," + image("inline", 3_500_000).data.base64EncodedString()
        let html = #"<!doctype html><p>The whole article text.</p><img src="\#(inline)"><p>And its end.</p>"#
        let archive = try WebArchiveFixture.archive(html: html)
        let media = MediaDescriptor(kind: .image, sourceURL: inline)
        try await install(
            reader: archive,
            original: archive,
            blocks: [.paragraph([.text("The whole article text.")]), .figure(media: media)]
        ) { artifact, reader, _ in
            #expect(artifact.completeness == .partial)
            let page = try #require(ReaderCaptureArchive.unpackNow(reader)).html
            #expect(page.contains("The whole article text."))
            #expect(page.contains("And its end."))
        }
    }

    @Test
    func aPackageThatCannotBeMadeToFitLeavesNoFilesBehind() async throws {
        let captureID = UUID()
        let sourceURL = try #require(URL(string: "https://example.com/post"))
        let noise = image("noise", Self.limit).data
        await #expect(throws: ArticleCapturePackageError.self) {
            _ = try await ArticleCapturePackage.stageFitting(
                captureID: captureID,
                sourceURL: sourceURL,
                content: ArticleCapturePackage.Content(
                    readerArchive: Data("not an archive".utf8),
                    originalArchive: noise,
                    document: ReaderDocument(title: "Story", blocks: []),
                    plainText: "Text"
                ),
                completeness: .complete,
                warnings: [],
                byteLimit: Self.limit
            )
        }
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("StowerCapture-\(captureID.uuidString)")
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    // MARK: - Refresh

    private static let source = "https://example.com/post"

    private func result(_ text: String, artifact: WebCaptureArtifact? = nil) -> IngestionResult {
        var result = IngestionResult(
            title: "Story",
            sourceURL: Self.source,
            canonicalURL: Self.source,
            excerpt: nil,
            author: nil,
            publishedAt: nil,
            siteName: "Example",
            heroImageURL: nil,
            readingTimeMinutes: 1,
            hasRichMedia: false,
            renderFormat: .structuredV1,
            processingState: artifact?.completeness == .partial ? .partial : .ready,
            processingError: artifact?.warnings.first,
            document: ReaderDocument(title: "Story", blocks: [.paragraph([.text(text)])]),
            plainText: text,
            media: [],
            embeds: []
        )
        result.webCapture = artifact
        return result
    }

    @Test
    func aRefreshThatIsTooLargeStillFinishesAndAFailedOneChangesNothing() async throws {
        let repository = StowerRepository.live(database: try StowerDatabase.makeDatabase(), cloudSyncClient: .noop)
        let item = try await withDependencies {
            $0.date.now = .now
            $0.uuid = UUIDGenerator { UUID() }
        } operation: {
            try await repository.createItemFromIngestion(result("The text that was saved before."))
        }
        defer { AssetArchiver.deleteArchive(for: item.id) }
        let saved = try await repository.loadItem(item.id)
        let url = try #require(URL(string: Self.source))
        let archive = try WebArchiveFixture.archive(html: Self.html, resources: [image("huge.jpg", 3_500_000)])

        await withDependencies {
            $0.stowerRepository = repository
            $0.urlIngestionClient = URLIngestionClient { _ in throw ArticleCapturePackageError.packageTooLarge(1) }
        } operation: {
            await #expect(throws: ArticleCapturePackageError.self) {
                _ = try await ArticleSaveClient.live.refresh(item.id, url)
            }
        }
        #expect(try await repository.loadItem(item.id) == saved)
        #expect(try await repository.loadReaderDocument(item.id)?.blocks == [.paragraph([.text("The text that was saved before.")])])

        let refreshed = try await withDependencies {
            $0.stowerRepository = repository
            $0.date.now = .now
            $0.uuid = UUIDGenerator { UUID() }
            $0.urlIngestionClient = URLIngestionClient { _ in
                let artifact = try await ArticleCapturePackage.stageFitting(
                    captureID: UUID(),
                    sourceURL: url,
                    content: ArticleCapturePackage.Content(
                        readerArchive: archive,
                        originalArchive: archive,
                        document: ReaderDocument(title: "Story", blocks: []),
                        plainText: "The whole article text."
                    ),
                    completeness: .complete,
                    warnings: [],
                    byteLimit: Self.limit
                )
                return self.result("The whole article text.", artifact: artifact)
            }
        } operation: {
            try await ArticleSaveClient.live.refresh(item.id, url)
        }
        #expect(refreshed.state == .partial)
        #expect(refreshed.warnings == [ArticleCapturePackage.readerTrimmedWarning])
        #expect(refreshed.item.id == item.id)
        #expect(ArticleCapturePackage.archiveURL(for: item.id, original: false) != nil)
    }
}
