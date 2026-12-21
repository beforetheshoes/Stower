import Foundation
@testable import StowerFeature
import SwiftSoup
import Testing
import WebKit

/// An article's text is saved before its page is captured, and the capture
/// titles it with Mozilla Readability's answer. These pin the same answers
/// for the title worked out ahead of it, so the title an article is listed
/// under does not change a few seconds later.
@Suite
struct ReadabilityTitleTests {
    private func title(_ html: String) throws -> String? {
        ReadabilityTitle.title(in: try SwiftSoup.parse(html))
    }

    @Test(arguments: [
        // The site's name comes off the end.
        ("How to Do Great Work | Example Blog", "How to Do Great Work"),
        ("Instapaper - Wikipedia", "Instapaper - Wikipedia"),
        ("A Headline Long Enough to Keep – The Daily Example", "A Headline Long Enough to Keep"),
        // Four words or fewer left: too little to trust, so nothing is cut.
        ("A Long Enough Headline – The Daily Example", "A Long Enough Headline – The Daily Example"),
        // Too short once cut: the site's name came first, so drop that.
        ("Example Blog | A Headline With Several Words", "A Headline With Several Words"),
        // No separator and a sensible length: used as it is.
        ("Fifteen Times to Use It", "Fifteen Times to Use It"),
        ("  Padded   Title  With   Runs of   Space  ", "Padded Title With Runs of Space"),
    ])
    func theSiteNameIsTakenOffThePageTitle(pageTitle: String, expected: String) throws {
        #expect(try title("<title>\(pageTitle)</title><h1>Something Else</h1>") == expected)
    }

    @Test
    func aColonIsOnlyASeparatorWhenNoHeadingCarriesTheWholeTitle() throws {
        #expect(
            try title("<title>Example: The Whole Story of It</title><h1>The Whole Story of It</h1>")
                == "The Whole Story of It"
        )
        #expect(
            try title("<title>Example: The Whole Story of It</title><h1>Example: The Whole Story of It</h1>")
                == "Example: The Whole Story of It"
        )
    }

    @Test
    func aVeryShortPageTitleGivesWayToTheOnlyHeading() throws {
        #expect(try title("<title>Home</title><h1>The Article's Real Headline Goes Here</h1>") == "The Article's Real Headline Goes Here")
        // Two headings: no telling which is the article's.
        #expect(try title("<title>Home</title><h1>One</h1><h1>Two</h1>") == "Home")
    }

    @Test
    func metaTagsComeBeforeThePageTitleInReadabilitysOrder() throws {
        let html = """
            <title>The Page Title in Full | Site</title>
            <meta name="twitter:title" content="Twitter Title">
            <meta property="og:title" content="Open Graph Title">
            """
        #expect(try title(html) == "Open Graph Title")
        #expect(try title(#"<title>The Page Title in Full | Site</title><meta name="twitter:title" content="Twitter Title">"#) == "Twitter Title")
        #expect(try title(#"<title>The Page Title in Full | Site</title><meta name="dc.title" content="Dublin Core">"#) == "Dublin Core")
        #expect(try title(#"<title>The Page Title in Full | Site</title><meta property="og:title" content="">"#) == "The Page Title in Full")
    }

    @Test
    func structuredDataComesFirstAndItsNameWinsUnlessOnlyTheHeadlineMatches() throws {
        func page(_ json: String, title: String = "Instapaper - Wikipedia") -> String {
            """
            <title>\(title)</title>
            <meta property="og:title" content="Open Graph Title">
            <script type="application/ld+json">\(json)</script>
            """
        }
        // Wikipedia: `name` is the article, `headline` a description of it.
        #expect(
            try title(page(#"{"@context":"https://schema.org","@type":"Article","name":"Instapaper","headline":"read later web service and app"}"#))
                == "Instapaper"
        )
        // A site that puts its own name in `name`.
        #expect(
            try title(page(
                #"{"@context":"https://schema.org","@type":"NewsArticle","name":"Aktualne","headline":"The Whole Story of the Thing"}"#,
                title: "The Whole Story of the Thing | Aktualne"
            )) == "The Whole Story of the Thing"
        )
        #expect(
            try title(page(#"{"@context":"https://schema.org","@type":"BlogPosting","headline":"Only a Headline"}"#))
                == "Only a Headline"
        )
        // Found inside a graph.
        #expect(
            try title(page(#"{"@context":"https://schema.org","@graph":[{"@type":"WebSite","name":"Site"},{"@type":"Article","name":"In the Graph"}]}"#))
                == "In the Graph"
        )
    }

    @Test
    func structuredDataThatIsNotAnArticleOrNotSchemaDotOrgIsIgnored() throws {
        let notArticle = #"<title>The Page Title in Full | Site</title><script type="application/ld+json">{"@context":"https://schema.org","@type":"Organization","name":"Site"}</script>"#
        #expect(try title(notArticle) == "The Page Title in Full")
        let otherVocabulary = #"<title>The Page Title in Full | Site</title><script type="application/ld+json">{"@context":"https://example.com","@type":"Article","name":"Elsewhere"}</script>"#
        #expect(try title(otherVocabulary) == "The Page Title in Full")
        let broken = #"<title>The Page Title in Full | Site</title><script type="application/ld+json">{not json</script>"#
        #expect(try title(broken) == "The Page Title in Full")
    }

    /// The rules above are a reading of Readability's source. This runs the
    /// bundled library itself on the same pages and holds the two to the
    /// same answer.
    @Test(arguments: [
        "<title>How to Do Great Work | Example Blog</title>",
        "<title>Instapaper - Wikipedia</title>",
        "<title>A Long Enough Headline – The Daily Example</title>",
        "<title>Example Blog | A Headline With Several Words</title>",
        "<title>Example Blog » Section » A Headline</title>",
        "<title>Example: The Whole Story of It</title>",
        "<title>A Very Long Introduction Before It: Then More</title>",
        "<title>Home</title>",
        "<title>Fifteen Times to Use It</title>",
        #"<title>Page Title | Site</title><meta property="og:title" content="Open Graph Title">"#,
        #"<title>The Page Title in Full | Site</title><meta name="twitter:title" content="Twitter Title">"#,
        #"<title>The Page Title in Full | Site</title><meta name="dc.title" content="Dublin Core">"#,
        #"<title>Instapaper - Wikipedia</title><script type="application/ld+json">{"@context":"https://schema.org","@type":"Article","name":"Instapaper","headline":"read later web service and app"}</script>"#,
        #"<title>The Whole Story of the Thing | Aktualne</title><script type="application/ld+json">{"@context":"https://schema.org","@type":"NewsArticle","name":"Aktualne","headline":"The Whole Story of the Thing"}</script>"#,
        #"<title>The Page Title in Full | Site</title><script type="application/ld+json">{"@context":"https://schema.org","@graph":[{"@type":"WebSite","name":"Site"},{"@type":"Article","name":"In the Graph"}]}</script>"#,
        #"<title>The Page Title in Full | Site</title><script type="application/ld+json">{"@context":"https://schema.org","@type":"Organization","name":"Site"}</script>"#,
        #"<title>The Page Title in Full | Site</title><script type="application/ld+json">[{"@context":"https://schema.org","@type":"BreadcrumbList"},{"@context":"https://schema.org","@type":"BlogPosting","headline":"From a List"}]</script>"#,
    ])
    @MainActor
    func theTitleIsTheOneReadabilityItselfGives(head: String) async throws {
        let paragraphs = (1...6)
            .map { "<p>Paragraph \($0) of the article, with enough words in it to count as prose, and a comma or two, as prose has.</p>" }
            .joined()
        let html = """
            <!doctype html><html><head>\(head)</head>
            <body><article><h1>The Whole Story of It</h1>\(paragraphs)</article></body></html>
            """
        let page = WebPage()
        for try await event in page.load(
            Data(html.utf8),
            mimeType: "text/html",
            characterEncoding: .utf8,
            baseURL: URL(string: "https://example.com/article")!
        ) where event == .finished {
            break
        }
        let source = try #require(MozillaReadabilityResult.scriptSource())
        let fromReadability = try await page.callJavaScript(
            source + "\nreturn new Readability(document.cloneNode(true)).parse().title;"
        ) as? String

        #expect(try title(html) == fromReadability)
    }

    @Test
    func aPageWithNoTitleAtAllHasNone() throws {
        #expect(try title("<p>Just text</p>") == nil)
    }
}
