import Foundation
@testable import StowerFeature
import Testing

@Suite
struct ArticleStandfirstTests {
    private static let article = String(repeating: "The keeper climbed the tower before dawn. ", count: 12)

    private func excerpt(description: String) async throws -> String? {
        let url = try #require(URL(string: "https://example.com/post"))
        let html = """
            <html><head><title>Harbor light</title><meta name="description" content="\(description)"></head>
            <body><article><h1>Harbor light</h1><p>\(Self.article)</p><p>\(Self.article)</p></article></body></html>
            """
        return try await RenderedArticleExtractor
            .extract(
                renderedHTML: html,
                sourceURL: url,
                readability: MozillaReadabilityResult(title: "Harbor light", excerpt: description)
            )
            .indexedResult(sourceURL: url, finalURL: url)
            .excerpt
    }

    @Test
    func thePublishersStandfirstIsTheExcerpt() async throws {
        let standfirst = "A town asks who will mend its lamp, and one woman answers."
        #expect(try await excerpt(description: standfirst) == standfirst)
    }

    @Test
    func anOpeningOfferedAsAStandfirstIsNotOne() async throws {
        let opening = "The keeper climbed the tower before dawn. The keeper climbed"
        let found = try #require(try await excerpt(description: opening))
        #expect(found.count == 220)
    }
}
