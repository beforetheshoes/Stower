import ConcurrencyExtras
import Foundation
import StowerData
@testable import StowerFeature
import Testing
import WebKit

/// What a site shows instead of an article, or after the start of one, is
/// not the article, and Stower says so.
@MainActor
@Suite(.serialized)
struct RefusedAndMembersOnlyCaptureTests {
    private static let paragraph = """
        <p>The keeper wrote down the height of the tide each morning, and after forty years the notebooks filled a wall. Nobody had asked for them, but the harbour was dredged by them, and the bridge was built to clear them.</p>
        """
    private static let wall = """
        <div class="cta"><div><h2>This post is for paid members only</h2>
        <div>Become a paid member for unlimited access to every article and more.</div><a href="/membership">Subscribe</a></div>
        <div>Already have an account? <a href="/signin">Sign in</a></div></div>
        """

    private static func page(_ body: String, head: String = "") -> LocalSite.Page {
        LocalSite.Page(body: """
            <!doctype html><html><head><title>The Tide Notebooks</title>\(head)</head>
            <body><header><a href="/signin">Sign in</a> <a href="/membership">Subscribe</a></header>
            <main><h1>The Tide Notebooks</h1><article><div>\(body)</div></article></main></body></html>
            """)
    }

    private func capture(_ page: LocalSite.Page) async throws -> CapturedWebArticle {
        let site = try LocalSite(["/post": page])
        defer { site.stop() }
        let url = try await site.start().appending(path: "post")
        let captured = try await WebArticleCaptureClient.live.capture(url)
        try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent())
        return captured
    }

    // MARK: - Refused

    @Test(.timeLimit(.minutes(1)), arguments: ["401 Unauthorized", "403 Forbidden", "429 Too Many Requests"])
    func aRefusalIsNeverCapturedAsTheArticle(status: String) async throws {
        var refusal = Self.page("<p>Your access has been blocked. Our security system stopped this request.</p>" + Self.paragraph)
        refusal.status = status
        await #expect(throws: SiteVerificationRequiredError.self) {
            _ = try await capture(refusal)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func thePageTheUserOpensSaysWhenTheSiteStillRefuses() async throws {
        var refusal = Self.page("<p>Your access has been blocked.</p>")
        refusal.status = "403 Forbidden"
        let site = try LocalSite(["/post": refusal])
        defer { site.stop() }
        let url = try await site.start().appending(path: "post")
        let page = SiteVerificationPage(url: url, dataStore: .nonPersistent()) { _ in }
        let (events, continuation) = AsyncStream<SiteVerificationPage.Event>.makeStream()
        page.onEvent = { continuation.yield($0) }
        var iterator = events.makeAsyncIterator()

        page.load()
        #expect(await iterator.next() == .refused)

        // Let in after all: the refusal was not the last word.
        let article = Self.page(Self.paragraph)
        site.pages.withValue { $0["/post"] = article }
        page.load()
        #expect(await iterator.next() == .passed)
    }

    // MARK: - Members only

    @Test(.timeLimit(.minutes(1)))
    func anArticleShownToMembersOnlyIsReportedAsThat() async throws {
        await #expect(throws: URLIngestionError.membersOnly) {
            _ = try await capture(Self.page(Self.wall))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theStartOfAMembersOnlyArticleIsSavedAndSaysSo() async throws {
        let captured = try await capture(Self.page(Self.paragraph + Self.paragraph + Self.wall))

        #expect(captured.ingestion.plainText.contains("the bridge was built to clear them"))
        #expect(!captured.ingestion.plainText.contains("paid members only"))
        #expect(!captured.ingestion.plainText.contains("Already have an account"))
        #expect(captured.ingestion.processingState == .partial)
        #expect(captured.ingestion.processingError == MembersOnlyWall.partialArticleWarning)
        #expect(captured.artifact.warnings == [MembersOnlyWall.partialArticleWarning])
    }

    /// Some sites draw the block where the saved HTML does not reach, and
    /// say in their description of the article that it is not free.
    @Test(.timeLimit(.minutes(1)))
    func aBlockDrawnOutsideTheDocumentIsNoticed() async throws {
        let captured = try await capture(Self.page(
            Self.paragraph + Self.paragraph + """
                <div id="host"></div><script>
                document.getElementById('host').attachShadow({mode: 'open'}).innerHTML =
                    '<div><p>Keep reading.</p><a href="/buy">Subscribe</a><p>Already have an account? <a href="/login">Sign In</a></p></div>';
                </script>
                """,
            head: """
                <script type="application/ld+json">{"@type":"NewsArticle","isAccessibleForFree":false}</script>
                """
        ))
        #expect(captured.artifact.warnings == [MembersOnlyWall.partialArticleWarning])
    }

    /// A subscriber who is signed in gets the whole article, which its site
    /// still describes as not free.
    @Test(.timeLimit(.minutes(1)))
    func anArticleShownInFullIsNotCalledCutShort() async throws {
        let captured = try await capture(Self.page(
            Self.paragraph + Self.paragraph,
            head: "<script type=\"application/ld+json\">{\"@type\":\"NewsArticle\",\"isAccessibleForFree\":false}</script>"
        ))
        #expect(captured.artifact.warnings.isEmpty)
    }

    /// The site's own header offers a sign-in above every article.
    @Test(.timeLimit(.minutes(1)))
    func aSignInOfferInTheSitesHeaderIsNoSign() async throws {
        var page = Self.page(
            Self.paragraph + Self.paragraph,
            head: "<script type=\"application/ld+json\">{\"@type\":\"NewsArticle\",\"isAccessibleForFree\":false}</script>"
        )
        page.body = page.body.replacingOccurrences(
            of: "<header>", with: "<header><p>Already a subscriber? <a href=\"/signin\">Log in</a></p>"
        )
        let captured = try await capture(page)
        #expect(captured.artifact.warnings.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func anArticleThatOnlyWritesAboutMembershipIsNotCalledCutShort() async throws {
        let captured = try await capture(Self.page(
            Self.paragraph + "<p>The sign said: “This post is for paid members only.” We laughed.</p>" + Self.paragraph
                + "<div hidden>Subscribe to continue reading this article. <a href=\"/signin\">Sign in</a></div>"
                + "<div>Sign up for our newsletter. <a href=\"/signup\">Subscribe</a></div>"
        ))
        #expect(captured.artifact.warnings.isEmpty)
        #expect(captured.ingestion.plainText.contains("We laughed"))
    }

    // MARK: - The rest is in the page, hidden

    /// The rest of the article, which the site sends to everyone and hides:
    /// some of it beside the part it shows, the rest in a box of its own.
    private static let hiddenParagraph = """
        <p class="qXz" style="display:none">Withheld: the harbour board kept its own figures, and for a decade nobody compared the two sets of numbers.</p>
        """
    private static let hiddenParagraphs = hiddenParagraph + hiddenParagraph + hiddenParagraph
    private static let hiddenRemainder = """
        <div class="article-paywall-hide" style="display:none">\(hiddenParagraphs)
        <div><div class="qXz" style="display:none"><figure><img src="/withheld.svg" alt="">
        <figcaption>Withheld caption: the second notebook.</figcaption></figure></div></div>\(hiddenParagraphs)</div>
        """
    /// The offer a script puts at the point where the text stops.
    private static let offer = """
        <div id="offer"><div class="components"><div><div class="logo"></div>
        <div>Unlock all articles by subscribing to this <br>international offer</div>
        <div><div><div><h3>Everything Weekly</h3><div>Harbour Premium, Tide Premium &amp; The Pilot</div></div>
        <div><div>Pay just</div><div><div>$8</div><div>$2</div></div><div>per week ongoing</div></div>
        <div><a href="/offers"><span>See all offers</span></a></div><div>Renews $2 per week</div></div></div>
        <div>Already a subscriber? <a href="/account">Sign in here</a></div>
        <div><div><span>Or</span></div><button title="Subscribe with a big company"></button></div></div></div></div>
        """
    private static let offerScript = """
        <script>document.getElementById('offer-place').outerHTML = `\(offer)`;</script>
        """
    private static let slides = """
        <div class="gallery"><div class="slide"><img src="/shown.svg" alt=""></div>
        <div class="slide" style="display:none"><img src="/slide.svg" alt=""><p>Slide caption: the tide gauge, seen from the end of the long pier in winter, with its keeper beside it.</p></div></div>
        """
    /// What a site says of an article it lets search engines read.
    private static let saysItIsFree = """
        <script type="application/ld+json">{"@type":"NewsArticle","isAccessibleForFree":"true"}</script>
        """

    private static func drawing(width: Int) -> LocalSite.Page {
        LocalSite.Page(contentType: "image/svg+xml", body: """
            <svg xmlns="http://www.w3.org/2000/svg" width="\(width)" height="\(width)"><rect width="\(width)" height="\(width)"/></svg>
            """)
    }

    private func captureWithPictures(_ page: LocalSite.Page) async throws -> CapturedWebArticle {
        var pages = ["/post": page]
        for name in ["withheld", "shown", "slide", "late"] {
            pages["/\(name).svg"] = Self.drawing(width: 640)
        }
        for width in [16, 320, 1440] {
            pages["/photo-\(width).svg"] = Self.drawing(width: width)
        }
        let site = try LocalSite(pages)
        defer { site.stop() }
        let url = try await site.start().appending(path: "post")
        let captured = try await WebArticleCaptureClient.live.capture(url)
        try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent())
        return captured
    }

    private func pictures(in captured: CapturedWebArticle) -> [String] {
        captured.ingestion.document.blocks.compactMap { block in
            guard case let .figure(media) = block else { return nil }
            return URL(string: media.sourceURL)?.lastPathComponent
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anOfferOverAHiddenRemainderEndsTheArticleThere() async throws {
        let captured = try await captureWithPictures(Self.page(
            Self.paragraph + Self.slides + Self.paragraph + Self.slides.replacingOccurrences(of: "slide.svg", with: "late.svg")
                + Self.hiddenParagraphs + "<div id=\"offer-place\"></div>" + Self.offerScript + Self.hiddenRemainder,
            head: Self.saysItIsFree
        ))

        let text = captured.ingestion.plainText
        #expect(text.contains("the bridge was built to clear them"))
        for part in ["Unlock all articles", "Everything Weekly", "Premium", "Pay just", "$2", "per week", "Already a subscriber"] {
            #expect(!text.contains(part), "The offer is in the article: \(part)")
        }
        #expect(!text.contains("Withheld"))
        #expect(pictures(in: captured) == ["shown.svg", "slide.svg", "late.svg"])
        #expect(captured.ingestion.processingState == .partial)
        #expect(captured.artifact.warnings == [MembersOnlyWall.partialArticleWarning])
    }

    /// The page stands still while the site finds out who is reading. Saved
    /// before the offer is there, it could be saved while the offer arrives.
    @Test(.timeLimit(.minutes(1)))
    func anOfferThatTakesItsTimeIsWaitedFor() async throws {
        let captured = try await captureWithPictures(Self.page(
            Self.paragraph + Self.paragraph + Self.hiddenParagraphs + "<div id=\"offer-place\"></div>" + Self.hiddenRemainder
                + Self.offerScript
                    .replacingOccurrences(of: "<script>", with: "<script>setTimeout(() => { ")
                    .replacingOccurrences(of: "</script>", with: " }, 3500);</script>")
        ))

        #expect(captured.ingestion.plainText.hasSuffix("the bridge was built to clear them."))
        // The offer was on the page, and was known for what it is.
        #expect(captured.ingestion.sourceHTML.contains(#"<div id="offer" data-stower-hidden="1">"#))
        #expect(pictures(in: captured).isEmpty)
        #expect(captured.artifact.warnings == [MembersOnlyWall.partialArticleWarning])
    }

    /// Some sites send every article with its rest hidden, and show it to
    /// everyone when it turns out to be free.
    @Test(.timeLimit(.minutes(1)))
    func aFreeArticleWhoseRestIsShownLateIsSavedWhole() async throws {
        let early = LockIsolated<[IngestionResult]>([])
        let captured = try await WebCaptureProgress.$onText.withValue({ text in
            early.withValue { $0.append(text) }
        }, operation: {
            try await captureWithPictures(Self.page(
                Self.paragraph + Self.paragraph + Self.paragraph + Self.hiddenParagraphs + Self.hiddenRemainder + """
                    <script>setTimeout(() => {
                      document.querySelectorAll('.qXz').forEach((el) => el.removeAttribute('style'));
                      const box = document.querySelector('.article-paywall-hide');
                      box.removeAttribute('style'); box.removeAttribute('class');
                    }, 3500);</script>
                    """
            ))
        })

        #expect(captured.ingestion.plainText.components(separatedBy: "Withheld: the harbour board").count == 10)
        #expect(pictures(in: captured) == ["withheld.svg"])
        #expect(captured.artifact.warnings.isEmpty)
        #expect(early.value.map { $0.plainText.contains("Withheld") } == [true])
    }

    /// The site may never say anything more, and has not shown the rest then.
    @Test(.timeLimit(.minutes(1)))
    func aHiddenRemainderWithoutAnOfferIsLeftOut() async throws {
        let captured = try await captureWithPictures(Self.page(
            Self.paragraph + Self.paragraph + Self.hiddenParagraphs + Self.hiddenRemainder,
            head: Self.saysItIsFree
        ))

        #expect(captured.ingestion.plainText.contains("the bridge was built to clear them"))
        #expect(!captured.ingestion.plainText.contains("Withheld"))
        #expect(pictures(in: captured).isEmpty)
        #expect(captured.artifact.warnings == [MembersOnlyWall.partialArticleWarning])
    }

    /// Hiding things is given up on a page it would leave almost nothing of,
    /// but that little may be all the site shows.
    @Test(.timeLimit(.minutes(1)))
    func aRemainderFarLongerThanThePartShownIsLeftOut() async throws {
        let remainder = String(repeating: Self.hiddenRemainder, count: 6)
        let captured = try await captureWithPictures(Self.page(
            Self.paragraph + "<div id=\"offer-place\"></div>" + Self.offerScript + remainder
        ))

        #expect(captured.ingestion.plainText.contains("the bridge was built to clear them"))
        #expect(!captured.ingestion.plainText.contains("Withheld"))
        #expect(captured.artifact.warnings == [MembersOnlyWall.partialArticleWarning])
    }

    /// The text handed over early is saved and shown, too.
    @Test(.timeLimit(.minutes(1)))
    func textReportedDuringTheCaptureLeavesTheRemainderOut() async throws {
        let early = LockIsolated<[IngestionResult]>([])
        _ = try await WebCaptureProgress.$onText.withValue({ text in
            early.withValue { $0.append(text) }
        }, operation: {
            try await captureWithPictures(Self.page(
                Self.paragraph + Self.paragraph + Self.paragraph + Self.hiddenParagraphs
                    + "<div id=\"offer-place\"></div>" + Self.offerScript + Self.hiddenRemainder
            ))
        })

        #expect(early.value.count == 1)
        #expect(early.value.first?.plainText.contains("the bridge was built to clear them") == true)
        #expect(early.value.first?.plainText.contains("Withheld") == false)
    }

    @Test
    func aPageThatHidesTheRestIsNotReadWithoutRenderingIt() async throws {
        let url = try #require(URL(string: "https://example.com/post"))
        let shown = Self.paragraph + Self.paragraph + Self.paragraph
        func text(_ body: String) async throws -> String? {
            try await ReadableTextClient.readableText(html: Self.page(body).body, sourceURL: url, finalURL: url)?.plainText
        }

        #expect(try await text(shown + Self.hiddenParagraphs + Self.hiddenRemainder) == nil)
        #expect(try await text(shown + Self.hiddenRemainder) == nil)
        #expect(try await text(shown + Self.slides)?.contains("the bridge was built to clear them") == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func hiddenSlidesOfAFreeArticleAreKept() async throws {
        let captured = try await captureWithPictures(Self.page(
            Self.paragraph + Self.slides + Self.paragraph + Self.slides.replacingOccurrences(of: "slide.svg", with: "withheld.svg")
        ))
        #expect(pictures(in: captured) == ["shown.svg", "slide.svg", "withheld.svg"])
        #expect(captured.artifact.warnings.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func anArticleThatMentionsSubscribingIsNotCalledCutShort() async throws {
        let captured = try await capture(Self.page(
            Self.paragraph + "<p>“Unlock all articles by subscribing,” said the poster. <a href=\"/posters\">Subscribe</a>, it said.</p>"
                + Self.paragraph + "<div>Already a subscriber? <a href=\"/account\">Sign in here</a></div>"
                + "<details><summary>More</summary>\(Self.paragraph)</details>",
            head: Self.saysItIsFree
        ))
        #expect(captured.artifact.warnings.isEmpty)
        #expect(captured.ingestion.plainText.contains("said the poster"))
    }

    // MARK: - Pictures a script fills in

    /// The script that swaps these in waits for them to be scrolled to.
    @Test(.timeLimit(.minutes(1)), arguments: [[16, 320, 1440], [1440, 320, 16]])
    func aTinyStandInIsReplacedByAListedPicture(widths: [Int]) async throws {
        let list = widths.map { "/photo-\($0).svg \($0)w" }.joined(separator: ",")
        let captured = try await captureWithPictures(Self.page(
            Self.paragraph + "<figure><img class=\"article-media__image responsively-lazy\" src=\"/photo-16.svg\" data-srcset=\"\(list)\" alt=\"\"></figure>"
                + Self.paragraph
        ))
        #expect(pictures(in: captured) == ["photo-1440.svg"])
    }

    @Test(arguments: [[16, 320, 1440], [1440, 320, 16]])
    func aTinyStandInIsReplacedInTextReadWithoutRendering(widths: [Int]) throws {
        let base = try #require(URL(string: "https://example.com/post"))
        let list = widths.map { "/photo-\($0).jpg?a=1&amp;w=\($0) \($0)w" }.joined(separator: ",")
        let html = """
            <html><body><img src="/photo-16.jpg?a=1&amp;w=16" data-srcset="\(list)">
            <img src="/full.jpg" data-srcset="\(list)"></body></html>
            """
        let promoted = try ReadableTextClient.promotingDeferredImages(html, baseURL: base)
        #expect(promoted.contains(#"src="https://example.com/photo-1440.jpg?a=1&amp;w=1440""#))
        #expect(promoted.contains(#"src="/full.jpg""#))
    }
}
