import Foundation
@testable import StowerFeature
import SwiftSoup
import Testing

/// What a reader sees first, and last: the title, a picture and the first
/// paragraph, without the site's own page around them. The markup is cut
/// down from published pages.
@Suite
struct ArticleFirstScreenTests {
    private let sourceURL = URL(string: "https://www.example.com/story")!
    private let title = "The Allure of the Beast: Examining the \u{201C}Monster Husband\u{201D} Story"
    private let first = """
        <p>The first paragraph of the story, which is long enough to be taken for prose, says so, \
        and then carries on for a while longer to be sure of it.</p>
        """
    private let middle = """
        <p>The second paragraph of the story, which goes on in the same way as the first one did, \
        because an article is seldom only two paragraphs long.</p>
        """
    private let last = """
        <p>The closing paragraph of the story, which is also long enough to be taken for prose, \
        and which nothing but the furniture of the page should follow.</p>
        """

    private func extract(_ page: String, head: String = "", author: Bool = true) throws -> RenderedArticleExtraction {
        try RenderedArticleExtractor.extract(
            renderedHTML: """
                <html><head><title>\(title) - Reactor</title><meta property="og:site_name" content="Reactor">\
                <meta property="article:published_time" content="2023-06-13T14:00:45Z">\
                \(author ? "<meta name='author' content='Ada Byron'>" : "")\(head)</head><body>\(page)</body></html>
                """,
            sourceURL: sourceURL
        )
    }

    private func article(_ extraction: RenderedArticleExtraction) throws -> Element {
        try #require(try SwiftSoup.parse(extraction.readerHTML).select("#stower-reader-article").first())
    }

    private var story: String { first + middle + last }

    // MARK: - The whole page

    @Test
    func anArticleOpensWithItsPictureAndItsFirstParagraph() throws {
        let extraction = try extract("""
            <article><h1 class="sr-only">The Allure of the Beast: Examining the "Monster Husband" Story - Reactor</h1>
            <div class="breadcrumbs"><p><span><a href="https://www.example.com/">Home</a></span> / <span>\(title)</span></p></div>
            <div class="quick-access"><a href="#comments">18</a>
            <details><summary><span class="share-title">Share</span></summary><div class="share-list"><a href="/x">X</a></div></details></div>
            <div class="hero"><div class="tags"><span><a href="/articles/essays/">Featured Essays</a></span>
            <span><a href="/tag/fairy-tales/">Fairy Tales</a></span></div>
            <h2 class="hero-title">\(title)</h2>
            <p>By <a href="/author/ada/">Ada Byron</a></p><span>|</span><p>Published on June 13, 2023</p>
            <div class="hero-caption">Illustration by Elizabeth Tyler (c. 1918-20)</div>
            <figure><img src="https://www.example.com/beast.jpg" width="740" height="500">\
            <figcaption>Illustration by Elizabeth Tyler (c. 1918-20)</figcaption></figure></div>
            <div class="entry">\(story)</div></article>
            """)
        #expect(extraction.title == title)
        let article = try article(extraction)
        #expect(try article.text().hasPrefix("Illustration by Elizabeth Tyler (c. 1918-20) The first paragraph"))
        #expect(try article.select("img").count == 1)
        #expect(try article.select("h2, details, ul").isEmpty())
    }

    // MARK: - Above the first paragraph

    @Test(arguments: [
        "<div>18</div>", "<div>|</div>", "<h6><b>—————</b></h6>", "<p>/</p>", "<div>4:51</div>",
        "<ul class='breadcrumbs'><li><a href='/tech/'>Technology</a></li><li>Cars</li></ul>",
        "<p><a href='https://www.example.com/'>Home</a></p>",
        "<ul><li><a href='/culture'>Culture</a></li></ul>",
        "<ul><li>28 min read</li><li><a href='/category/design'>Design</a>, <a href='/category/ux'>UX</a></li></ul>",
        "<p>in <em><a href='/category/history'>History</a>, <a href='/category/books'>Literature</a></em> | June 13th, 2023 <a href='/story#respond'>Leave a Comment</a></p>",
        "<div>Technology reporter</div>", "<div>3,000 words</div>", "<button>Read Later</button><p>Read Later</p>",
        "<div>Keep up with Reactor:</div>", "<a href='https://google.com/preferences/source?q=x'><img src='https://www.example.com/badge.png'></a>",
        "<p>Add Reactor to Google</p>", "<img src='https://www.example.com/story'>",
        "<h5>This article is free to read. No limits, no paywalls—now or ever. Support from readers like you makes that possible, and always has.</h5>",
        "<h5><a href='https://donate.example.org/'>Donate now</a> to help keep essays free for everyone.</h5>",
    ])
    func furnitureAboveTheTextIsLeftOut(strip: String) throws {
        let article = try article(extract("<article>\(strip)\(story)</article>"))
        #expect(try article.text().hasPrefix("The first paragraph"))
        #expect(try article.select("img").isEmpty())
    }

    @Test(arguments: [
        "<ul><li><a href='#one'>The first part</a></li><li><a href='#two'>The second part</a></li></ul>",
        "<ul><li><b>Follow the money:</b> new records.</li><li><b>Few answers:</b> nobody would say.</li></ul>",
        "<h2>1984</h2>", "<p><em>Answering a challenge from a friend</em></p>", "<p>For my mother</p>",
        "<table><tr><td>7</td></tr></table>", "<div>Rating:</div><div>7 /10</div>",
    ])
    func whatTheAuthorPutAboveTheTextStays(opening: String) throws {
        let article = try article(extract("<article>\(opening)\(story)</article>"))
        #expect(try !article.text().hasPrefix("The first paragraph"))
    }

    @Test
    func theSitesMenuAndLogoAroundTheTextAreLeftOut() throws {
        let article = try article(extract("""
            <div class="page"><div class="top"><img src="https://www.example.com/logo.png" alt="Reactor">\
            <div>DONATE</div><ul><li><a href="/">Home</a></li><li><a href="/about">About</a></li></ul><div>About Us</div>\
            <p>A standfirst that says in a line what the story is about.</p>\
            <figure><img src="https://www.example.com/lead.jpg"><figcaption>The lead photo</figcaption></figure></div>
            <div class="content">\(story)<p>—Ada</p></div>
            <div class="bottom"><h2>Recent articles</h2><ul><li><a href="/one">Another story with a long enough title of its own</a> - 21st December</li></ul>\
            <div>Privacy Policy</div></div></div>
            """))
        let text = try article.text()
        #expect(text.hasPrefix("A standfirst that says in a line what the story is about. The lead photo The first paragraph"))
        #expect(text.hasSuffix("should follow. —Ada"))
        #expect(try article.select("img").count == 1)
    }

    /// Sites name the box around the article after what stands beside it.
    @Test(arguments: ["articles-and-sidebar", "content-sidebar-wrap", "article-header-and-body", "has-related-stories"])
    func aBoxNamedAfterFurnitureKeepsItsArticle(name: String) throws {
        let article = try article(extract("""
            <article><div class="\(name)"><section class="body">\(story)</section>\
            <div class="sidebar"><p>Our picks</p></div></div></article>
            """))
        #expect(try article.text().hasPrefix("The first paragraph"))
        #expect(try article.text().hasSuffix("should follow."))
    }

    @Test
    func aFormAroundThePageKeepsItsArticle() throws {
        let article = try article(extract("<form action='/'><div class='menu'><input name='q'></div><div class='body'>\(story)</div></form>"))
        #expect(try article.text().hasPrefix("The first paragraph"))
        #expect(try article.select("form, input").isEmpty())
    }

    /// Longer than the article, and still not the article.
    @Test(arguments: ["<div class='comments'>", "<div class='related' hidden>", "<footer>", "<div class='x' data-stower-hidden='1'>"])
    func whatIsLongerThanTheArticleIsStillLeftOut(opening: String) throws {
        let long = String(repeating: "<p>\(String(repeating: "Something else to read. ", count: 12))</p>", count: 4)
        let article = try article(extract("<article><p>A short post of a line or two, with nothing more to add.</p>\(opening)\(long)</div></footer></article>"))
        #expect(try article.text() == "A short post of a line or two, with nothing more to add.")
    }

    /// Credits, topics and labels beside the text, and a note about the
    /// author among them that is long enough for prose.
    @Test
    func aNoteBesideTheTextDoesNotKeepItsNeighbours() throws {
        let long = String(repeating: story, count: 8)
        let article = try article(extract("""
            <div class="page"><div class="top"><p class="media-caption">Photo by Ada</p><div><img src="https://www.example.com/lead.jpg">\
            <p class="media-caption">Photo by Ada</p></div><p>Grace Hopper wrote this story for the magazine from her desk in Arlington, \
            where she also keeps a good many clocks and a nanosecond of wire.</p><p>Edited by <a href="/ada">Ada</a></p><p>3,000 words</p>\
            <div>Listen to this essay</div><div>SYNDICATE THIS ESSAY</div></div><div class="content">\(long)</div></div>
            """))
        let text = try article.text()
        #expect(text.hasPrefix("Photo by Ada Grace Hopper wrote this story"))
        #expect(text.contains("a nanosecond of wire. The first paragraph"))
        #expect(try article.select("img").count == 1)
    }

    /// The text-first copy of a page with no `<article>`, whose menu and
    /// margins have paragraphs of their own.
    @Test
    func aPageWithoutAnArticleElementOpensWithTheText() throws {
        let long = String(repeating: story, count: 6)
        let pitch = "<p>In its twentieth year this site needs the help of its readers more than ever, so do think of giving what you can.</p>"
        let article = try article(extract("""
            <header id="navigation"><ul><li><a href="/shop">Shop</a></li></ul><div>About Us</div>\(pitch)</header>
            <div class="page"><div id="sidebar" class="left">\(pitch)<h3>MONTHLY</h3></div>
            <div class="right"><header><h1>\(title)</h1><p>A standfirst that says in a line what the story is about.</p></header>
            <div class="lead"><figure><img src="https://www.example.com/lead.jpg"></figure></div>
            <div class="body">\(long)</div><aside class="widget widget_donation">\(pitch)</aside></div></div>
            <div class="footer__top-stories"><p>Our Story</p>\(pitch)</div>
            """))
        let text = try article.text()
        #expect(text.hasPrefix("A standfirst that says in a line what the story is about. The first paragraph"))
        #expect(text.hasSuffix("should follow."))
        #expect(!text.contains("twentieth year"))
        #expect(try article.select("img").count == 1)
    }

    @Test(arguments: [
        "<div id='sidebar'><h1>Sunday newsletter</h1><p>Every Sunday I send out the week\u{2019}s most interesting reading. There is a second letter on Wednesdays, for those who want one, and both are free.</p></div>",
        "<aside aria-label='Site notice'><b>Procrastinators, rejoice.</b><br>Give a subscription today.</aside>",
        "<div class='podcast'><img src='/short-wave.jpg' alt='SW' width='800' height='800'><span>Reactor</span></div>",
        "<div id='sponsored-banner'><b>Sponsored by:</b> Coder. Build it in five steps with <a href='https://ads.example.net/'>this checklist</a>.</div>",
    ])
    func whatTheSitePutsAboveTheTitleIsLeftOut(box: String) throws {
        let photo = "<img src='/beast.jpg' width='740' height='500'>"
        let article = try article(extract("<div id='page'>\(box)<main><h1>\(title)</h1>\(photo)<div>\(story)</div></main></div>"))
        #expect(try article.text() == SwiftSoup.parse(story).text())
        #expect(try article.select("img").array().map { try $0.attr("src") } == ["https://www.example.com/beast.jpg"])
    }

    @Test
    func aPhotoAboveTheTitleIsKeptWhenItIsTheOnlyOne() throws {
        let article = try article(extract("<main><figure><img src='/beast.jpg' width='740' height='500'></figure><h1>\(title)</h1><div>\(story)</div></main>"))
        #expect(try article.select("img").count == 1)
        // One further down the text is another picture, not this one again.
        let illustrated = first + "<figure><img src='/castle.jpg' width='740' height='500'></figure>" + middle + last
        let second = try self.article(extract("<main><figure><img src='/beast.jpg' width='740' height='500'></figure><h1>\(title)</h1><div>\(illustrated)</div></main>"))
        #expect(try second.select("img").count == 2)
    }

    /// A picture listed only by size was not taken for a photo.
    @Test
    func aPhotoWithoutAPlainAddressIsKeptInTheFirstCopy() async throws {
        let page = """
            <html><head><title>\(title)</title></head><body><main><figure>
            <img srcset="https://www.example.com/hall.jpg?w=768&amp;dpr=1, https://www.example.com/hall.jpg?w=768&amp;dpr=2 2x">
            </figure><h1>\(title)</h1><div>\(story)\(story)\(story)</div></main></body></html>
            """
        let result = try #require(try await ReadableTextClient.readableText(html: page, sourceURL: sourceURL, finalURL: sourceURL))
        #expect(result.media.map(\.sourceURL) == ["https://www.example.com/hall.jpg?w=768&dpr=1"])
    }

    @Test
    func aTitlePrintedAgainBelowTheTextTakesNothingWithIt() throws {
        let article = try article(extract("<main><div>\(story)</div><h1>\(title)</h1></main>"))
        #expect(try article.text().hasPrefix(SwiftSoup.parse(story).text()))
    }

    @Test
    func theCaptionOfThePhotoIsShownOnce() throws {
        let caption = "Illustration by Elizabeth Tyler (c. 1918-20)"
        let article = try article(extract("""
            <article><h1>\(title)</h1><div class="hero-caption hero-caption-vertical">\(caption)</div>
            <figure><img src="/beast.jpg" width="740" height="500"></figure>
            <div class="hero-caption hero-caption-horizontal">\(caption)</div><div>\(story)</div></article>
            """))
        #expect(try article.text().components(separatedBy: caption).count == 2)
        #expect(try article.text().hasPrefix(caption))
    }

    @Test
    func theAuthorsBiographyUnderTheTitleIsLeftOut() throws {
        let article = try article(extract("""
            <section><h1>\(title)</h1><div class="authors"><div class="author"><span class="author">Holly Borla</span>
            <div class="about">Holly Borla is a member of the core team, and the manager of the language team at Apple.</div></div></div>
            <div>\(story)</div></section>
            """))
        #expect(try article.text() == SwiftSoup.parse(story).text())
    }

    @Test(arguments: [
        "<footer class='x'><p>&copy;2006-2026 Reactor, LLC. All rights reserved.</p></footer>",
        "<div><p>&copy;2006-2026 Reactor, LLC.<br>All rights reserved.</p></div>",
        "<section><h2>We do newsletters, too</h2><p>Discover tips, guides, and best practices in our newsletter.</p></section>",
        "<section><ul><li><a href='https://github.example.com/'>GitHub</a> Build what is next on GitHub, the place for anyone to build anything.</li></ul></section>",
        "<div id='notice'><p>Reactor participates in the Bookshop.org and Amazon.com affiliate programs, designed to provide a means for sites to earn commissions by linking to books. In more human terms, this means that we are paid.</p></div>",
        "<div><p>PayPal, Venmo (@reactor), Patreon and Crypto!</p></div>",
    ])
    func whatTheSitePutsBelowTheTextIsLeftOut(box: String) throws {
        let article = try article(extract("<main><h1>\(title)</h1><div>\(story)</div>\(box)</main>"))
        #expect(try article.text() == SwiftSoup.parse(story).text())
    }

    @Test(arguments: [
        "He writes a weekly newsletter.",
        "PayPal, Venmo and Cash App all said no.",
        "Discover how our newsletter grew, and what it cost us to keep it going for as long as we did, in the pages that follow this one.",
        "Copyright law is a muddle, and all rights reserved is a phrase few can explain.",
    ])
    func aShortSentenceAboutTheSameThingsIsKept(sentence: String) throws {
        let article = try article(extract("<article><h1>\(title)</h1>\(first)<p>\(sentence)</p>\(last)</article>"))
        #expect(try article.text().contains(sentence))
    }

    @Test
    func aSectionThatIsOnlyAHeadingIsLeftOutBelowTheText() throws {
        let article = try article(extract("<main><h1>\(title)</h1>\(story)<hr><div><h2>Continue Reading</h2></div></main>"))
        #expect(try article.text() == SwiftSoup.parse(story).text())
    }

    @Test
    func whatBelongsToTheArticleAroundTheTextStays() throws {
        let article = try article(extract("""
            <div class="page"><div class="top"><div><a href="/uploads/lead.jpg"><img src="https://www.example.com/lead.jpg"></a>\
            <p class="media-caption">Photo: Grace Hopper</p></div></div><div class="content">\(story)</div>
            <div class="more"><h2>Know Before You Go</h2><p>Tours are available for much of the year, and parking is free.</p></div></div>
            """))
        let text = try article.text()
        #expect(text.hasPrefix("Photo: Grace Hopper The first paragraph"))
        #expect(text.hasSuffix("should follow. Know Before You Go Tours are available for much of the year, and parking is free."))
        #expect(try article.select("img").count == 1)
    }

    /// WordPress calls the lead photo a thumbnail, whatever its size.
    @Test(arguments: [
        "<figure><img class='attachment-post-thumbnail wp-post-image' src='https://www.example.com/lead.jpg' width='2560' height='1843'></figure>",
        "<div class='post-thumbnail'><img src='https://www.example.com/lead.jpg' width='1200' height='800'></div>",
    ])
    func aLeadPhotoCalledAThumbnailIsKept(photo: String) throws {
        #expect(try article(extract("<article>\(photo)\(story)</article>")).select("img").count == 1)
    }

    @Test(arguments: [
        "<div class='thumbnail'><img src='https://www.example.com/a.jpg' width='150' height='100'></div>",
        "<div class='thumbnails'><img src='https://www.example.com/a.jpg' width='800'><img src='https://www.example.com/b.jpg' width='800'></div>",
        "<a href='/other'><img class='thumbnail' src='https://www.example.com/a.jpg' width='800' height='600'></a>",
    ])
    func otherThumbnailsAreLeftOut(thumbnail: String) throws {
        #expect(try article(extract("<article>\(thumbnail)\(story)</article>")).select("img").isEmpty())
    }

    @Test
    func aDeckSetAsAHeadingBecomesAParagraph() throws {
        let deck = "Celebrate with writing from the archives of our magazine"
        let article = try article(extract(
            "<article><h4>\(deck)</h4>\(story)</article>",
            head: "<meta property='og:description' content='\(deck)'>"
        ))
        #expect(try article.select("h4").isEmpty())
        #expect(try article.select("p").first()?.text() == deck)
    }

    // MARK: - Between the paragraphs

    @Test(arguments: [
        "<div class='insert-post-ads'><span>Article continues after advertisement</span></div>",
        "<div id='headlineaudio'><div class='audio-module'><h4 class='audio-module-title'>A Story</h4><a class='audio-module-listen' href='https://media.example.com/a.mp3'><b>Listen</b> <span>· </span><span>3:53</span></a><ul class='audio-module-more-tools'><li><a href='https://media.example.com/a.mp3'>Download</a></li><li><b><code>&lt;iframe src='https://www.example.com/player'&gt;</code></b></li></ul></div></div>",
        "<div class='podcast-tools podcast-tools--1'><img src='https://www.example.com/show.jpg' alt='SW'><p>All Things Considered</p></div>",
        "<div class='teads-inread'><div><div class='teads-ui-components-label'>ADVERTISING</div><div class='teads-player'></div></div></div>",
        "<div class='gated-content-cta'><h2>Join All Access to unlock our archive</h2><p>Get access to everything we have ever published, plus exclusive features, with a subscription to the site.</p></div>",
        "<div data-audience='non-subscriber'>Meet <a href='/workshops'>our workshops</a> on design.</div>",
        "<div class='author__desc'><h4>About The Author</h4><p>Ada Byron is a researcher and the author of several books. <a href='/author/ada'>More about Ada</a></p></div>",
        "<ul><li><a href='https://www.facebook.com/sharer.php?u=x'><img src='https://www.example.com/share_face.png'></a></li><li>Share on <a href='https://TwItTeR.com/intent/tweet?text=x'>Twitter</a></li></ul>",
        "<span class='mw-editsection'>[edit]</span>",
        "<div><h4>Email Newsletter</h4><div>Weekly tips on design. Trusted by 182,000+ folks.</div></div>",
    ])
    func furnitureInTheTextIsLeftOut(box: String) throws {
        let article = try article(extract("<article>\(first)\(middle)\(box)\(last)</article>"))
        let expected = try SwiftSoup.parse(story).text()
        #expect(try article.text() == expected)
        #expect(try article.select("img").isEmpty())
    }

    // MARK: - After the last paragraph

    @Test(arguments: [
        "<div><span>See More : </span><ul><li><a href='/culture'>Culture</a></li><li><a href='/life'>Life</a></li></ul></div>",
        "<p><strong>Related Content:</strong></p><p><a href='/one'>An Older Story About the Same Thing, Told at Length</a></p><p><a href='/two'>And Another</a></p>",
        "<h2>Deck the halls with these tales</h2><article><h3><a href='/one'>What I Learned</a></h3><p>“It is always winter but never spring.”</p></article><article><h3><a href='/two'>Playing the Part</a></h3><p>“Bob is legendary among the tight-knit fraternity of those who do this sort of work, and he says that he always will be.”</p></article>",
        "<div class='card'><a href='/one'><img src='https://www.example.com/c.jpg'></a><p>By Sarah</p><p>June 13, 2023</p><h3><a href='/one'>Another story</a></h3></div>",
        "<p>Relat\u{AD}ed Con\u{AD}tent:</p><p><a href='/one'>A Christ\u{AD}mas Car\u{AD}ol</a></p>",
        "<div>See All Posts About</div><div><a href='/tag/a'>Fairy Tales</a> <a href='/tag/b'>Romance</a></div>",
        "<p>Enjoying Reactor? Subscribe to our free newsletter.</p>",
        "<p>Based in Seoul, Ada Byron writes and broadcasts on cities and culture. Her latest book is out now, and more are on the way.</p>",
        "<h3>Edit this listing</h3><div>Make an Edit</div><div>Add Photos</div>",
    ])
    func otherStoriesAfterTheTextAreLeftOut(tail: String) throws {
        let article = try article(extract("<article>\(story)\(tail)</article>"))
        #expect(try article.text() == SwiftSoup.parse(story).text())
        #expect(try article.select("img").isEmpty())
    }

    @Test
    func aPageOfStoryCardsKeepsThem() throws {
        let cards = (1...4).map {
            "<article><h3><a href='/story-\($0)'>Story number \($0)</a></h3><p>A summary of story number \($0), long enough to be read as a paragraph of its own, which is what this page is made of.</p></article>"
        }
        let article = try article(extract("<main><article>\(first)\(cards.joined())</article></main>"))
        #expect(try article.select("h3").count == 4)
    }

    // MARK: - The header

    @Test(arguments: [
        ("What is a risk? | Aeon Essays", "Aeon", "What is a risk?"),
        ("What is a risk? | Essays", "Aeon", "What is a risk? | Essays"),
        ("Apple - Reactor", "Reactor", "Apple"),
    ])
    func aTitleLosesTheNameOfTheSite(raw: String, site: String, expected: String) {
        #expect(ArticleMetadataCleanup.title(raw, siteName: site, host: "www.example.com", headings: [raw]) == expected)
    }

    /// The first copy and the full one read the title from different places,
    /// and it must not change under the reader when one replaces the other.
    @Test
    func bothCopiesTakeTheHeadlineOnThePage() throws {
        let page = """
            <html><head><title>To flourish, you need a theory of risk | Aeon Essays</title><meta property="og:site_name" content="Aeon">
            </head><body><header><h1>Aeon</h1></header><div><h1>What is a non-foolish risk?</h1></div><main><div>\(story)</div></main></body></html>
            """
        let content = "<div>\(story)</div>"
        let first = try RenderedArticleExtractor.extract(renderedHTML: page, sourceURL: sourceURL)
        let full = try RenderedArticleExtractor.extract(
            renderedHTML: page,
            sourceURL: sourceURL,
            readability: MozillaReadabilityResult(
                title: "To flourish, you need a theory of risk",
                content: content,
                textContent: try SwiftSoup.parse(content).text()
            )
        )
        #expect(first.title == "What is a non-foolish risk?")
        #expect(full.title == first.title)
    }

    @Test
    func aTitleThatSaysMoreThanThePagesHeadingIsKept() throws {
        let page = """
            <html><head><title>Basilica of the Sacred Heart in Notre Dame - Atlas Obscura</title><meta property="og:site_name" content="Atlas Obscura">
            <meta property="og:title" content="Basilica of the Sacred Heart in Notre Dame"></head><body><article><h1>Basilica of the Sacred Heart</h1>\(story)</article></body></html>
            """
        #expect(try RenderedArticleExtractor.extract(renderedHTML: page, sourceURL: sourceURL).title == "Basilica of the Sacred Heart in Notre Dame")
    }

    @Test(arguments: [
        "<h2>\u{201C}To flourish, you need a theory of risk\u{201D}</h2><h1>Sign up to our daily newsletter</h1>",
        "<h1>The first of two headlines here</h1><h1>The second of two headlines here</h1>",
        "<aside><h1>Sign up to our daily newsletter</h1></aside>",
    ])
    func aHeadingThatIsNotTheHeadlineIsNotTheTitle(headings: String) throws {
        let page = "<html><head><title>To flourish, you need a theory of risk</title></head><body>\(headings)<main><div>\(story)</div></main></body></html>"
        let content = "<div>\(story)</div>"
        let result = try RenderedArticleExtractor.extract(
            renderedHTML: page,
            sourceURL: sourceURL,
            readability: MozillaReadabilityResult(title: "To flourish, you need a theory of risk", content: content, textContent: try SwiftSoup.parse(content).text())
        )
        #expect(result.title == "To flourish, you need a theory of risk")
    }

    @Test(arguments: [
        ("Added By lewdinih", "lewdinih"), ("Posted by Ada Byron", "Ada Byron"), ("John Q on", "John Q"), ("About The Author", nil),
    ] as [(String, String?)])
    func aBylineIsOnlyTheName(raw: String, expected: String?) {
        #expect(ArticleMetadataCleanup.byline(raw) == expected)
    }

    @Test
    func theAuthorAndDateAreReadFromTheLineAboveTheText() throws {
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: """
                <html><head><title>A school of thought</title></head><body><article><h1>A school of thought</h1>\
                <p class="author_and_date">by <span class="author">John Q</span> on \
                <abbr class="published" title="2026-12-21">December 21, 2026</abbr></p>\(story)</article></body></html>
                """,
            sourceURL: sourceURL
        )
        #expect(extraction.author == "John Q")
        #expect(extraction.publishedAt == parseDate("2026-12-21"))
        #expect(try article(extraction).text().hasPrefix("The first paragraph"))
    }

    @Test(arguments: ["2026-12-22 13:00:00 +0000 UTC", "2026-12-22T13:00:00Z", "2026-12-22T13:00:00+0000"])
    func datesAreReadHoweverTheyAreWritten(raw: String) {
        #expect(parseDate(raw) == Date(timeIntervalSince1970: 1_797_944_400))
    }

    // New Atlas leaves out the time zone. The day is then the one it says.
    @Test(arguments: ["2026-12-22T23:49:37.528", "2026-12-22T00:10:37", "2026-12-22T00:10", "2026-12-22 23:49:37"])
    func aTimeWithoutAZoneKeepsItsDay(raw: String) throws {
        let date = try #require(parseDate(raw))
        #expect(Calendar.current.isDate(date, inSameDayAs: try #require(parseDate("2026-12-22"))))
    }

    @Test(arguments: ["December 22, 2026", "Dec 22, 2026", "22 December 2026"])
    func daysAreReadHoweverTheyAreWritten(raw: String) {
        #expect(parseDate(raw) == parseDate("2026-12-22"))
    }
}
