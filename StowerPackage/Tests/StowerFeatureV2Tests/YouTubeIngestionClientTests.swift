import Foundation
import StowerData
@testable import StowerFeature
import Testing

@Suite
struct YouTubeIngestionClientTests {
    private static let videoID = "dQw4w9WgXcQ"
    private static let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)")!

    private static let oembedJSON = #"""
    {
      "title": "Never Gonna Give You Up",
      "author_name": "Rick Astley",
      "author_url": "https://www.youtube.com/@RickAstleyYT",
      "thumbnail_url": "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg",
      "provider_name": "YouTube",
      "width": 480,
      "height": 270
    }
    """#

    /// HTML fixture containing:
    ///   - an `og:description` meta tag (short fallback)
    ///   - a `ytInitialPlayerResponse` script with a multi-paragraph
    ///     `shortDescription`, which the extractor should prefer
    private static let watchPageHTML = ##"""
    <html>
      <head>
        <meta property="og:description" content="Short og description."/>
      </head>
      <body>
        <script>
          var ytInitialPlayerResponse = {"videoDetails":{"shortDescription":"First paragraph of the full description.\nSecond paragraph — still meaningful.\nThird paragraph with more detail."}};
        </script>
      </body>
    </html>
    """##

    /// Same shape but with `ytInitialPlayerResponse` missing — exercises the
    /// og:description fallback path.
    private static let watchPageHTMLWithoutPlayerResponse = ##"""
    <html>
      <head>
        <meta property="og:description" content="Falls back to og description."/>
      </head>
      <body></body>
    </html>
    """##

    /// Unique scratch directory for cached thumbnails so tests do not clobber
    /// each other or the real Documents/StowerImages folder.
    private static func makeScratchDirectory() -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("stower-yt-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static func makeHTTPResponse(url: URL, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    }

    /// Routes the two fetch kinds (oEmbed and watch page) to fixture data.
    /// Returns 404 for anything else so a regression would surface loudly.
    private static func makeFetch(
        oembedBody: String?,
        watchBody: String?,
        oembedStatus: Int = 200,
        watchStatus: Int = 200
    ) -> @Sendable (URLRequest) async throws -> (Data, URLResponse) {
        { request in
            let urlString = request.url?.absoluteString ?? ""
            if urlString.contains("oembed") {
                let data = oembedBody.map { Data($0.utf8) } ?? Data()
                return (data, makeHTTPResponse(url: request.url!, status: oembedStatus))
            }
            if urlString.contains("/watch") {
                let data = watchBody.map { Data($0.utf8) } ?? Data()
                return (data, makeHTTPResponse(url: request.url!, status: watchStatus))
            }
            return (Data(), makeHTTPResponse(url: request.url!, status: 404))
        }
    }

    // MARK: - Happy path

    @Test
    func ingestPopulatesMetadataCachesThumbnailAndParsesFullDescription() async throws {
        let scratch = Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
        let client = YouTubeIngestionClient.make(
            fetch: Self.makeFetch(oembedBody: Self.oembedJSON, watchBody: Self.watchPageHTML),
            downloadImage: { _ in fakeJPEG },
            imageStorageDirectory: scratch
        )

        let match = YouTubeURLDetector.Match(videoID: Self.videoID, form: .watch)
        let result = try await client.ingest(match, Self.watchURL)

        #expect(result.title == "Never Gonna Give You Up")
        #expect(result.author == "Rick Astley")
        #expect(result.siteName == "YouTube")
        #expect(result.heroImageURL == "https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg")
        #expect(result.processingState == .ready)
        #expect(result.renderFormat == .structuredV1)
        #expect(result.hasRichMedia)

        // Excerpt is the start of the full description, not the title.
        #expect(result.excerpt?.hasPrefix("First paragraph") == true)
        #expect(result.plainText.contains("First paragraph"))
        #expect(result.plainText.contains("Third paragraph"))

        // Media descriptor is well-formed.
        #expect(result.media.count == 1)
        let descriptor = try #require(result.media.first)
        #expect(descriptor.kind == .video)
        #expect(descriptor.providerName == "YouTube")
        #expect(descriptor.providerVideoID == Self.videoID)
        #expect(descriptor.authorName == "Rick Astley")
        #expect(descriptor.caption == "Never Gonna Give You Up")

        // Thumbnail was cached under the scratch directory.
        let posterLocal = try #require(descriptor.posterLocalURL)
        #expect(posterLocal.hasSuffix("yt-\(Self.videoID).jpg"))
        #expect(FileManager.default.fileExists(atPath: posterLocal))

        // Document structure: the video card, then the description with its
        // line breaks kept.
        let blocks = result.document.blocks
        #expect(blocks.count == 2)
        if case .video = blocks[0] {} else {
            Issue.record("expected first block to be .video")
        }
        #expect(blocks.last == .paragraph([
            .text("First paragraph of the full description."),
            .lineBreak,
            .text("Second paragraph — still meaningful."),
            .lineBreak,
            .text("Third paragraph with more detail."),
        ]))
    }

    @Test
    func descriptionKeepsItsGroupsOfLinesAndItsLinks() async throws {
        let scratch = Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let page = ##"""
        <script>var ytInitialPlayerResponse = {"videoDetails":{"shortDescription":"What happened, and why.\n\n0:00 Suspicious closure\n1:00 Corporate partnerships\n\nMore: https://example.com/notes (free)"}};</script>
        """##
        let client = YouTubeIngestionClient.make(
            fetch: Self.makeFetch(oembedBody: Self.oembedJSON, watchBody: page),
            downloadImage: { _ in Data([0xFF, 0xD8, 0xFF]) },
            imageStorageDirectory: scratch
        )

        let result = try await client.ingest(.init(videoID: Self.videoID, form: .watch), Self.watchURL)

        #expect(Array(result.document.blocks.dropFirst()) == [
            .paragraph([.text("What happened, and why.")]),
            .paragraph([.text("0:00 Suspicious closure"), .lineBreak, .text("1:00 Corporate partnerships")]),
            .paragraph([
                .text("More: "),
                .link(label: "https://example.com/notes", url: "https://example.com/notes"),
                .text(" (free)"),
            ]),
        ])
    }

    /// Only videos uploaded in HD have the large thumbnail.
    @Test
    func theSmallThumbnailIsUsedWhenThereIsNoLargeOne() async throws {
        let scratch = Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let client = YouTubeIngestionClient.make(
            fetch: Self.makeFetch(oembedBody: Self.oembedJSON, watchBody: Self.watchPageHTML),
            downloadImage: { url in
                guard !url.path.contains("maxres") else { throw URLError(.badServerResponse) }
                return Data([0xFF, 0xD8, 0xFF])
            },
            imageStorageDirectory: scratch
        )

        let result = try await client.ingest(.init(videoID: Self.videoID, form: .watch), Self.watchURL)

        #expect(result.heroImageURL == "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")
        #expect(result.media.first?.posterLocalURL != nil)
    }

    // MARK: - Falls back to og:description when ytInitialPlayerResponse is absent

    @Test
    func ingestFallsBackToOgDescriptionWhenPlayerResponseMissing() async throws {
        let scratch = Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let client = YouTubeIngestionClient.make(
            fetch: Self.makeFetch(
                oembedBody: Self.oembedJSON,
                watchBody: Self.watchPageHTMLWithoutPlayerResponse
            ),
            downloadImage: { _ in Data([0xFF, 0xD8, 0xFF]) },
            imageStorageDirectory: scratch
        )

        let match = YouTubeURLDetector.Match(videoID: Self.videoID, form: .watch)
        let result = try await client.ingest(match, Self.watchURL)

        #expect(result.title == "Never Gonna Give You Up")
        // og:description becomes the only description paragraph.
        let blocks = result.document.blocks
        #expect(blocks.count == 2)
        if case let .paragraph(inlines) = blocks[1],
           case let .text(text) = inlines.first {
            #expect(text == "Falls back to og description.")
        } else {
            Issue.record("expected paragraph block with og description")
        }
    }

    // MARK: - Both oEmbed and HTML fail → minimal viable item

    @Test
    func ingestFallsBackToMinimalResultWhenBothFetchesThrow() async throws {
        let scratch = Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let client = YouTubeIngestionClient.make(
            fetch: { _ in throw URLError(.notConnectedToInternet) },
            downloadImage: { _ in throw URLError(.notConnectedToInternet) },
            imageStorageDirectory: scratch
        )

        let match = YouTubeURLDetector.Match(videoID: Self.videoID, form: .watch)
        let result = try await client.ingest(match, Self.watchURL)

        #expect(result.title == "YouTube video")
        #expect(result.author == nil)
        #expect(result.processingState == .ready)
        #expect(result.renderFormat == .structuredV1)

        // A single video-card block with the fallback poster URL; no
        // description paragraphs because the watch page was unreachable.
        #expect(result.document.blocks.count == 1)
        let descriptor = try #require(result.media.first)
        #expect(descriptor.providerVideoID == Self.videoID)
        #expect(descriptor.providerName == "YouTube")
        #expect(descriptor.posterLocalURL == nil)
        #expect(descriptor.posterURL == "https://i.ytimg.com/vi/\(Self.videoID)/hqdefault.jpg")
    }

    // MARK: - oEmbed 401 still resolves via HTML path

    @Test
    func ingestStillSucceedsWhenOEmbedReturns401() async throws {
        let scratch = Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let client = YouTubeIngestionClient.make(
            fetch: Self.makeFetch(
                oembedBody: "",
                watchBody: Self.watchPageHTMLWithoutPlayerResponse,
                oembedStatus: 401
            ),
            downloadImage: { _ in Data([0xFF, 0xD8, 0xFF]) },
            imageStorageDirectory: scratch
        )

        let match = YouTubeURLDetector.Match(videoID: Self.videoID, form: .watch)
        let result = try await client.ingest(match, Self.watchURL)

        // Falls back to "YouTube video" from oEmbed, but the HTML
        // description still populated a paragraph block.
        #expect(result.title == "YouTube video")
        #expect(result.document.blocks.count >= 2)
    }
}
