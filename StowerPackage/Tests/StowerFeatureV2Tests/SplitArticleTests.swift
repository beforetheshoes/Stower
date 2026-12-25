import Foundation
@testable import StowerFeature
import SwiftSoup
import Testing

/// Articles set in more than one box, of which Readability returns one.
@Suite
struct SplitArticleTests {
    private let sourceURL = URL(string: "https://www.example.com/story")!
    /// Most of the opening an article is recognised by.
    private static let credit = """
        <p>https://www.example.org/detail/news-photo/massachusetts-lawmakers-hold-a-hearing-regarding-the-states-\
        news-photo/1229089385?phrase=right%20to%20repair%20&amp;popup=true</p>
        """

    private static func prose(_ word: String) -> String {
        """
        <p>The \(word) paragraph of the story, which is long enough to be taken for prose, says so, and then carries on for a \
        while longer to be sure of it.</p><p>After the \(word) comes another one, which is just as long as it was, and which has \
        nothing to add but its length and a comma or two.</p>
        """
    }

    private static func box(_ content: String, name: String = "post-content wide") -> String {
        "<div class='outer'><div class='column'><div class='\(name)'>\(content)</div></div></div>"
    }

    private func text(_ body: String, readable: String) throws -> String {
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: "<html><head><title>A story</title></head><body class='comments-open'>\(body)</body></html>",
            sourceURL: sourceURL,
            readability: MozillaReadabilityResult(
                title: "A story",
                content: "<div>\(readable)</div>",
                // Readability joins the blocks without a space.
                textContent: try SwiftSoup.parse(readable).select("p").array().map { try $0.text() }.joined()
            )
        )
        return try SwiftSoup.parse(extraction.readerHTML).select("#stower-reader-article").text()
    }

    @Test(arguments: ["article", "section"])
    func everyBoxOfTheArticleIsKept(container: String) throws {
        let photo = "<figure><img src='https://www.example.com/own.jpg'><figcaption>A hearing.</figcaption></figure>"
        let second = Self.credit + Self.prose("second")
        let text = try text(
            "<\(container)>\(Self.box(Self.prose("first")))\(photo)\(Self.box(second))</\(container)>",
            readable: second
        )
        for part in ["The first paragraph", "A hearing.", "The second paragraph"] {
            #expect(text.contains(part))
        }
    }

    @Test(arguments: [
        // Comments, in boxes of the same name.
        "<div id='comments'>\(box(prose("other")))</div>",
        "<aside>\(box(prose("other")))</aside>",
        // Boxes of another name.
        box(prose("other"), name: "promotion"),
        // Not much of anything.
        box("<p>The other one is short.</p>"),
    ])
    func whatIsNotTheArticleIsNotBroughtBack(other: String) throws {
        let readable = Self.credit + Self.prose("only")
        let text = try text("<section>\(Self.box(readable))\(other)</section>", readable: readable)
        #expect(text.contains("The only paragraph"))
        #expect(!text.contains("The other"))
    }

    /// Some sites put the next article below the one being read.
    @Test(arguments: ["article", "section"])
    func theNextArticleOnThePageIsNotPartOfThisOne(container: String) throws {
        let readable = Self.credit + Self.prose("only")
        let text = try text(
            "<main><\(container)><h1>A story</h1>\(Self.box(readable))</\(container)>"
                + "<\(container)><h1>Another story</h1>\(Self.box(Self.prose("other")))</\(container)></main>",
            readable: readable
        )
        #expect(text.contains("The only paragraph"))
        #expect(!text.contains("The other"))
    }
}
