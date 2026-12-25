import ConcurrencyExtras
import Foundation
import StowerData
@testable import StowerFeature
import Testing
import WebKit

/// A YouTube video in an article is a picture that plays when it is tapped.
@MainActor
@Suite(.serialized)
struct ReaderVideoCardTests {
    nonisolated private static let id = "dQw4w9WgXcQ"
    private static let policy = "default-src 'none'; img-src https:; style-src 'unsafe-inline'; frame-src 'none'; base-uri 'none'"

    /// A captured page as it is stored.
    private func captured(_ body: String) -> String {
        """
        <html><head><meta http-equiv="Content-Security-Policy" content="\(Self.policy)">\
        <style>.stower-embed-launcher { padding: 1em; }</style></head><body>\(body)</body></html>
        """
    }

    private func launcher(_ address: String, index: Int = 4) -> String {
        """
        <p class="stower-embed-launcher" data-block-index="\(index)">\
        <a href="\(address)" rel="noopener noreferrer" target="_blank">Watch on YouTube</a></p>
        """
    }

    // MARK: - Captured articles

    /// What the page has instead of a player was written when it was saved,
    /// so an article saved before there were cards gets one too.
    @Test
    func aSavedLinkToAVideoBecomesACard() throws {
        let page = ReaderVideoCard.replacingLinks(
            in: captured("<p>Before</p>" + launcher("https://www.youtube.com/embed/\(Self.id)?feature=oembed&amp;start=27") + "<p>After</p>")
        )
        #expect(!page.contains("<p class=\"stower-embed-launcher\""))
        #expect(page.contains("<p>Before</p><figure class=\"stower-yt\" data-block-index=\"4\">"))
        #expect(page.contains("data-yt-id=\"\(Self.id)\" data-yt-start=\"27\""))
        #expect(page.contains("src=\"stower-capture://video/\(Self.id)\""))
        #expect(page.contains("href=\"https://www.youtube.com/watch?v=\(Self.id)&amp;t=27s\""))
        #expect(page.contains("</figure><p>After</p>"))
        #expect(page.contains("frame-src https://www.youtube-nocookie.com; base-uri 'none'"))
        #expect(ReaderVideoCard.isPresent(in: page))
    }

    @Test(arguments: [
        "https://player.vimeo.com/video/998877",
        "https://www.youtube.com/embed/videoseries?list=PL123",
        "https://www.youtube.com/embed/live_stream?channel=abc",
        "https://open.spotify.com/embed/playlist/y",
    ])
    func anythingElseStaysALink(address: String) {
        let page = captured("<p>Before</p>" + launcher(address))
        #expect(ReaderVideoCard.replacingLinks(in: page) == page)
        #expect(!ReaderVideoCard.isPresent(in: page))
    }

    @Test
    func anArchiveIsUnpackedWithItsCards() throws {
        var main = [String: Any]()
        main["WebResourceData"] = Data(captured(launcher("https://youtu.be/\(Self.id)")).utf8)
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["WebMainResource": main],
            format: .binary,
            options: 0
        )
        let page = try #require(ReaderCaptureArchive.unpackNow(data)).html
        #expect(page.contains("data-yt-id=\"\(Self.id)\""))
        // Its picture is served by the app, which the policy has to allow.
        #expect(page.contains("img-src stower-capture: https:"))
    }

    @Test
    func aPlayerWaitingForConsentIsKept() throws {
        let words = String(repeating: "Heat pumps move heat from one place to another. ", count: 30)
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: """
                <html><body><article><h1>Heat</h1><p>\(words)</p>
                <iframe data-src="https://www.youtube.com/embed/\(Self.id)"></iframe><iframe data-src="https://example.org/ad"></iframe>
                <p>\(words)</p></article></body></html>
                """,
            sourceURL: try #require(URL(string: "https://example.com/heat")),
            readability: nil
        )
        let page = ReaderVideoCard.replacingLinks(in: extraction.readerHTML)
        #expect(page.components(separatedBy: "data-yt-id=\"").count == 2)
        #expect(!page.contains("example.org/ad"))
    }

    // MARK: - Structured documents

    @Test
    func aStructuredDocumentShowsItsVideosAsCards() {
        let html = ReaderDocumentHTMLBuilder.buildReaderHTML(
            item: SavedItem(title: "Videos", content: ""),
            document: ReaderDocument(
                title: "Videos",
                blocks: [
                    .embed(EmbedDescriptor(provider: "Youtube", embedURL: "https://www.youtube.com/embed/\(Self.id)")),
                    .video(media: MediaDescriptor(
                        kind: .video,
                        sourceURL: "https://www.youtube.com/shorts/abcdefghijk",
                        caption: "Cats & dogs",
                        providerName: "YouTube",
                        providerVideoID: "abcdefghijk"
                    )),
                    .embed(EmbedDescriptor(provider: "Vimeo", embedURL: "https://player.vimeo.com/video/1")),
                ]
            ),
            appearance: ReaderAppearanceSettings()
        )
        #expect(html.contains("<figure class=\"stower-yt\" id=\"stower-block-0\" data-block-index=\"0\">"))
        #expect(html.contains("<figure class=\"stower-yt stower-yt-shorts\" id=\"stower-block-1\" data-block-index=\"1\">"))
        #expect(html.contains("aria-label=\"Play video: Cats &amp; dogs\""))
        #expect(html.contains("<aside class=\"stower-embed\" id=\"stower-block-2\""))
        #expect(html.components(separatedBy: "class=\"stower-yt-link\"").count == 3)
    }

    // MARK: - Playing

    @Test
    func thePageSaysWhichAppItIs() {
        #expect(ReaderVideoCard.pageURL(bundleIdentifier: "com.Example.App").absoluteString == "https://com.example.app/")
        #expect(ReaderVideoCard.pageURL(bundleIdentifier: nil).absoluteString == "https://com.ryanleewilliams.stower/")
    }

    /// YouTube is asked for nothing until the tap, and is then told who asks.
    @Test
    func aTapPutsThePlayerInPlaceOfThePicture() async throws {
        let requests = LockIsolated<[URLRequest]>([])
        let page = WebPage(configuration: WebPage.Configuration(), navigationDecider: FrameRecorder(requests: requests))
        let html = ReaderVideoCard.replacingLinks(in: captured(launcher("https://www.youtube.com/embed/\(Self.id)?start=27")))
        for try await event in page.load(html: html, baseURL: ReaderVideoCard.pageURL) where event == .finished { break }
        await ReaderWebPageFactory.installVideoCards(on: page)
        await ReaderWebPageFactory.installVideoCards(on: page)
        #expect(requests.value.isEmpty)
        let shape = "return ['.stower-yt-wrap'].map(s => document.querySelector(s).getBoundingClientRect()).map(r => r.width / r.height)[0];"
        let ratio = try #require(try await page.callJavaScript(shape) as? Double)
        #expect(abs(ratio - 16.0 / 9) < 0.02)

        _ = try await page.callJavaScript("document.querySelector('.stower-yt-play').parentElement.click();")
        for _ in 0 ..< 200 where requests.value.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let request = try #require(requests.value.first)
        #expect(request.url?.absoluteString
            == "https://www.youtube-nocookie.com/embed/\(Self.id)?playsinline=1&rel=0&enablejsapi=1"
                + "&origin=https%3A%2F%2F\(ReaderVideoCard.pageURL.host() ?? "")&start=27")
        #expect(request.value(forHTTPHeaderField: "Referer") == ReaderVideoCard.pageURL.absoluteString)
        #expect(requests.value.count == 1)
        #expect(try await page.callJavaScript("return document.querySelectorAll('.stower-yt-facade').length;") as? Int == 0)
        #expect(try await page.callJavaScript("return document.querySelectorAll('.stower-yt-link a').length;") as? Int == 1)
    }

    /// The page cannot start a video with sound by itself, so it asks the app.
    @Test
    func thePageAsksTheAppToStartThePlayer() async throws {
        let asked = LockIsolated(0)
        let page = WebPage(
            configuration: WebPage.Configuration(),
            navigationDecider: ReaderNavigationDecider(
                openExternalURL: { _ in },
                openInlineEmbed: { _ in },
                toggleChrome: {},
                playVideo: { asked.withValue { $0 += 1 } }
            )
        )
        for try await event in page.load(html: "<p>Text</p>") where event == .finished { break }
        _ = try await page.callJavaScript("window.location.href = 'stower-reader://\(ReaderVideoCard.playHost)';")
        for _ in 0 ..< 200 where asked.value == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(asked.value == 1)
        // A page with no player on it has nothing to start.
        await ReaderVideoCard.play(on: page)
    }

    @Test
    func aTapOfflineSaysWhyNothingPlays() async throws {
        let requests = LockIsolated<[URLRequest]>([])
        let page = WebPage(configuration: WebPage.Configuration(), navigationDecider: FrameRecorder(requests: requests))
        let html = ReaderVideoCard.replacingLinks(in: captured(launcher("https://www.youtube.com/embed/\(Self.id)")))
        for try await event in page.load(html: html, baseURL: ReaderVideoCard.pageURL) where event == .finished { break }
        await ReaderWebPageFactory.installVideoCards(on: page)
        _ = try await page.callJavaScript("""
            Object.defineProperty(navigator, 'onLine', { get: () => false });
            document.querySelector('.stower-yt-facade').click();
            document.querySelector('.stower-yt-facade').click();
            """)
        #expect(try await page.callJavaScript("return document.querySelector('figcaption').innerText;") as? String
            == "You’re offline. This video plays when you’re back online.\nWatch on YouTube")
        #expect(try await page.callJavaScript("return document.querySelectorAll('iframe').length;") as? Int == 0)
        #expect(requests.value.isEmpty)
    }

    // MARK: - Pictures

    @Test
    func aPictureIsFetchedOnceAndKept() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let asked = LockIsolated<[String]>([])
        let posters = ReaderVideoPoster(directory: directory) { url in
            asked.withValue { $0.append(url.lastPathComponent) }
            guard url.lastPathComponent == "hqdefault.jpg" else { throw URLError(.badServerResponse) }
            return Data([1, 2, 3])
        }
        await posters.save(forVideosIn: captured(launcher("https://youtu.be/\(Self.id)") + launcher("https://vimeo.com/1")))
        #expect(await posters.image(for: Self.id) == Data([1, 2, 3]))
        #expect(await posters.image(for: "../../secret") == nil)
        #expect(asked.value == ["maxresdefault.jpg", "hqdefault.jpg"])
    }

    @Test
    func thePageGetsItsPictureFromTheApp() async throws {
        let handler = ReaderCaptureSchemeHandler { id in id == Self.id ? Data([7]) : nil }
        func answer(_ address: String) async throws -> Data? {
            var received: Data?
            for try await part in handler.reply(for: URLRequest(url: try #require(URL(string: address)))) {
                if case .data(let data) = part { received = data }
            }
            return received
        }
        #expect(try await answer(ReaderVideoPoster.address(for: Self.id)) == Data([7]))
        await #expect(throws: URLError.self) { try await answer(ReaderVideoPoster.address(for: "abcdefghijk")) }
        await #expect(throws: URLError.self) { try await answer("stower-capture://video/nonsense") }
    }
}

/// Notes what a page's frames ask for, and lets none of it leave.
private struct FrameRecorder: WebPage.NavigationDeciding {
    let requests: LockIsolated<[URLRequest]>

    mutating func decidePolicy(
        for action: WebPage.NavigationAction,
        preferences: inout WebPage.NavigationPreferences
    ) async -> WKNavigationActionPolicy {
        guard action.request.url != ReaderVideoCard.pageURL else { return .allow }
        let request = action.request
        requests.withValue { $0.append(request) }
        return .cancel
    }
}
