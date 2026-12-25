import Foundation
import StowerData
@testable import StowerFeature
import SwiftSoup
import Testing

/// What a saved article opens with, and whether its sections keep their
/// headings. Each page here is a cut-down copy of a published one.
@Suite
struct ArticleHeaderAndHeadingTests {
    private let sourceURL = URL(string: "https://www.example.com/story")!
    private let prose = "The first paragraph of the story, which is long enough to be taken for prose, and says so."
    private let second = "Another paragraph, further down the page, that belongs to the section above it, not to the menu."

    private func reader(
        _ html: String,
        readability: MozillaReadabilityResult? = nil,
        url: URL? = nil
    ) throws -> (extraction: RenderedArticleExtraction, article: Element, header: Element) {
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: html,
            sourceURL: url ?? sourceURL,
            readability: readability
        )
        let page = try SwiftSoup.parse(extraction.readerHTML)
        return (
            extraction,
            try #require(try page.select("#stower-reader-article").first()),
            try #require(try page.select(".stower-header").first())
        )
    }

    private func readable(_ content: String, title: String? = "Story", byline: String? = nil) throws -> MozillaReadabilityResult {
        MozillaReadabilityResult(
            title: title,
            byline: byline,
            content: content,
            textContent: try SwiftSoup.parseBodyFragment(content).text()
        )
    }

    // MARK: - Section headings

    @Test
    func headingsReadabilityDroppedComeBackAboveTheirSections() throws {
        let page = """
            <body><div id="content">
              <p>\(prose)</p>
              <div class="mw-heading"><h2>Etymology</h2><span>[edit]</span></div>
              <div class="mw-heading"><h3>In French</h3></div>
              <table><tr><td>This section needs more citations. Please help improve this article by adding some.</td></tr></table>
              <p>\(second)</p>
              <div class="header-with-anchor"><h2>Gallery</h2></div>
              <figure><img src="https://example.com/a.jpg"></figure>
            </div></body>
            """
        let content = """
            <div><p>\(prose)</p><p>\(second)</p><figure><img src="https://example.com/a.jpg"></figure></div>
            """
        let article = try reader(page, readability: try readable(content)).article
        let order = try article.select("p, h2, h3, img").array().map { $0.tagName() }
        #expect(order == ["p", "h2", "h3", "p", "h2", "img"])
        #expect(try article.select("h2, h3").array().map { try $0.text() } == ["Etymology", "In French", "Gallery"])
    }

    @Test
    func headingsOfPartsReadabilityLeftOutStayOut() throws {
        let page = """
            <body><div id="content">
              <p>\(prose)</p>
              <nav><h2>Contents</h2></nav>
              <div><h2>Most popular</h2><ul><li>A story nobody asked for, somewhere else</li><li>And another</li></ul></div>
              <div><h2>Newsletters</h2><div>All of our letters, sent out every morning of the week</div></div>
              <p>\(second)</p>
              <h2>Kept already</h2><p>The closing paragraph of the story, which ends here, as it should.</p>
              <div><h2>Follow us</h2></div>
            </div></body>
            """
        let content = """
            <div><p>\(prose)</p><p>\(second)</p><h2>Kept already</h2>\
            <p>The closing paragraph of the story, which ends here, as it should.</p></div>
            """
        let article = try reader(page, readability: try readable(content)).article
        #expect(try article.select("h2").array().map { try $0.text() } == ["Kept already"])
    }

    @Test(arguments: [
        ##"<h2><a class="heading-anchor" href="#grid">What is a grid?</a></h2>"##,
        ##"<h2><a class="heading-link" href="https://www.example.com/story#grid">What is a grid?</a></h2>"##,
        ##"<h2><a href="#grid">What is a grid?</a></h2>"##,
        ##"<h2>What is a grid?<a class="anchor" href="#grid">#</a></h2>"##,
        ##"<h2>What is a grid?<a class="headerlink" href="#grid">Link to this heading</a></h2>"##,
    ])
    func aHeadingThatLinksToItselfKeepsItsWords(heading: String) throws {
        let body = try #require(try SwiftSoup.parseBodyFragment(heading + "<p>\(prose)</p>", sourceURL.absoluteString).body())
        let blocks = try parseBlocks(root: body, baseURL: sourceURL).blocks
        #expect(blocks.count == 2)
        #expect(blocks.first == .heading(level: 2, inlines: [.text("What is a grid?")]))
    }

    // MARK: - Title

    @Test(arguments: [
        ("Disproof Leaves Scientists Reeling | Quanta Magazine", "https://www.quantamagazine.org/x", "Quanta Magazine", "Disproof Leaves Scientists Reeling"),
        ("Denim - Wikipedia", "https://en.wikipedia.org/wiki/Denim", "Wikimedia Foundation, Inc.", "Denim"),
        ("Excited to Wear This Fall — Die, Workwear!", "https://dieworkwear.com/x", "Die, Workwear!", "Excited to Wear This Fall"),
        ("The $1,300 Levi's Quality Test: Old vs. New Denim | FashionBeans", "https://www.fashionbeans.com/x", "FashionBeans", "The $1,300 Levi's Quality Test: Old vs. New Denim"),
        ("Old vs. New Denim | FashionBeans", "https://www.fashionbeans.com/x", "", "Old vs. New Denim"),
        ("Old vs. New Denim| FashionBeans", "https://www.fashionbeans.com/x", "FashionBeans", "Old vs. New Denim"),
        ("Cold War broadcasts : NPR", "https://www.npr.org/x", "NPR", "Cold War broadcasts"),
        ("Old vs. New Denim // Fashion Beans", "https://www.fashionbeans.com/x", "", "Old vs. New Denim"),
        ("Old vs. New Denim :: FashionBeans", "https://www.fashionbeans.com/x", "FashionBeans", "Old vs. New Denim"),
        ("Old vs. New Denim / FashionBeans", "https://www.fashionbeans.com/x", "FashionBeans", "Old vs. New Denim"),
        ("Old vs. New Denim ~ FashionBeans", "https://www.fashionbeans.com/x", "FashionBeans", "Old vs. New Denim"),
        ("Old vs. New Denim ‹ FashionBeans", "https://www.fashionbeans.com/x", "FashionBeans", "Old vs. New Denim"),
        ("A Mosaic Floor | Smithsonian", "https://www.smithsonianmag.com/x", "Smithsonian Magazine", "A Mosaic Floor"),
        ("A Good Watch | The Hodinkee Blog", "https://www.hodinkee.com/x", "Hodinkee", "A Good Watch"),
        ("A Good Watch - Reviews - Hodinkee", "https://www.hodinkee.com/x", "Hodinkee", "A Good Watch - Reviews"),
        // The site's name first.
        ("Literary Hub » Lit Hub Daily: December 23, 2026", "https://lithub.com/x", "Literary Hub", "Lit Hub Daily: December 23, 2026"),
        ("FashionBeans | Old vs. New Denim", "https://www.fashionbeans.com/x", "FashionBeans", "Old vs. New Denim"),
        // Not the site's name: part of the headline.
        ("Red | Blue", "https://www.example.com/x", "Example", "Red | Blue"),
        ("What We Learned From 1984 / 2024", "https://www.example.com/x", "Example", "What We Learned From 1984 / 2024"),
        ("The Case Against Example", "https://www.example.com/x", "Example", "The Case Against Example"),
        ("Why We Started: Example", "https://www.example.com/x", "Example", "Why We Started: Example"),
        ("Example: The Story of a Name", "https://www.example.com/x", "Example", "Example: The Story of a Name"),
        ("Three Lives - Vox Populi", "https://www.vox.com/x", "Vox", "Three Lives - Vox Populi"),
        ("Self-Driving Cars - A History", "https://www.example.com/x", "Example", "Self-Driving Cars - A History"),
        ("Example | Example", "https://www.example.com/x", "Example", "Example"),
    ])
    func theSiteNameComesOffTheTitle(raw: String, url: String, site: String, expected: String) throws {
        let page = "<head><meta property='og:site_name' content='\(site)'></head><body><article><p>\(prose)</p></article></body>"
        let result = try reader(page, readability: MozillaReadabilityResult(title: raw), url: try #require(URL(string: url)))
        #expect(result.extraction.title == expected)
        #expect(try result.header.select("h1").text() == expected)
    }

    @Test
    func aHeadlineThatOpensWithTheSiteNameKeepsIt() throws {
        let page = "<head><meta property='og:site_name' content='Vox'></head><body><h1>Vox – A History</h1><article><p>\(prose)</p></article></body>"
        let result = try reader(page, readability: MozillaReadabilityResult(title: "Vox – A History | Vox"), url: try #require(URL(string: "https://www.vox.com/x")))
        #expect(result.extraction.title == "Vox – A History")
    }

    @Test
    func sectionAndSiteNameBothComeOffWhenTheHeadingSaysSo() throws {
        let page = "<body><h1>Basic concepts of grid layout</h1><article><p>\(prose)</p></article></body>"
        let result = try reader(
            page,
            readability: MozillaReadabilityResult(title: "Basic concepts of grid layout - CSS | MDN"),
            url: try #require(URL(string: "https://developer.mozilla.org/x"))
        )
        #expect(result.extraction.title == "Basic concepts of grid layout")
    }

    @Test
    func aHeadlineWordedDifferentlyFromTheTitleIsShownOnce() throws {
        let page = """
            <body><article><h1>Why TV prices are beating inflation</h1><p>\(prose)</p><h1>A later part</h1><p>\(second)</p></article></body>
            """
        let result = try reader(page, readability: MozillaReadabilityResult(title: "Televisions: Why you get more TV for your money these days"))
        #expect(result.extraction.title == "Why TV prices are beating inflation")
        #expect(try result.article.select("h1").array().map { try $0.text() } == ["A later part"])
    }

    // MARK: - Byline and date

    @Test(arguments: [
        ("By Erica Klarreich December 21, 2026", "Erica Klarreich"),
        ("by Jane Doe", "Jane Doe"),
        ("Byron Allen", "Byron Allen"),
        ("Jane Doe, John Roe and April May", "Jane Doe, John Roe and April May"),
    ])
    func bylinesKeepOnlyTheNames(raw: String, expected: String) throws {
        let page = "<body><article><p>\(prose)</p></article></body>"
        let result = try reader(page, readability: MozillaReadabilityResult(title: "Story", byline: raw))
        #expect(result.extraction.author == expected)
    }

    @Test(arguments: [
        "2 days agoShareSaveAdd as preferred on GoogleChris BaraniukTechnology reporter",
        "Authority control databases: National Czech Republic",
        "Affiliation: Google Brain Email: someone@example.com",
        "Author",
        "Contributors to Wikimedia projects",
    ])
    func aBylineThatIsNotANameGivesWayToThePagesMetadata(raw: String) throws {
        let body = "<body><article><p>\(prose)</p></article></body>"
        let bare = try reader(body, readability: MozillaReadabilityResult(title: "Story", byline: raw))
        #expect(bare.extraction.author == nil)
        let named = try reader(
            "<head><meta name='author' content='Chris Baraniuk'></head>" + body,
            readability: MozillaReadabilityResult(title: "Story", byline: raw)
        )
        #expect(named.extraction.author == "Chris Baraniuk")
    }

    @Test
    func datesWithFractionsOfASecondAreRead() throws {
        let page = "<body><article><p>\(prose)</p></article></body>"
        let result = try reader(page, readability: MozillaReadabilityResult(title: "Story", publishedTime: "2026-12-23T12:01:37.448Z"))
        #expect(result.extraction.publishedAt != nil)
        #expect(try !result.header.text().contains("T12:01"))
    }

    // MARK: - Standfirst

    @Test
    func aStandfirstWithNothingToSayIsLeftOut() throws {
        let page = "<body><article><p>“It’s a wild ride,” I wrote of last year’s apps, and it was.</p><p>\(second)</p></article></body>"
        for excerpt in ["...", "\"It's a wild ride,\" I wrote of last year's apps, and it was."] {
            let result = try reader(page, readability: MozillaReadabilityResult(title: "Story", excerpt: excerpt))
            #expect(try result.header.select(".stower-deck").isEmpty())
        }
    }

    // MARK: - Captions and leftovers

    @Test
    func captionsOutsideAFigcaptionAreMarkedAsCaptions() throws {
        let image = "<img src='https://example.com/a.jpg'>"
        let direct = try reader("""
            <body><article><p>\(prose)</p><figure>\(image)<div class="caption asset__caption"><span>Photograph: A. Name</span></div></figure>\
            <p>\(second)</p></article></body>
            """)
        #expect(try direct.article.select("figure figcaption").text() == "Photograph: A. Name")

        // Readability strips the class names, so the original page has to say
        // which paragraph was the caption.
        let page = """
            <body><div><p>\(prose)</p><div class="wp-caption">\(image)<p class="wp-caption-text">A catalog from 1998</p></div>\
            <p>\(second)</p></div></body>
            """
        let content = "<div><p>\(prose)</p><div>\(image)<p>A catalog from 1998</p></div><p>\(second)</p></div>"
        let viaReadability = try reader(page, readability: try readable(content)).article
        #expect(try viaReadability.select(".stower-caption").text() == "A catalog from 1998")
    }

    @Test
    func textMeantOnlyForScreenReadersIsDropped() throws {
        let page = """
            <body><article><p>\(prose) See <a href="https://example.com/b">the paper<span class="screen-reader-text"> (opens a new tab)</span></a> \
            and <a href="https://example.com/c">the reply (opens in a new tab)</a>.</p></article></body>
            """
        let article = try reader(page).article
        #expect(try !article.text().contains("new tab"))
        #expect(try article.select("a").array().map { try $0.text() } == ["the paper", "the reply"])
    }

    // MARK: - Style

    @Test
    func theDefaultFontNamesOneTheReaderPageCanLoad() {
        // WebKit does not resolve 'New York' by name; `ui-serif` is New York.
        #expect(ReaderAppearanceSettings().readerCSS(pageWidth: 390).contains("font-family: ui-serif"))
    }

    /// Without hyphens, justified text on a phone has gaps as wide as words.
    @Test
    func justifiedTextIsHyphenated() {
        let justified = ReaderAppearanceSettings(justification: .justified).readerCSS(pageWidth: 390)
        #expect(justified.contains("hyphens: auto"))
        #expect(justified.contains("td, th, pre, code { text-align: left; -webkit-hyphens: manual; hyphens: manual; }"))
        #expect(!ReaderAppearanceSettings(justification: .leading).readerCSS(pageWidth: 390).contains("hyphens"))
    }

    @Test
    func headingsDoNotInheritTheSpacingOfBodyText() {
        let css = ReaderAppearanceSettings().readerCSS(pageWidth: 390)
        #expect(css.contains("h1, h2, h3, h4, h5, h6 { color: var(--stower-tx) !important; line-height: 1.25"))
        for part in [".stower-site", ".stower-deck", ".stower-meta", ".stower-caption"] {
            #expect(css.contains(part))
        }
    }
}
