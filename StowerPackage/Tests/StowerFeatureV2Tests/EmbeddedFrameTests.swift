import Foundation
@testable import StowerFeature
import SwiftSoup
import Testing

/// Charts and maps from other sites, which a page shows in a frame. Reader
/// View works without a connection, so they are saved as pictures.
@Suite(.serialized)
struct EmbeddedFrameTests {
    private static func prose(_ words: [String]) -> String {
        words.map { "<p>\($0) the surveyor cut a mark into the wall of the lock house, and measured every height in the valley from it for years.</p>" }
            .joined(separator: "\n")
    }

    /// A chart that is drawn once it can be seen, as most of them are.
    private static let chart = LocalSite.Page(body: """
        <!doctype html><html><head><title>Chart</title><style>body { margin: 0; background: white }</style></head>
        <body><canvas width="400" height="300"></canvas><script>
        const canvas = document.querySelector('canvas');
        new IntersectionObserver(([entry]) => {
          if (!entry.isIntersecting) return;
          requestAnimationFrame(() => {
            const context = canvas.getContext('2d');
            context.fillStyle = 'red'; context.fillRect(0, 0, 400, 270);
            context.fillStyle = 'blue'; context.fillRect(0, 270, 400, 30);
          });
        }).observe(canvas);
        </script></body></html>
        """)

    private struct Saved {
        var ingestion: IngestionResult
        var reader: Document
        var pictures: [String: Data]
    }

    @MainActor
    private func capture(body: String, style: String = "") async throws -> Saved {
        let charts = try LocalSite(["/chart": Self.chart, "/chart?player": Self.chart, "/ads/chart": Self.chart])
        let chartsURL = try await charts.start()
        let article = LocalSite.Page(body: """
            <!doctype html><html><head><title>How the valley was measured</title><style>\(style)</style></head>
            <body><main><h1>How the valley was measured</h1>
            \(body.replacingOccurrences(of: "CHARTS/", with: chartsURL.absoluteString))</main></body></html>
            """)
        let site = try LocalSite(["/": article])
        let address = try await site.start()
        defer {
            site.stop()
            charts.stop()
        }
        let captured = try await WebArticleCaptureSession.capture(address)
        let itemID = UUID()
        defer {
            AssetArchiver.deleteArchive(for: itemID)
            try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent())
        }
        try ArticleCapturePackage.install(captured.artifact, for: itemID)
        let archiveURL = try #require(ArticleCapturePackage.archiveURL(for: itemID, original: false))
        let archive = try #require(
            PropertyListSerialization.propertyList(from: Data(contentsOf: archiveURL), format: nil) as? [String: Any]
        )
        let main = try #require((archive["WebMainResource"] as? [String: Any])?["WebResourceData"] as? Data)
        var pictures = [String: Data]()
        for resource in archive["WebSubresources"] as? [[String: Any]] ?? [] {
            guard let url = resource["WebResourceURL"] as? String else { continue }
            pictures[url] = resource["WebResourceData"] as? Data
        }
        return Saved(
            ingestion: captured.ingestion,
            reader: try SwiftSoup.parse(#require(String(bytes: main, encoding: .utf8))),
            pictures: pictures
        )
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aChartFromAnotherSiteIsSavedAsAPictureWhereItStood() async throws {
        let saved = try await capture(body: """
            \(Self.prose(["One", "Two", "Three"]))
            <iframe title="Heights above the sea" src="CHARTS/chart" width="400" height="300" style="border: 0"></iframe>
            \(Self.prose(["Four", "Five", "Six"]))
            """)
        let images = try saved.reader.select("#stower-reader-article img").array()
        #expect(images.count == 1)
        let image = try #require(images.first)
        #expect(try image.attr("alt") == "Heights above the sea")
        let picture = try #require(saved.pictures[try image.attr("src")])
        #expect(try PictureColors(picture).at(x: 0.5, y: 0.5) == .red)
        #expect(try PictureColors(picture).at(x: 0.5, y: 0.96) == .blue)
        // The live one is a tap away, and is not read out as a caption.
        let link = try #require(try saved.reader.select("figcaption a.stower-embed-source").first())
        #expect(try link.attr("href").hasSuffix("/chart"))
        #expect(!saved.ingestion.plainText.contains("Open interactive version"))
        #expect(try saved.reader.select(".stower-embed-launcher, iframe").isEmpty())
        #expect(saved.ingestion.processingState == .ready, "\(saved.ingestion.processingError ?? "")")
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aChartInAFigureKeepsItsCaption() async throws {
        let saved = try await capture(body: """
            \(Self.prose(["One", "Two", "Three"]))
            <figure><iframe src="CHARTS/chart" width="400" height="300" loading="lazy"></iframe><figcaption>Every lock, by height.</figcaption></figure>
            \(Self.prose(["Four", "Five", "Six"]))
            """)
        #expect(try saved.reader.select("figure").count == 1)
        #expect(try saved.reader.select("figure img").count == 1)
        let caption = try #require(try saved.reader.select("figcaption").first())
        #expect(try caption.text().hasPrefix("Every lock, by height."))
        let captions = saved.ingestion.document.blocks.compactMap { block -> String? in
            guard case .figure(let media) = block else { return nil }
            return media.caption
        }
        #expect(captions == ["Every lock, by height."])
    }

    /// Sites keep a banner at the bottom of the window, over the article.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aBannerAtTheBottomOfTheWindowIsNotInThePicture() async throws {
        let saved = try await capture(
            body: """
                \(Self.prose((1...6).map { "Above\($0)" }))
                <iframe src="CHARTS/chart" width="400" height="300" style="border: 0"></iframe>
                \(Self.prose((1...6).map { "Below\($0)" }))
                <div class="banner">Subscribe today</div>
                """,
            style: "html { scroll-padding-top: 200px } .banner { position: fixed; left: 0; right: 0; bottom: 0; height: 60px; background: green }"
        )
        let image = try #require(try saved.reader.select("#stower-reader-article img").first())
        let colors = try PictureColors(#require(saved.pictures[try image.attr("src")]))
        #expect(colors.at(x: 0.5, y: 0.5) == .red)
        #expect(colors.at(x: 0.5, y: 0.97) == .blue)
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func playersAndAdvertisementsAreNotPhotographed() async throws {
        let saved = try await capture(body: """
            \(Self.prose(["One", "Two", "Three"]))
            <iframe src="CHARTS/chart?player" width="400" height="300" allow="autoplay; encrypted-media"></iframe>
            <iframe src="CHARTS/ads/chart" width="400" height="300"></iframe>
            \(Self.prose(["Four", "Five", "Six"]))
            """)
        #expect(try saved.reader.select("#stower-reader-article img").isEmpty())
    }
}
