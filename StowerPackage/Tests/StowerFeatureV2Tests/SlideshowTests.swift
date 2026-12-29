import Foundation
import StowerData
@testable import StowerFeature
import SwiftSoup
import Testing

/// Pictures a site puts inside its controls. A release announcement of
/// Pangolin's had each screenshot in a button that opens it full screen, and
/// most of them in slideshows that hide every slide but one. The captions and
/// "1 / 2" were all that was left of them.
@Suite
struct SlideshowTests {
    private static let filler = String(
        repeating: "<p>Visitors now get a page that explains what happened, and which part of the path is at fault.</p>",
        count: 6
    )

    private func pictures(_ body: String) throws -> (names: [String], article: Element) {
        let html = """
            <!doctype html><html><head><title>A release</title></head>
            <body><article><h1>A release of the thing</h1>\(Self.filler)\(body)\(Self.filler)</article></body></html>
            """
        let source = try #require(URL(string: "https://example.com/news/release"))
        let extraction = try RenderedArticleExtractor.extract(renderedHTML: html, sourceURL: source)
        let article = try #require(try SwiftSoup.parse(extraction.readerHTML).select("#stower-reader-article").first())
        let names = try article.select("img").array().map { try $0.attr("src").components(separatedBy: "/").last ?? "" }
        return (names, article)
    }

    private static func slide(_ name: String, isShown: Bool) -> String {
        """
        <div aria-hidden="\(!isShown)" class="absolute"><button type="button" aria-label="View '\(name)' fullscreen">\
        <img src="/\(name).webp" alt="\(name)" loading="lazy"></button></div>
        """
    }

    private static let controls = """
        <div><button type="button" aria-label="Previous screenshot"><img src="/back.svg" alt="" width="16" height="16"></button>\
        <p aria-live="polite">1<!-- --> / <!-- -->2</p>\
        <button type="button" aria-label="Next screenshot"><img src="/forward.svg" alt="" width="16" height="16"></button></div>
        """

    // MARK: - Buttons

    @Test(arguments: [
        "<button aria-label=\"View 'The panel' fullscreen\"><img src=\"/panel.webp\"></button>",
        "<button><img src=\"/panel.webp\"><span>Click to enlarge</span></button>",
        "<button class=\"zoom\"><picture><source srcset=\"/panel.webp\"><img src=\"/panel.webp\"></picture></button>",
        "<button><img src=\"/panel.webp\" width=\"1200\" height=\"800\"></button>",
        "<button><img src=\"/panel.webp\" data-stower-large=\"1\"></button>",
    ])
    func aPictureThatOpensLargerIsKept(button: String) throws {
        let (names, article) = try pictures("<p>\(button)</p>")
        #expect(names == ["panel.webp"])
        #expect(try article.select("button").isEmpty())
        #expect(try !article.text().contains("enlarge"))
    }

    @Test
    func aFigureInAButtonKeepsItsCaption() throws {
        let (names, article) = try pictures("""
            <button aria-label="Zoom"><figure><img src="/panel.webp"><figcaption>The panel, waiting.</figcaption></figure></button>
            """)
        #expect(names == ["panel.webp"])
        #expect(try article.select("figure figcaption").text() == "The panel, waiting.")
    }

    @Test(arguments: [
        "<button aria-label=\"Close\"><img src=\"/close.png\"></button>",
        "<button aria-label=\"Zoom\"><img src=\"/lens.png\" width=\"24\" height=\"24\"></button>",
        "<button aria-label=\"Enlarge\"><img src=\"/lens.png\" data-stower-size=\"24x24\"></button>",
        "<button aria-label=\"Play video\"><img src=\"/still.jpg\" width=\"1200\" height=\"800\"></button>",
        "<button><img src=\"/other.jpg\" width=\"600\" height=\"400\"><h3>Ten more stories for you</h3></button>",
    ])
    func whatElseIsInAButtonGoesWithIt(button: String) throws {
        #expect(try pictures("<div>\(button)</div>").names.isEmpty)
    }

    // MARK: - Slides

    @Test
    func everySlideIsShownWithoutTheControls() throws {
        let (names, article) = try pictures("""
            <figure role="region" aria-roledescription="carousel"><div>\(Self.slide("one", isShown: true))\
            \(Self.slide("two", isShown: false))</div><figcaption>Not responding</figcaption>\(Self.controls)</figure>
            """)
        #expect(names == ["one.webp", "two.webp"])
        #expect(try article.select("[aria-hidden]").isEmpty())
        #expect(try article.text().contains("Not responding"))
        #expect(try !article.text().contains("1 / 2"))
    }

    @Test(arguments: ["aria-hidden=\"true\"", "inert", "hidden"])
    func aSlideIsKnownByTheOnesNextToIt(marker: String) throws {
        let (names, _) = try pictures("""
            <div><div><img src="/one.jpg"></div><div \(marker)><img src="/two.jpg"></div></div>
            """)
        #expect(names == ["one.jpg", "two.jpg"])
    }

    /// Slideshows that go round hold copies of their first and last slides.
    @Test
    func copiesOfSlidesAreLeftOut() throws {
        let (names, article) = try pictures("""
            <div class="slick-slider"><div class="slick-slide slick-cloned" aria-hidden="true"><img src="/two.jpg"><p>Second</p></div>\
            <div class="slick-slide"><img src="/one.jpg"><p>First</p></div>\
            <div class="slick-slide" aria-hidden="true"><img src="/two.jpg"><p>Second</p></div></div>
            """)
        #expect(names == ["one.jpg", "two.jpg"])
        #expect(try article.text().components(separatedBy: "Second").count == 2)
    }

    @Test(arguments: [
        "<div aria-hidden=\"true\"><img src=\"/pattern.jpg\"></div>",
        "<div class=\"carousel\"><div><a href=\"/a\"><img src=\"/a.jpg\" width=\"20\"></a></div>"
            + "<div aria-hidden=\"true\"><a href=\"/news/other-story\"><img src=\"/other.jpg\"></a></div></div>",
    ])
    func otherHiddenPicturesStayHidden(body: String) throws {
        let names = try pictures(body).names
        #expect(!names.contains("pattern.jpg"))
        #expect(!names.contains("other.jpg"))
    }

    /// Slides can be other things than pictures.
    @Test
    func aVideoAmongTheSlidesStays() throws {
        let (names, article) = try pictures("""
            <figure aria-roledescription="carousel"><div><img src="/one.jpg"></div><div><img src="/two.jpg"></div>\
            <div><video src="/clip.mp4" controls></video></div></figure>
            """)
        #expect(names == ["one.jpg", "two.jpg"])
        #expect(try article.select("video").count == 1)
    }

    @Test
    func aScoreIsNotACounter() throws {
        let (_, article) = try pictures("""
            <div class="carousel"><img src="/one.jpg"><img src="/two.jpg"><p>7 / 10</p></div><p>1 / 2</p>
            """)
        #expect(try article.text().contains("7 / 10"))
        #expect(try article.text().contains("1 / 2"))
    }
}

#if os(macOS)
/// The same in a page with scripts, which has one caption at a time.
@Suite(.serialized)
@MainActor
struct SlideshowCaptureTests {
    private static let picture = LocalSite.Page(
        contentType: "image/svg+xml",
        body: "<svg xmlns='http://www.w3.org/2000/svg' width='1200' height='675'><rect width='1200' height='675' fill='teal'/></svg>"
    )

    /// - Parameter container: The element around the article. Without one of
    ///   its own, Readability's copy of the page is what gets saved.
    private func capture(container: String, captions: [String]) async throws -> IngestionResult {
        let text = String(repeating: "<p>The surveyor cut a mark into the wall, and measured every height from it, year after year.</p>", count: 8)
        let slides = captions.indices.map { index in
            """
            <div class="slide"><button type="button" aria-label="View 'Picture \(index)' fullscreen">\
            <img src="/picture-\(index)" alt="Picture \(index)" loading="lazy"></button></div>
            """
        }
        let page = LocalSite.Page(body: """
            <!doctype html><html><head><title>A release of the thing</title><style>
            .slides { position: relative; height: 400px } .slide { position: absolute; inset: 0 }
            .slide button, .slide img { width: 100%; height: 100% } .slide[aria-hidden=true] { visibility: hidden }
            </style></head><body><\(container)><h1>A release of the thing</h1>\(text)
            <figure role="region" aria-roledescription="carousel"><div class="slides">\(slides.joined())</div>
            <figcaption></figcaption><div><button type="button" aria-label="Previous screenshot">‹</button>
            <p aria-live="polite"></p><button type="button" aria-label="Next screenshot">›</button></div></figure>
            \(text)<p><button type="button" aria-label="View 'Alone' fullscreen"><img src="/alone" alt="Alone"></button></p>\(text)
            </\(container)><script>
            const captions = \(try #require(String(bytes: try JSONEncoder().encode(captions), encoding: .utf8)));
            const show = document.querySelector('figure');
            let current = 0;
            const draw = () => {
              show.querySelectorAll('.slide').forEach((slide, index) => slide.setAttribute('aria-hidden', index !== current));
              show.querySelector('figcaption').textContent = captions[current];
              show.querySelector('[aria-live]').textContent = `${current + 1} / ${captions.length}`;
            };
            const move = (step) => { current = (current + step + captions.length) % captions.length; draw(); };
            show.querySelector('[aria-label^=Next]').onclick = () => move(1);
            show.querySelector('[aria-label^=Previous]').onclick = () => move(-1);
            draw();
            </script></body></html>
            """)
        var pages = ["/": page, "/alone": Self.picture]
        for index in captions.indices {
            pages["/picture-\(index)"] = Self.picture
        }
        let site = try LocalSite(pages)
        let address = try await site.start()
        defer { site.stop() }
        let captured = try await WebArticleCaptureSession.capture(address)
        try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent())
        return captured.ingestion
    }

    private func figures(in result: IngestionResult) -> [String] {
        result.document.blocks.compactMap { block in
            guard case .figure(let media) = block else { return nil }
            return "\(media.sourceURL.components(separatedBy: "/").last ?? "-"): \(media.caption ?? "-")"
        }
    }

    @Test(.timeLimit(.minutes(2)), arguments: ["article", "div"])
    func everySlideHasItsOwnCaption(container: String) async throws {
        let result = try await capture(container: container, captions: ["Not responding", "Blocked by a rule", "No such address"])
        #expect(figures(in: result) == [
            "picture-0: Not responding", "picture-1: Blocked by a rule", "picture-2: No such address", "alone: Alone",
        ])
        #expect(!result.plainText.contains("/ 3"))
        // The original page is left as it was found.
        #expect(result.sourceHTML.contains("1 / 3"))
    }

    /// One caption for all of the pictures is about all of them.
    @Test(.timeLimit(.minutes(2)))
    func aCaptionForTheWholeShowIsPrintedOnce() async throws {
        let result = try await capture(container: "article", captions: ["Three views", "Three views", "Three views"])
        #expect(result.plainText.components(separatedBy: "Three views").count == 2)
        let shown = figures(in: result).map { $0.prefix { $0 != ":" } }
        #expect(shown == ["picture-0", "picture-1", "picture-2", "alone"])
    }
}
#endif
