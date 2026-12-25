import Foundation
@testable import StowerFeature
import SwiftSoup
import Testing

/// What a page puts around and between the paragraphs of an article, and
/// what is left of it in the reader. The markup is cut down from published
/// pages.
@Suite
struct ArticleFurnitureTests {
    private let sourceURL = URL(string: "https://www.example.com/story")!
    private let first = """
        <p>The first paragraph of the story, which is long enough to be taken for prose, says so, \
        and then carries on for a while longer to be sure of it.</p>
        """
    private let last = """
        <p>The closing paragraph of the story, which is also long enough to be taken for prose, \
        and which nothing but the furniture of the page should follow.</p>
        """
    private let head = """
        <meta property="og:title" content="A story"><meta name="author" content="Ada Byron">\
        <meta property="article:published_time" content="2026-12-22T09:00:00Z">
        """

    private func article(_ body: String, head: String? = nil) throws -> Element {
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: "<html><head>\(head ?? self.head)</head><body><article>\(body)</article></body></html>",
            sourceURL: sourceURL
        )
        return try #require(try SwiftSoup.parse(extraction.readerHTML).select("#stower-reader-article").first())
    }

    private func text(_ body: String, head: String? = nil) throws -> String {
        try article(body, head: head).text()
    }

    // MARK: - Above the first paragraph

    @Test(arguments: [
        "<div>2 days ago</div><div><span>Ada Byron</span><span>Technology reporter</span></div>",
        "<div>by Ada Byron</div><div>Dec 22, 2026 at 1:00 PM EST</div>",
        "<div>December 22, 20265:00 AM ET</div><p>Ada Byron</p>",
        "<h3><a href='https://www.example.com/science'>Science</a></h3><img src='https://example.com/t.jpg' width='77' height='77'>",
        "<p>Ada Byron is a news editor with over a decade's experience. She worked elsewhere before.</p>",
    ])
    func whatTheHeaderAlreadySaysIsNotRepeated(strip: String) throws {
        let article = try article(strip + first + last)
        #expect(try article.select("p").count == 2)
        #expect(try article.text().hasPrefix("The first paragraph"))
        #expect(try article.select("img").isEmpty())
    }

    @Test
    func aPagesNotesAboutItselfAreLeftOut() throws {
        let article = try article("""
            <div><div class="link-tags"><p><a href="/doc/a">nootropic</a>, <a href="/doc/b">psychedelics</a>, \
            <a href="/doc/c">spaced repetition</a></p></div><p>What this essay is about.</p>\
            <div class="page-metadata-fields"><span>2009-2019</span> <em>finished</em> <a href="#backlinks">backlinks</a></div></div>
            """ + first + last)
        #expect(try article.text().hasPrefix("What this essay is about. The first paragraph"))
    }

    @Test
    func theDetailsOfARecipeAreNotThePagesNotes() throws {
        let details = "<div class='recipe-metadata'><p>Serves 4 to 6</p></div>"
        #expect(try text(details + first + last).hasPrefix("Serves 4 to 6"))
    }

    /// A wiki's page was first saved by somebody else, years ago. What was
    /// read is the last edit.
    @Test
    func aWikiPageIsDatedByItsLastEdit() throws {
        func date(_ generator: String) throws -> String? {
            let extraction = try RenderedArticleExtractor.extract(
                renderedHTML: """
                    <html><head>\(generator)<title>Denim</title><script type="application/ld+json">{"@type":"Article","name":"Denim",\
                    "datePublished":"2002-07-30T07:22:46Z","dateModified":"2026-11-28T01:26:44Z"}</script></head>\
                    <body><article>\(first + last)</article></body></html>
                    """,
                sourceURL: sourceURL,
                readability: MozillaReadabilityResult(title: "Denim", publishedTime: "2002-07-30T07:22:46Z")
            )
            return extraction.publishedAt?.formatted(.iso8601.year().month().day())
        }
        #expect(try date("<meta name='generator' content='MediaWiki 1.47.0-wmf.4'>") == "2026-11-28")
        #expect(try date("") == "2002-07-30")
    }

    /// Readability can settle on the box beside a short post. The page's own
    /// description says which words are the post.
    @Test
    func aShortPostIsNotMistakenForTheBoxBesideIt() throws {
        let box = "<div class='metabox'><p>Part of series <a href='/s'>Advent 2026</a></p><ol>"
            + (19...23).map { "<li><a href='/\($0)'>A long title for another day in the series, day \($0)</a> - Dec. \($0), 2026</li>" }.joined()
            + "</ol><p>Monthly briefing</p><p>Sponsor me for $10 a month and get a digest, with a great many commas, one, two, three, four.</p></div>"
        let post = "<div class='entry'><div><p>Alex added <a href='/o'>telemetry support</a> to it earlier this year, and in today's video he uses it "
            + "to track down a slow query, then corrects it with indexes.</p><p>It features a plugin:</p><ul><li>a viewer for traces</li></ul>"
            + "<p><lite-youtube videoid='37mhB09h6E4'><button>Play</button></lite-youtube></p></div><div>Posted 22nd December 2026</div></div>"
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: """
                <html><head><title>Day 22</title><meta property="og:description" content="Alex added telemetry support to it earlier this \
                year, and in today's video he uses it to track down a slow …"></head><body><div>\(post)\(box)</div></body></html>
                """,
            sourceURL: sourceURL,
            readability: MozillaReadabilityResult(title: "Day 22", content: box, textContent: try SwiftSoup.parse(box).text())
        )
        let article = try #require(try SwiftSoup.parse(extraction.readerHTML).select("#stower-reader-article").first())
        #expect(try article.text().hasPrefix("Alex added telemetry support"))
        #expect(try article.text().hasSuffix("a viewer for traces Watch on YouTube"))
    }

    /// The description is often a summary shown above the article, which is
    /// not a reason to prefer it to the article.
    @Test
    func aStandfirstIsNotMistakenForTheArticle() throws {
        let standfirst = "What the story is about, told in a sentence that is long enough to be the page's own description of it."
        let body = "<div>\(first)\(last)</div>"
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: "<html><head><meta property='og:description' content='\(standfirst.replacingOccurrences(of: "'", with: "’"))'></head>"
                + "<body><div><p>\(standfirst)</p></div>\(body)</body></html>",
            sourceURL: sourceURL,
            readability: MozillaReadabilityResult(title: "A story", content: body, textContent: try SwiftSoup.parse(body).text())
        )
        #expect(extraction.plainText.hasPrefix("The first paragraph"))
        #expect(extraction.plainText.hasSuffix("should follow."))
    }

    @Test
    func anOpeningThatOnlyMentionsTheAuthorStays() throws {
        let opening = "<p>Ada Byron was late.</p><p>December 1843 was cold.</p>"
        #expect(try text(opening + first + last).hasPrefix("Ada Byron was late. December 1843 was cold."))
    }

    @Test
    func aDateTheHeaderDoesNotHaveStays() throws {
        let head = "<meta property='og:title' content='A story'>"
        #expect(try text("<div>July 2023</div>" + first + last, head: head).hasPrefix("July 2023"))
    }

    @Test
    func aTitleBelowANoticeIsNotShownTwice() throws {
        let notice = "<p>Provided proper attribution is given, permission is granted to reproduce the tables and figures in this paper solely for use in scholarly works.</p>"
        let article = try article(notice + "<h1>A story</h1>" + first + last)
        #expect(try article.select("h1").isEmpty())
    }

    // MARK: - Between paragraphs

    @Test(arguments: [
        "<aside class='ad-wrap'><div class='ad-header'>Sponsor Message</div></aside>",
        "<div class='bucketwrap internallink'><img src='https://example.com/b.jpg' width='80' height='80'>"
            + "<h3>Understanding AI</h3><h3><a href='https://www.example.com/other'>Another story entirely</a></h3></div>",
        "<p>All products are independently selected by our editors. However, when you buy something, "
            + "we may earn an affiliate commission.</p>",
        "<img src='https://example.com/web/grey-placeholder.png'>",
        "<video></video>",
        "<div class='jwplayer jw-reset'><video src='blob:https://example.com/1'></video>"
            + "<iframe src='https://ads.example.com/x'></iframe><div>0 seconds of 4 minutes, 51 seconds</div></div>",
        "<a href='#content'>Jump to content</a>",
        "<section><h3>Monthly briefing</h3><p>Sponsor me for $10 a month and get an email digest.</p>"
            + "<a href='https://example.org/s'>Sponsor &amp; subscribe</a></section>",
        "<iframe src='https://disqus.com/embed/comments/?f=example'></iframe>",
    ])
    func whatIsNotTheArticleIsLeftOut(insert: String) throws {
        let article = try article(first + insert + last)
        #expect(try article.select("p").count == 2)
        #expect(try article.select("img, video, h3, aside, a").isEmpty())
        #expect(try article.text().contains("sure of it. The closing"))
    }

    @Test
    func aProductBoxIsShownOnce() throws {
        let box = "<div class='ProductCard-x'><p>Titan 5000 Home Battery</p><div>$4,099 at Shop</div></div>"
        let other = "<div class='ProductCard-x'><p>Panel 10 Switchboard</p><div>$1,199 at Shop</div></div>"
        let text = try text(first + box + other + first.replacingOccurrences(of: "first", with: "second") + box + last)
        #expect(text.components(separatedBy: "Titan 5000").count == 2)
        #expect(text.contains("Panel 10 Switchboard"))
    }

    @Test
    func anArticleAboutTheSameThingsKeepsItsWords() throws {
        let body = """
            <h2>More on affiliate links</h2>
            <p>Publishers say an affiliate commission keeps the lights on, and readers mostly agree that it does so.</p>
            <h2>Related work</h2><p>Others have tried this before.</p>
            <div class="thread-wrap"><p>A reply in the thread.</p></div>
            """
        let text = try text(first + body + last)
        for part in ["More on affiliate links", "keeps the lights on", "Related work", "A reply in the thread."] {
            #expect(text.contains(part))
        }
    }

    // MARK: - Below the last paragraph

    @Test(arguments: [
        "<div><span>Technology of Business</span><div><a href='/a'><h2>Why tiny cars are taking off</h2></a></div>"
            + "<div><a href='/b'><h2>Could hackers take your car?</h2></a></div></div><div><a href='/t'>Television</a></div>",
        "<div><h2>Most Popular</h2><div><a href='/a'>No human in the loop</a></div><div><p>$999 per month</p></div></div>",
        "<div><h5>Previous Article</h5><h4>Sunglasses Collection</h4></div>",
        "<p>Filed Under: Inside Track</p>",
        "<div><h4>Subscribe to The Example</h4><div>By Ada Byron</div><div>The best of it, weekly.</div></div>",
        "<p><a href='/t/a'>youtube</a> 88 <a href='/t/b'>datasette</a> 1,627 <a href='/t/c'>opentelemetry</a> 6</p>",
        "<div class='wp-block-example-promo-letter'><h2>Protect journalism</h2><p>The story you just read was made possible by "
            + "our readers, and we hope that it inspires you to support us so that we can keep on producing work like it.</p></div>",
        "<div class='club-after-content'><h3>Extra perks</h3><p>Founded in 2015, the club has delivered exclusive content every "
            + "week for nearly a decade, to members who pay a small monthly fee for it, and it could be yours too.</p></div>",
        "<ul><li><a href='/ai'>Artificial Intelligence</a></li><li><a href='/s'>spying</a></li></ul>",
        "<div><a href='/ada'><img src='https://example.com/ada.jpg' width='88' height='94'></a><div>Ada Byron Reporter</div>"
            + "<div>Ada Byron is a reporter covering hardware, embedded systems, and self-hosted infrastructure at Example.</div></div>",
    ])
    func whatFollowsTheArticleIsLeftOut(tail: String) throws {
        try expectLeftOut(tail)
    }

    @Test(arguments: [
        "<div class='notice'><svg width='85' height='5'></svg><p><strong>The Example does not offer or accept money for coverage or "
            + "interviews.</strong><br>Anyone who makes such an offer or request is not an Example employee and does not represent it.</p></div>",
        "<section><h1>Backlinks</h1><div><ul class='aux backlinks-list'><li><p><a href='/a'>Another essay</a> (context):</p><blockquote>"
            + "<a class='include-loading' href='/a'>[backlink context]</a></blockquote></li></ul></div></section>",
        "<section><h1>Bibliography</h1><a class='include-loading' href='/b'>[Bibliography of links used in page]</a></section>",
    ])
    func noticesAndEmptyListsOfReferencesAreLeftOut(tail: String) throws {
        try expectLeftOut(tail)
    }

    private func expectLeftOut(_ tail: String) throws {
        let article = try article(first + last + tail)
        #expect(try article.text().hasSuffix("should follow."))
        #expect(try article.select("img").isEmpty())
    }

    @Test(arguments: [
        "<h2>Further reading</h2><ul><li><a href='/a'>One paper</a></li><li><a href='/b'>Two paper</a></li></ul>",
        "<p>The data is here:</p><ul><li><a href='/a'>As a table</a></li><li><a href='/b'>As text</a></li></ul>",
        "<p><a href='/full'>Read the full report</a></p>",
        "<figure><img src='https://example.com/end.jpg' width='900' height='600'></figure>",
    ])
    func whatTheAuthorEndedOnStays(ending: String) throws {
        let kept = try article(first + last + ending)
        #expect(try kept.select("a, img").count == SwiftSoup.parse(ending).select("a, img").count)
    }

    // MARK: - Structure

    @Test
    func boldLinesUsedAsHeadingsBecomeHeadings() throws {
        let article = try article(
            first + "<p><strong>THORNPROOF SUITS</strong></p>" + last + "<p><b>Shaker knits</b></p>" + first
                + "<p><strong>This one is a sentence.</strong></p>" + last
        )
        #expect(try article.select("h2").array().map { try $0.text() } == ["THORNPROOF SUITS", "Shaker knits"])
        #expect(try article.select("p").count == 5)
    }

    @Test
    func aSingleBoldLineIsLeftAlone() throws {
        #expect(try article(first + "<p><strong>Buy now</strong></p>" + last).select("h2").isEmpty())
    }

    @Test
    func aPhotoCreditJoinsItsCaption() throws {
        let article = try article(first + """
            <figure><div><img src="https://example.com/a.jpg"><span>Getty Images</span></div>
            <div><figcaption>A man wheels a television.</figcaption></div></figure>
            <figure><img src="https://example.com/b.jpg"><span>AFP</span></figure>
            """ + last)
        let captions = try article.select("figcaption").array().map { try $0.text() }
        #expect(captions == ["A man wheels a television. Getty Images", "AFP"])
        #expect(try article.select("figure").text() == "A man wheels a television. Getty Images AFP")
    }

    @Test
    func aCaptionAndCreditBelowAPictureAreBothCaptions() throws {
        let article = try article(first + """
            <div class="bucketwrap"><img src="https://example.com/a.jpg">
            <div class="credit-caption"><div class="caption"><p>\(String(repeating: "An abandoned listening station. ", count: 10))</p></div></div>
            <span class="photo-credit">Michael Sohn/AP</span></div>
            """ + last)
        #expect(try article.select(".stower-caption").array().map { try $0.text() }
            == [String(repeating: "An abandoned listening station. ", count: 10).trimmingCharacters(in: .whitespaces), "Michael Sohn/AP"])
    }

    @Test
    func aCaptionBesideAnIconIsACaption() throws {
        let article = try article(first + """
            <div><a href="https://example.com/a.jpg"><img src="https://example.com/a.jpg"></a>
            <div class="caption"><div class="caption-icon"></div><div class="caption-content">Very nice.</div></div></div>
            """ + last)
        #expect(try article.select(".stower-caption").text() == "Very nice.")
    }

    @Test
    func whatIsLeftEmptyIsNotDrawn() throws {
        let article = try article("""
            <ul><li><div id="category"></div></li></ul><img src="https://example.com/a.jpg"><a href="https://example.com/a.jpg">\
            <svg width="20" height="20"><path d="M0 0"/></svg></a>
            """ + first + "<ul><li>One</li><li></li></ul><table><tr><td></td></tr></table>" + last + "<hr>")
        #expect(try article.select("li").count == 1)
        #expect(try article.select("svg, hr, table").isEmpty())
        #expect(try article.select("img").count == 1)
    }

    @Test
    func theCreditOfAVideoIsACaption() throws {
        let article = try article(first + """
            <div><div><iframe src="https://www.youtube.com/embed/x"></iframe></div>
            <div class="credit-caption"><b class="credit">YouTube</b></div></div>
            """ + last)
        #expect(try article.select(".stower-caption").text() == "YouTube")
    }

    @Test
    func aFootnoteNumberSitsWithItsNote() throws {
        let article = try article(first + last + """
            <div class="footnote"><a id="footnote-1" href="#footnote-anchor-1">1</a>
            <div class="footnote-content"><p>I deleted everything identifying.</p></div></div>
            """)
        #expect(try article.select(".footnote p").text() == "1 I deleted everything identifying.")
        #expect(try article.select("#footnote-1").count == 1)
    }

    @Test
    func aLabelAndItsValueShareALine() throws {
        let article = try article(first + """
            <div><div>Prep Time:</div><div>10 mins</div></div><div><span>Rating:</span><p>7/10</p><div></div></div>
            """ + last)
        #expect(try article.select("p").array().map { try $0.text() }[1...2] == ["Prep Time: 10 mins", "Rating: 7/10"])
    }

    @Test
    func aHeadingAroundAPictureIsAFigure() throws {
        let article = try article(first + "<h2><img src='https://example.com/a.jpg'></h2>" + last)
        #expect(try article.select("h2").isEmpty())
        #expect(try article.select("figure img").count == 1)
    }

    @Test
    func theSourceOfAnEquationIsNotReadOut() throws {
        let math = "<p>Six layers <math><semantics><mi>N</mi><annotation encoding='application/x-tex'>N=6</annotation></semantics></math> deep.</p>"
        #expect(try text(first + math + last).contains("Six layers N deep."))
    }

    @Test
    func aLabelMarkedAsAHeadingIsOne() throws {
        let article = try article(first + """
            <div class="callout__summary-heading">Why It Works</div><p>It is slow.</p>
            <div class="section__heading"><h2>Ingredients</h2></div><p class="list-heading">To Serve:</p>
            """ + last)
        #expect(try article.select("h2").text() == "Ingredients")
        #expect(try article.select("h3").text() == "Why It Works")
        #expect(try article.select("p strong").text() == "To Serve:")
    }

    @Test
    func aPictureOfTheTitleIsNotShown() throws {
        let image = "<img src='https://example.com/a-story.gif' alt='A story' width='185' height='18'>"
        #expect(try article(image + first + last).select("img").isEmpty())
        #expect(try article(image.replacingOccurrences(of: "18'>", with: "400'>") + first + last).select("img").count == 1)
    }

    @Test
    func whatTheAuthorsOfAPaperNotedFollowsTheirNames() throws {
        let article = try article("""
            <div class="ltx_authors"><span class="ltx_personname">Ada Byron<span class="ltx_note"><sup>†</sup>\
            <span class="ltx_note_outer"><span class="ltx_note_content">thanks: Equal contribution.</span></span></span></span>
            <span>Charles Babbage</span></div>
            """ + first + last)
        #expect(try article.select(".ltx_authors").text() == "Ada Byron† Charles Babbage")
        #expect(try article.select(".ltx_authors + p").text() == "Equal contribution.")
    }

    @Test
    func eachAuthorOfAPaperHasALine() throws {
        func author(_ name: String, place: String, email: String, note: String = "") -> String {
            """
            <span class="ltx_creator ltx_role_author"><span class="ltx_personname">\(name)<span class="ltx_note ltx_role_footnotemark">\
            <sup class="ltx_note_mark">1</sup><span class="ltx_note_outer">1footnotemark: 1</span></span> </span>\(note)<span class="ltx_author_notes">\
            <span class="ltx_contact ltx_role_affiliation"><span class="ltx_contact_name">Affiliation: </span>\(place) </span>\
            <span class="ltx_contact ltx_role_email"><span class="ltx_contact_name">Email: </span><a href="mailto:">\(email)</a></span></span></span>
            """
        }
        let note = "<span class='ltx_note ltx_role_thanks'><sup>†</sup><span class='ltx_note_outer'><span class='ltx_note_content'>"
            + "<sup>†</sup>thanks: Work done while at Example.</span></span></span>"
        let article = try article("<div class='ltx_authors'>" + author("Ada Byron", place: "Example Lab", email: "ada@example.com")
            + author("Charles Babbage", place: "Engine Works", email: "cb@example.com", note: note) + "</div>" + first + last)
        let lines = try #require(try article.select(".ltx_authors p").first()).html().components(separatedBy: "<br")
        #expect(try lines.map { try SwiftSoup.parseBodyFragment($0.replacingOccurrences(of: "^ ?/?>", with: "", options: .regularExpression)).text() }
            == ["Ada Byron, Example Lab, ada@example.com", "Charles Babbage, Engine Works, cb@example.com (Work done while at Example)"])
    }

    @Test
    func anEmbedSaysWhereItGoes() throws {
        let embeds = ["https://www.youtube.com/embed/x", "https://open.spotify.com/embed/playlist/y", "https://example.org/z"]
        let article = try article(first + embeds.map { "<iframe src='\($0)'></iframe>" }.joined() + last)
        #expect(try article.select(".stower-embed-launcher").array().map { try $0.text() }
            == ["Watch on YouTube", "Listen on Spotify", "Open embedded content"])
    }

    // MARK: - Pictures

    /// Readability judges a picture by the names on its wrappers, and can
    /// leave out every photo and diagram of an article.
    @Test
    func picturesReadabilityLeftOutComeBack() throws {
        func figure(_ name: String, caption: String = "", around: (String) -> String = { $0 }) -> String {
            "<figure><div>" + around("<img src='https://example.com/\(name).jpg' width='1200' height='800'>") + "</div>\(caption)</figure>"
        }
        let second = first.replacingOccurrences(of: "first", with: "second")
        let diagram = "<aside><figure><img src='https://example.com/switch.webp' width='954' height='1276'>"
            + "<img src='https://example.com/switch-Mobile.webp' width='1113' height='531'></figure></aside>"
        let card = figure("card") { "<a href='https://www.example.com/other'>\($0)</a>" }
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: "<html><head>\(head)</head><body><nav>\(figure("logo"))</nav><h1>A story</h1>"
                + figure("lead", caption: "<figcaption>The lead.</figcaption>") + "<p>A standfirst that Readability also left out of it.</p>"
                + "<div>\(first)\(diagram)\(second)\(card)\(figure("photo"))\(figure("kept"))\(last)</div>\(figure("next-story"))</body></html>",
            sourceURL: sourceURL,
            readability: MozillaReadabilityResult(title: "A story", content: "<div>\(first)\(second)\(figure("kept"))\(last)</div>")
        )
        let article = try #require(try SwiftSoup.parse(extraction.readerHTML).select("#stower-reader-article").first())
        let pictures = try article.select("img").array().map { try $0.attr("src").replacingOccurrences(of: "https://example.com/", with: "") }
        #expect(pictures == ["lead.jpg", "switch.webp", "photo.jpg", "kept.jpg"])
        #expect(try article.select("figcaption").text() == "The lead.")
        #expect(try article.select("p, figure").array().map { $0.tagName() } == ["figure", "p", "figure", "p", "figure", "figure", "p"])
    }

    /// The title, byline and date above an article are the reader's own to
    /// draw, but the photo among them is not.
    @Test(arguments: ["header", "div"])
    func aLeadPhotoInTheHeadingBlockIsKept(tag: String) throws {
        let block = """
            <\(tag) class="article-header"><h1>A story</h1><div><img src="https://example.com/ada-profile.jpg" class="avatar"><p>By Ada Byron</p></div>\
            <div class="author-bio-box"><div><picture><img src="https://example.com/ada.jpg"></picture></div></div>\
            <div id="bylines_1-0"><div><img src="https://example.com/ada-2.jpg" width="200" height="200"></div></div>\
            <figure><img src="https://example.com/lead.jpg" width="1600" height="900"><figcaption>The lead.</figcaption></figure></\(tag)>
            """
        let article = try article(block + first + last)
        #expect(try article.select("img").array().map { try $0.attr("src") } == ["https://example.com/lead.jpg"])
        #expect(try article.select("figure figcaption").text() == "The lead.")
        #expect(try article.select("h1").isEmpty())
        #expect(try article.text().hasPrefix("The lead. The first paragraph"))
    }

    // MARK: - Links within the article

    @Test
    func contentsDoNotListWhatIsNotThere() throws {
        let contents = "<ul><li><a href='#one'>One</a><ul><li><a href='#gone'>Gone</a></li></ul></li><li><a href='#backlinks'>Backlinks</a></li></ul>"
        let article = try article(contents + "<h2 id='one'>One</h2>" + first + last)
        #expect(try article.select("li").array().map { try $0.text() } == ["One"])
        #expect(try article.select("ul").count == 1)
    }

    @Test
    func linksToAnotherPartOfTheArticleStayInIt() throws {
        let article = try article("""
            <p id="top">The first paragraph.<a href="#note-1">[1]</a> <a href="https://www.example.com/story#note-1">Note</a>
            <a href="#gone">Gone</a> <a href="/other#note-1">Other</a></p>
            """ + last + "<ol><li><a name='note-1'></a>The note itself.</li></ol>")
        #expect(try article.select("a[href]").array().map { try $0.attr("href") } == [
            "#note-1", "#note-1", "https://www.example.com/story#gone", "https://www.example.com/other#note-1",
        ])
        #expect(try article.select("a[href][target]").count == 2)
    }

    // MARK: - Metadata

    @Test
    func theSiteIsNamedTheWayItsPagesNameIt() throws {
        func site(_ url: String, _ head: String) throws -> String? {
            try RenderedArticleExtractor.extract(
                renderedHTML: "<html><head>\(head)</head><body><article>\(first)\(last)</article></body></html>",
                sourceURL: URL(string: url)!
            ).siteName
        }
        let publisher = """
            <script type="application/ld+json">
            {"@type":"Article","headline":"Denim","publisher":{"name":"Wikimedia Foundation, Inc."}}</script>
            """
        #expect(try site("https://en.wikipedia.org/wiki/Denim", "<title>Denim - Wikipedia</title>\(publisher)") == "Wikipedia")
        #expect(try site("https://www.macstories.net/a", "<title>The best apps - MacStories</title>") == "MacStories")
        #expect(try site("https://www.paulgraham.com/a", "<title>Great Work</title>") == "paulgraham.com")
        #expect(try site("https://www.example.com/a", "<title>One - Two</title><meta property='og:site_name' content='Ex'>") == "Ex")
    }

    @Test
    func aLoginNameIsNotAByline() {
        #expect(ArticleMetadataCleanup.byline("divert-brew-diagonal") == nil)
        #expect(ArticleMetadataCleanup.byline("jane_doe") == nil)
        #expect(ArticleMetadataCleanup.byline("Jean-Luc") == "Jean-Luc")
        #expect(ArticleMetadataCleanup.byline("bell hooks") == "bell hooks")
    }

    // MARK: - What opens in the reader

    @Test
    func aLongArticleWithAChartOpensInTheReader() throws {
        let prose = String(repeating: first, count: 24)
        for extra in ["<script>d3.json(DATA)</script>", "<svg><symbol><animate attributeName='opacity'/></symbol></svg>"] {
            let long = try RenderedArticleExtractor.extract(
                renderedHTML: "<html><body>\(extra)<article>\(prose)</article></body></html>",
                sourceURL: sourceURL
            )
            #expect(long.isInteractive == false)
        }
        let demo = try RenderedArticleExtractor.extract(
            renderedHTML: "<html><body><article>\(first)<canvas></canvas></article></body></html>",
            sourceURL: sourceURL
        )
        #expect(demo.isInteractive)
    }
}
