import ConcurrencyExtras
import Foundation
import Network
import StowerData
@testable import StowerFeature
import Testing
import WebKit

@Suite(.serialized)
struct WebArticleCaptureIntegrationTests {
    @Test
    @MainActor
    func recognizesArticleContentHiddenDuringClientSideHydration() async throws {
        let page = WebPage()
        let html = """
            <!doctype html><html><head></head><body>
            <article style="display: none;">
              <h1>Delivered before hydration finishes</h1>
              <p>This article is already present in the document even though client-side JavaScript has not made it visible yet.</p>
            </article>
            </body></html>
            """
        for try await event in page.load(
            Data(html.utf8),
            mimeType: "text/html",
            characterEncoding: .utf8,
            baseURL: URL(string: "https://example.com/article")!
        ) where event == .finished {
            break
        }

        let visibleText = try await page.callJavaScript(
            "return document.body ? document.body.innerText : '';"
        ) as? String
        let deliveredText = try await page.callJavaScript(
            "return \(WebCaptureDOMProbe.deliveredTextJavaScript);"
        ) as? String

        #expect(!WebCaptureDOMProbe.containsUsableText(visibleText))
        #expect(WebCaptureDOMProbe.containsUsableText(deliveredText))
    }

    @Test
    @MainActor
    func capturesJavaScriptRenderedPageAndReplaysOffline() async throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("web-capture-fixture-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let html = """
            <!doctype html><html><head><title>Shell</title></head><body>
            <main id="mount"></main>
            <script>
              setTimeout(() => {
                document.title = 'Rendered fixture title';
                document.getElementById('mount').innerHTML = `
                  <article><h1>Rendered fixture title</h1>
                  <p>The JavaScript-rendered article body survives after the fixture server is stopped.</p>
                  ${Array.from({ length: 8 }, (_, i) => `<p>Paragraph ${i + 1} of the rendered article, with enough words in it to count as real prose and not a label.</p>`).join('')}
                  <img src="fixture.png" alt="fixture image">
                  <svg viewBox="0 0 20 20"><circle cx="10" cy="10" r="8"></circle></svg>
                  </article>`;
              }, 50);
            </script></body></html>
            """
        try Data(html.utf8).write(to: fixture.appendingPathComponent("index.html"))
        try Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
            .write(to: fixture.appendingPathComponent("fixture.png"))

        let server = LocalArchiveServer(archiveDir: fixture, articlePath: "/", originURL: nil)
        let port = try await server.start()
        let sourceURL = URL(string: "http://localhost:\(port)/")!
        // The text is handed over while the capture is still running.
        let earlyText = LockIsolated<[IngestionResult]>([])
        let captured = try await WebCaptureProgress.$onText.withValue({ text in
            earlyText.withValue { $0.append(text) }
        }, operation: {
            try await WebArticleCaptureClient.live.capture(sourceURL)
        })
        #expect(earlyText.value.count == 1)
        #expect(earlyText.value.first?.title == "Rendered fixture title")
        #expect(earlyText.value.first?.plainText.contains("JavaScript-rendered article body") == true)
        #expect(earlyText.value.first?.renderFormat == .structuredV1)
        #expect(earlyText.value.first?.sourceURL == sourceURL.absoluteString)
        #expect(captured.ingestion.title == "Rendered fixture title")
        #expect(captured.ingestion.plainText.contains("JavaScript-rendered article body"))
        #expect(captured.ingestion.sourceHTML.contains("fixture image"))
        server.stop()

        let itemID = UUID()
        defer { AssetArchiver.deleteArchive(for: itemID) }
        defer {
            try? FileManager.default.removeItem(
                at: captured.artifact.stagedPackageURL.deletingLastPathComponent()
            )
        }
        try ArticleCapturePackage.install(captured.artifact, for: itemID)

        let readerURL = try #require(ArticleCapturePackage.archiveURL(for: itemID, original: false))
        let originalURL = try #require(ArticleCapturePackage.archiveURL(for: itemID, original: true))
        let readerText = try await replayText(from: readerURL, baseURL: sourceURL)
        let originalText = try await replayText(from: originalURL, baseURL: sourceURL)
        #expect(readerText.contains("JavaScript-rendered article body"))
        #expect(originalText.contains("JavaScript-rendered article body"))
    }

    private func pageOfText(script: String) -> LocalSite.Page {
        let text = String(repeating: "<p>The surveyor cut a mark into the wall, and measured every height from it.</p>", count: 8)
        return LocalSite.Page(
            headers: ["Content-Type: text/html; charset=utf-8"],
            body: """
                <!doctype html><html><head><title>A busy page</title></head><body>
                <article><h1>A busy page</h1>\(text)</article><script>\(script)</script></body></html>
                """
        )
    }

    /// On a busy device every question put to the page takes long to answer.
    /// That says nothing about the page, which stands still.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageThatAnswersSlowlyIsNotCalledUnfinished() async throws {
        let page = pageOfText(script: """
            const start = Date.now();
            const timer = setInterval(() => {
              const end = Date.now() + 1300;
              while (Date.now() < end) {}
              if (Date.now() - start > 9000) clearInterval(timer);
            }, 1);
            """)
        let site = try LocalSite(["/": page])
        let address = try await site.start()
        defer { site.stop() }
        let captured = try await WebArticleCaptureClient.live.capture(address)
        defer {
            try? FileManager.default.removeItem(
                at: captured.artifact.stagedPackageURL.deletingLastPathComponent()
            )
        }
        #expect(captured.ingestion.processingError == nil)
        #expect(captured.ingestion.processingState == .ready)
    }

    /// Ads bring in one script after another, each in a frame nobody sees.
    /// The article was finished long before.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageWhoseAdsKeepLoadingIsNotCalledUnfinished() async throws {
        let page = pageOfText(script: """
            setInterval(() => {
              const script = document.createElement('script');
              script.textContent = 'window.ad = ' + Date.now();
              document.head.append(script);
              const frame = document.createElement('iframe');
              frame.style.display = 'none';
              document.body.append(frame);
            }, 100);
            """)
        let site = try LocalSite(["/": page])
        let address = try await site.start()
        defer { site.stop() }
        let captured = try await WebArticleCaptureClient.live.capture(address)
        defer {
            try? FileManager.default.removeItem(
                at: captured.artifact.stagedPackageURL.deletingLastPathComponent()
            )
        }
        #expect(captured.ingestion.processingError == nil)
        #expect(captured.ingestion.processingState == .ready)
    }

    /// Ad slots in and around the article are filled again and again, and a
    /// player counts the seconds. None of it is part of the article.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageThatOnlyChangesAroundItsArticleIsNotCalledUnfinished() async throws {
        let page = pageOfText(script: """
            const add = (parent, name, className) => {
              const element = document.createElement(name);
              element.className = className;
              return parent.appendChild(element);
            };
            const slot = add(document.querySelector('article'), 'div', 'advertisement');
            const sidebar = add(document.body, 'aside', 'sidebar');
            const clock = add(document.body, 'div', 'player-time');
            let ticks = 0;
            setInterval(() => {
              ticks += 1;
              clock.textContent = 'Playing for ' + 'a while, '.repeat(ticks);
              for (const parent of [slot, sidebar]) add(parent, 'span', 'offer').textContent = 'Buy this now';
            }, 100);
            """)
        let captured = try await capture(["/": page])
        #expect(captured.processingError == nil)
        #expect(captured.processingState == .ready)
        #expect(captured.plainText.contains("The surveyor cut a mark"))
        #expect(!captured.plainText.contains("Buy this now"))
    }

    /// Captures a site's first page, giving it a few seconds to load.
    @MainActor
    private func capture(_ pages: [String: LocalSite.Page]) async throws -> IngestionResult {
        let site = try LocalSite(pages)
        let address = try await site.start()
        defer { site.stop() }
        let captured = try await WebArticleCaptureSession.capture(address, loadTimeout: .seconds(4))
        try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent())
        return captured.ingestion
    }

    /// One ad and one tracker that never answer keep the page loading long
    /// after the article is there.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageKeptLoadingByItsAdsIsNotCalledUnfinished() async throws {
        let page = pageOfText(script: """
            const frame = document.createElement('iframe');
            frame.src = '/ad';
            const tracker = new Image(1, 1);
            tracker.src = '/tracker?a=1&b=2';
            document.body.append(frame, tracker);
            """)
        let unanswered = LocalSite.Page(isHeldOpen: true)
        let captured = try await capture(["/": page, "/ad": unanswered, "/tracker?a=1&b=2": unanswered])
        #expect(captured.processingError == nil)
        #expect(captured.processingState == .ready)
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func anArticleImageThatNeverArrivesIsReported() async throws {
        let page = pageOfText(script: """
            const photo = new Image(640, 480);
            photo.src = '/photo?a=1&b=2';
            document.querySelector('article p').after(photo);
            """)
        let captured = try await capture(["/": page, "/photo?a=1&b=2": LocalSite.Page(isHeldOpen: true)])
        #expect(captured.processingError == "Some images had not finished loading when the page was saved.")
        #expect(captured.processingState == .partial)
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageWhoseTextIsCutOffIsSavedAsUnfinished() async throws {
        var page = pageOfText(script: "")
        page.body = try #require(page.body.components(separatedBy: "</article>").first)
        page.isHeldOpen = true
        let captured = try await capture(["/": page])
        #expect(captured.processingError?.contains("did not finish loading") == true)
        #expect(captured.processingState == .partial)
        #expect(captured.plainText.contains("The surveyor cut a mark"))
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageThatNeverStopsChangingIsSavedAsUnfinished() async throws {
        let page = pageOfText(script: """
            setInterval(() => {
              const paragraph = document.createElement('p');
              paragraph.textContent = 'Then the surveyor walked on to the next wall, and cut another mark.';
              document.querySelector('article').append(paragraph);
            }, 100);
            """)
        let site = try LocalSite(["/": page])
        let address = try await site.start()
        defer { site.stop() }
        let captured = try await WebArticleCaptureClient.live.capture(address)
        defer {
            try? FileManager.default.removeItem(
                at: captured.artifact.stagedPackageURL.deletingLastPathComponent()
            )
        }
        #expect(captured.ingestion.processingState == .partial)
        #expect(captured.ingestion.processingError?.contains("kept changing") == true)
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func lazyImagesBelowTheFoldAreInBothArchives() async throws {
        // The capture view never scrolls. Images below the fold are either
        // natively lazy, and start loading only when capture makes them
        // eager, or sit behind a script-driven loader's placeholder.
        let server = try SlowImageServer(imageDelay: .milliseconds(2500))
        let port = try await server.start()
        defer { server.stop() }
        let sourceURL = try #require(URL(string: "http://localhost:\(port)/"))

        let captured = try await WebArticleCaptureClient.live.capture(sourceURL)
        #expect(captured.ingestion.processingState == .ready, "\(captured.ingestion.processingError ?? "")")

        let itemID = UUID()
        defer { AssetArchiver.deleteArchive(for: itemID) }
        defer {
            try? FileManager.default.removeItem(
                at: captured.artifact.stagedPackageURL.deletingLastPathComponent()
            )
        }
        try ArticleCapturePackage.install(captured.artifact, for: itemID)

        for original in [true, false] {
            let archiveURL = try #require(ArticleCapturePackage.archiveURL(for: itemID, original: original))
            let resources = try archivedResourceURLs(in: archiveURL)
            for image in ["slow.png", "deferred-a.png", "deferred-b.png"] {
                #expect(
                    resources.contains { $0.hasSuffix("/" + image) },
                    "The \(original ? "original" : "reader") archive is missing \(image)"
                )
            }
        }
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func largeAnimationsAreSavedAsVideoInBothArchives() async throws {
        let gif = try await GIFFixture.gif()
        let server = try SlowImageServer(imageDelay: .zero, animation: gif)
        let port = try await server.start()
        defer { server.stop() }
        let sourceURL = try #require(URL(string: "http://localhost:\(port)/animated"))

        // The page is captured by itself, and as it stands in a view the
        // user was looking at, which is what a refresh behind a check does.
        let hidden = try await WebArticleCaptureClient.live.capture(sourceURL)
        let visible = WKWebView(frame: CGRect(x: 0, y: 0, width: 402, height: 700))
        visible.load(URLRequest(url: sourceURL))
        while visible.isLoading || visible.url == nil { try await Task.sleep(for: .milliseconds(50)) }
        let open = try await WebArticleCaptureSession.capture(openIn: visible, sourceURL: sourceURL)

        for captured in [hidden, open] {
            #expect(captured.ingestion.processingState == .ready)
            #expect(captured.artifact.byteCount < gif.count / 2)
            let itemID = UUID()
            defer { AssetArchiver.deleteArchive(for: itemID) }
            defer {
                try? FileManager.default.removeItem(
                    at: captured.artifact.stagedPackageURL.deletingLastPathComponent()
                )
            }
            try ArticleCapturePackage.install(captured.artifact, for: itemID)
            for original in [true, false] {
                let archiveURL = try #require(ArticleCapturePackage.archiveURL(for: itemID, original: original))
                let clips = try WebArchiveFixture.resources(in: Data(contentsOf: archiveURL))
                    .filter { $0.url.hasSuffix("/clip.gif") }
                #expect(clips.map(\.mimeType) == ["video/mp4"])
            }
        }
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func figureImagesSurviveWrappersReadabilityPenalises() async throws {
        // With no <article> to anchor on, the reader text comes from
        // Readability, which counts a class containing "media" against an
        // element. An essay whose every image sat in `figure-media` was
        // saved with captions and no pictures.
        let server = try SlowImageServer(imageDelay: .zero)
        let port = try await server.start()
        defer { server.stop() }
        let sourceURL = try #require(URL(string: "http://localhost:\(port)/essay"))

        let captured = try await WebArticleCaptureClient.live.capture(sourceURL)
        let itemID = UUID()
        defer { AssetArchiver.deleteArchive(for: itemID) }
        defer {
            try? FileManager.default.removeItem(
                at: captured.artifact.stagedPackageURL.deletingLastPathComponent()
            )
        }
        try ArticleCapturePackage.install(captured.artifact, for: itemID)

        let archiveURL = try #require(ArticleCapturePackage.archiveURL(for: itemID, original: false))
        let resources = try archivedResourceURLs(in: archiveURL)
        for image in ["captioned.png", "uncaptioned.png"] {
            #expect(resources.contains { $0.hasSuffix("/" + image) }, "The reader archive is missing \(image)")
        }
        #expect(!captured.ingestion.plainText.contains("has written for many publications"))
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func iconsSizedByTheSiteDoNotFillTheReader() async throws {
        let server = try SlowImageServer(imageDelay: .zero)
        let port = try await server.start()
        defer { server.stop() }
        let sourceURL = try #require(URL(string: "http://localhost:\(port)/icons"))

        let captured = try await WebArticleCaptureClient.live.capture(sourceURL)
        let package = captured.artifact.stagedPackageURL
        defer { try? FileManager.default.removeItem(at: package.deletingLastPathComponent()) }
        let itemID = UUID()
        defer { AssetArchiver.deleteArchive(for: itemID) }
        try ArticleCapturePackage.install(captured.artifact, for: itemID)

        let archiveURL = try #require(ArticleCapturePackage.archiveURL(for: itemID, original: false))
        let html = try #require(ReaderCaptureArchive.unpackNow(Data(contentsOf: archiveURL))).html
        #expect(!html.contains("section-icon"))
        #expect(!html.contains("menu-icon"))
        #expect(!html.contains("Text settings panel"))
        #expect(html.contains("width=\"300\""))
    }

    private func archivedResourceURLs(in archiveURL: URL) throws -> [String] {
        let plist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: archiveURL),
            format: nil
        )
        let archive = try #require(plist as? [String: Any])
        let subresources = archive["WebSubresources"] as? [[String: Any]] ?? []
        return subresources.compactMap { $0["WebResourceURL"] as? String }
    }

    @MainActor
    private func replayText(from archiveURL: URL, baseURL: URL) async throws -> String {
        let page = WebPage()
        let data = try Data(contentsOf: archiveURL)
        for try await event in page.load(
            data,
            mimeType: "application/x-webarchive",
            characterEncoding: .utf8,
            baseURL: baseURL
        ) where event == .finished {
            break
        }
        return try await page.callJavaScript("return document.body ? document.body.innerText : '';") as? String ?? ""
    }
}

/// A tiny HTTP server whose page loads at once and whose image does not.
private final class SlowImageServer: Sendable {
    private let listener: NWListener
    private let imageDelay: Duration
    private let queue = DispatchQueue(label: "SlowImageServer")

    private let animation: Data

    init(imageDelay: Duration, animation: Data = Data()) throws {
        self.animation = animation
        self.listener = try NWListener(using: .tcp, on: .any)
        self.imageDelay = imageDelay
    }

    func start() async throws -> UInt16 {
        let imageDelay = self.imageDelay
        let animation = self.animation
        let queue = self.queue
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let request = String(bytes: data ?? Data(), encoding: .utf8) ?? ""
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                if path.hasSuffix("slow.png") {
                    let delay = Double(imageDelay.components.seconds)
                        + Double(imageDelay.components.attoseconds) / 1e18
                    queue.asyncAfter(deadline: .now() + delay) {
                        Self.respond(on: connection, type: "image/png", body: Self.onePixelPNG)
                    }
                } else if path.hasSuffix(".png") {
                    Self.respond(on: connection, type: "image/png", body: Self.onePixelPNG)
                } else if path.hasSuffix(".gif") {
                    Self.respond(on: connection, type: "image/gif", body: animation)
                } else if path.hasSuffix("/animated") {
                    Self.respond(on: connection, type: "text/html; charset=utf-8", body: Data(Self.animatedPage.utf8))
                } else if path.hasSuffix("/essay") {
                    Self.respond(on: connection, type: "text/html; charset=utf-8", body: Data(Self.essayPage.utf8))
                } else if path.hasSuffix("/icons") {
                    Self.respond(on: connection, type: "text/html; charset=utf-8", body: Data(Self.iconPage.utf8))
                } else {
                    Self.respond(on: connection, type: "text/html; charset=utf-8", body: Data(Self.page.utf8))
                }
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }

    private static func respond(on connection: NWConnection, type: String, body: Data) {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static let placeholder = "data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw=="

    private static let page = """
        <!doctype html><html><head><title>Slow image fixture</title></head><body>
        <article><h1>Slow image fixture</h1>
        <p>This article has one image, and the server takes its time sending it. The text is here
        from the start, so the page looks finished long before the picture arrives.</p>
        <div style="height: 6000px"></div>
        <figure><img loading="lazy" src="slow.png" alt="A late image" width="600" height="400"></figure>
        <figure><img class="lazyload" src="\(placeholder)" data-src="deferred-a.png" alt="Deferred" width="600" height="400"></figure>
        <figure><img class="lazyload" src="\(placeholder)" data-src="deferred-b.png" alt="Deferred too" width="600" height="400"></figure>
        <p>A second paragraph, so there is plainly an article here for the reader to extract.</p>
        </article></body></html>
        """

    private static let essayParagraph = """
        <p>The surveyor cut a mark into the wall, and from that mark every height in the country was measured, one careful line after another, across fields, rivers, and hills. It was slow work, done by hand, and it was done well enough to last.</p>
        """

    private static let animatedPage = """
        <!doctype html><html><head><title>Animated fixture</title></head><body>
        <article><h1>Animated fixture</h1>\(essayParagraph)
        <figure><img src="clip.gif" alt="A clip" width="320" height="240"></figure>
        \(essayParagraph)\(essayParagraph)</article></body></html>
        """

    private static let iconPage = """
        <!doctype html><html><head><title>Icon fixture</title>
        <style>.small { width: 20px; height: 20px; } .chart { width: 300px; }</style></head><body>
        <article><h1>Icon fixture</h1>
        <span><svg class="small section-icon" viewBox="0 0 40 40"><path d="M0 0h40v40H0z"/></svg></span>
        \(essayParagraph)
        <div style="display: none"><svg class="small menu-icon" viewBox="0 0 40 40"><path d="M0 0h40v40H0z"/></svg>
        <span>Text settings panel</span></div>
        <svg class="chart" viewBox="0 0 40 20"><path d="M0 0h40v20H0z"/></svg>
        \(essayParagraph)\(essayParagraph)</article>
        <script>var settings = "\(String(repeating: "x", count: 60_000))";</script></body></html>
        """

    private static let essayPage = """
        <!doctype html><html><head><title>Essay fixture</title></head><body>
        <main id="main-content"><div class="essay-content">
        <div class="essay-narration-contributors"><div class="c-story-contributors">
        <p class="c-story-contributor__bio">The author has written for many publications.</p></div></div>
        <section class="m-default-text">\(essayParagraph)\(essayParagraph)\(essayParagraph)</section>
        <section class="m-variable-images"><figure class="c-variable-item">
        <div class="m-variable-positions__figure-media"><div class="c-img-video">
        <img class="lazyload" data-src="captioned.png" width="600" height="400" alt=""></div></div>
        <figcaption><p>A benchmark cut into a church wall.</p></figcaption></figure></section>
        <section class="m-default-text">\(essayParagraph)\(essayParagraph)</section>
        <section class="m-variable-images"><figure class="c-variable-item">
        <div class="m-variable-positions__figure-media"><div class="c-img-video">
        <img class="lazyload" data-src="uncaptioned.png" width="600" height="400" alt=""></div></div>
        </figure></section>
        <section class="m-default-text">\(essayParagraph)\(essayParagraph)</section>
        </div></main></body></html>
        """

    private static let onePixelPNG = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    ) ?? Data()
}
