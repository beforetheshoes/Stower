import Foundation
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
}
