import Foundation
import StowerData
@testable import StowerFeature
import Testing

/// Putting an article's headings back and taking a site's furniture out
/// happen to the same page as noticing that the site cut the article short.
@MainActor
@Suite(.serialized)
struct FormattingAndNoticesTests {
    private static let html: String = {
        let paragraphs = (1...8).map {
            "<p>Day \($0) of the survey: the keeper wrote down the height of the tide each morning, and the notebooks filled a wall.</p>"
        }
        return """
            <!doctype html><html><head><title>Tide notebooks: what forty years of records say | Harbour News</title>
            <meta property="og:title" content="Tide notebooks: what forty years of records say">
            <meta property="og:site_name" content="Harbour News"></head>
            <body><main><article><h1>The keeper who measured every tide</h1>
            <div class="body">\(paragraphs.prefix(4).joined())
            <div class="section-title"><h2>The bridge</h2></div>
            \(paragraphs.suffix(4).joined())
            <div class="cta"><h2>This post is for paid members only</h2><a href="/membership">Subscribe</a>
            <div>Already have an account? <a href="/signin">Sign in</a></div></div>
            </div></article></main></body></html>
            """
    }()

    @Test(.timeLimit(.minutes(1)))
    func aCutShortArticleKeepsItsHeadingsAndItsHeadlineFromFirstTextToFullCopy() async throws {
        let site = try LocalSite(["/post": LocalSite.Page(body: Self.html)])
        defer { site.stop() }
        let url = try await site.start().appending(path: "post")

        let first = try #require(try await ReadableTextClient.readableText(html: Self.html, sourceURL: url, finalURL: url))
        let captured = try await WebArticleCaptureClient.live.capture(url)
        try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent())

        #expect(first.title == "The keeper who measured every tide")
        #expect(captured.ingestion.title == first.title)
        let headings = captured.ingestion.document.blocks.compactMap { block -> [ReaderInline]? in
            guard case let .heading(_, inlines) = block else { return nil }
            return inlines
        }
        #expect(headings == [[.text("The bridge")]])
        #expect(!captured.ingestion.plainText.contains("Already have an account"))
        #expect(captured.ingestion.processingError == MembersOnlyWall.partialArticleWarning)
    }
}
