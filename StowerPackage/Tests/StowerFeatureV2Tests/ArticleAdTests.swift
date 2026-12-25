import Foundation
@testable import StowerFeature
import SwiftSoup
import Testing

/// Advertisements set between the paragraphs of an article, and the
/// articles about advertising that must not lose anything to them.
@Suite
struct ArticleAdTests {
    private let sourceURL = URL(string: "https://www.example.com/story")!
    private let first = """
        <p>The first paragraph of the story, which is long enough to be taken for prose, says so, \
        and then carries on for a while longer to be sure of it.</p>
        """
    private let last = """
        <p>The closing paragraph of the story, which is also long enough to be taken for prose, \
        and which nothing but the furniture of the page should follow.</p>
        """

    private func article(_ insert: String) throws -> Element {
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: "<html><head><title>A story</title></head><body><article>\(first)\(insert)\(last)</article></body></html>",
            sourceURL: sourceURL
        )
        return try #require(try SwiftSoup.parse(extraction.readerHTML).select("#stower-reader-article").first())
    }

    private static let banner = """
        <a href="https://sponsor.example.org/offer"><img src="https://cdn.example.com/banner.png" alt="Banner 728x90"></a>
        """

    @Test(arguments: [
        // The Assembly: a label and a banner, in a box the site calls an ad.
        """
        <aside class="scaip scaip-1"><div class="newspack_global_ad scaip-1 fixed-height"><div class="newspack-broadstreet-ad">\
        <broadstreet-zone zone-id="1"><div><div class="broadstreet-label-container"><span>PAID ADVERTISEMENT</span></div>\
        <span>\(banner)</span></div></broadstreet-zone></div></div></aside>
        """,
        // The same with none of its names, as Readability can leave it.
        "<div><div><span>PAID ADVERTISEMENT</span></div><span>\(banner)</span></div>",
        "<p>Paid Advertisement</p>\(banner)",
        "<p>Paid Advertisement</p><p>\(banner)</p>",
        "<p>Paid advertisement</p>",
        "<p>— Advertisement —</p>",
        "<p>Advertisement - scroll to continue</p>",
        "<p>Story continues below advertisement</p>",
        "<p>Sponsored</p>",
        "<div class='leaderboard_ad'>\(banner)</div>",
        "<div class='ad-container-after-paragraph'>\(banner)</div>",
        "<div class='row-mid-content-ad'>\(banner)</div>",
        "<div id='div-gpt-ad-123-0'>\(banner)</div>",
        "<ins class='adsbygoogle'>\(banner)</ins>",
        "<div><iframe src='https://1a2b.safeframe.googlesyndication.com/safeframe/1-0-46/html/container.html'></iframe></div>",
        // New Atlas: a video ad, and the frames it counts its viewers with.
        """
        <div id="player"><div style="position: relative;"><iframe src="https://imasdk.googleapis.com/js/core/bridge3.803.0_en.html"></iframe></div>\
        <div style="width: 0px; height: 0px;"><iframe width="0" height="0" style="height:0px;width:0px;display:none;" \
        src="https://sync.example.net/user_sync.html"></iframe></div>\
        <iframe width="1" height="1" src="https://rtb.example.net/?usync=1"></iframe>\
        <iframe style="width: 0; height: 0" src="https://cs.example.net/sync-iframe"></iframe></div>
        """,
        "<p><a href='https://ad.adnetwork.com/click/1'><img src='https://cdn.example.com/banner.png'></a></p>",
        "<p><a href='https://sponsor.example.org' data-href='https://ad.adnetwork.com/click/1'><img src='https://cdn.example.com/b.png'></a></p>",
    ])
    func anAdBetweenTheParagraphsIsLeftOut(insert: String) throws {
        let article = try article(insert)
        #expect(try article.select("img, iframe, a").isEmpty())
        #expect(try article.text() == SwiftSoup.parse(first + last).text())
    }

    @Test(arguments: [
        "<h2>Advertising</h2><p>It pays for most of what we read.</p>",
        "<h2>Sponsored</h2><p>That is the word they use.</p>",
        "<h2>Sponsored posts</h2><p>Some of them say so.</p>",
        "<h2 class='has-ads'>What came next</h2>",
        "<h2 id='rome-in-100-ad'>Rome in 100 AD</h2>",
        "<p>The label said “Paid advertisement” in small letters.</p>",
        "<p class='no-ads'>A short line.</p>",
        // Polygon names the paragraphs its ads are put next to.
        "<p class='adsninja-injected-repeatable-ad-afterend'>Now find the lighthouse.</p>",
        "<p class='adsninja-injected-repeatable-ad-afterend'>Head out to the island after nine in the evening, and you will hear two "
            + "men arguing; climb the ladder to the platform, then go right, and climb once more.</p>",
        "<div class='mid-ad-anchor'>Head out to the island after nine in the evening, and you will hear two men arguing; climb the "
            + "ladder to the platform, then go right, and climb once more.</div>",
        "<div class='tag-ad-blocking'>Another short line.</div>",
        "<p>Try <a href='https://ads.google.com/home'>Google Ads</a> yourself.</p>",
    ])
    func wordsAboutAdvertisingStay(insert: String) throws {
        let kept = try SwiftSoup.parse(insert).text()
        #expect(try article(insert).text().contains(kept))
    }

    @Test(arguments: [
        // An empty ad slot, then the article's own photo.
        "<p>Paid advertisement</p><figure><img src='https://cdn.example.com/own.jpg'><figcaption>The office.</figcaption></figure>",
        "<p>Paid advertisement</p><p><img src='https://cdn.example.com/own.jpg'></p>",
        "<p>Paid advertisement</p><p><a href='https://www.example.com/own-large.jpg'><img src='https://cdn.example.com/own.jpg'></a></p>",
        "<figure class='vintage-ad'><img src='https://cdn.example.com/own.jpg'><figcaption>A poster from 1920.</figcaption></figure>",
        "<p><a href='https://www.ad.nl/story'><img src='https://cdn.example.com/own.jpg'></a></p>",
    ])
    func theArticlesOwnPicturesStay(insert: String) throws {
        let article = try article(insert)
        #expect(try article.select("img").count == 1)
        #expect(try !article.text().contains("Paid advertisement"))
    }

    @Test(arguments: [
        "<iframe src='https://charts.example.net/1'></iframe>",
        "<iframe width='100%' height='0' src='https://charts.example.net/1'></iframe>",
        "<iframe width='1' height='1' style='width: 100%; height: 400px' src='https://charts.example.net/1'></iframe>",
        "<iframe width='0' height='0' style='max-width: 1px; width: 100%; min-height: 1px; height: 100%' src='https://charts.example.net/1'></iframe>",
    ])
    func aFrameThatCanBeSeenStays(frame: String) throws {
        #expect(try article(frame).select("a[href=https://charts.example.net/1]").count == 1)
    }

    @Test
    func aSitesOwnAppealInAPopUpIsLeftOut() throws {
        let article = try article("""
            <div class="newspack-popup-container newspack-popup newspack-inline-popup"><h2>A quick note before January 3</h2>\
            <p>We want to keep on doing what we have been doing, and reader support is what makes that possible, year after year, \
            for everyone who reads us.</p></div>
            """)
        #expect(try article.text() == SwiftSoup.parse(first + last).text())
    }
}
