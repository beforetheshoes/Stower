import ConcurrencyExtras
import Foundation
import Network
@testable import StowerFeature
import Testing
import WebKit

/// The original page of a capture is shown from its saved copy. Nothing on
/// it reaches the network, whatever its scripts would like to load.
@MainActor
@Suite(.serialized)
struct ReaderOriginalPageOfflineTests {
    @Test(.timeLimit(.minutes(1)))
    func theSavedPageKeepsItsPicturesAndStylesAndAsksForNothing() async throws {
        let site = try CountingSite()
        defer { site.stop() }
        let page = try await open(SavedPage(site: try await site.start()))

        #expect(try await string("document.getElementById('saved').naturalWidth", on: page) == "1")
        #expect(try await string("getComputedStyle(document.querySelector('h1')).color", on: page) == "rgb(1, 2, 3)")
        #expect(try await string("document.querySelector('iframe').contentDocument.body.innerText", on: page) == "Framed")
        #expect(site.requests.value.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func thePagesOwnScriptsDoNotRun() async throws {
        let site = try CountingSite()
        defer { site.stop() }
        let page = try await open(SavedPage(site: try await site.start()))

        #expect(try await string("document.body.dataset.ran || 'no'", on: page) == "no")
        // What the page says to people without scripts would be shown now
        // that they are off, and it never was on the page that was saved.
        #expect(try await string("getComputedStyle(document.querySelector('noscript')).display", on: page) == "none")
    }

    @Test(.timeLimit(.minutes(1)))
    func anInteractivePageRunsItsScriptsWithoutTheNetwork() async throws {
        let site = try CountingSite()
        defer { site.stop() }
        let page = try await open(SavedPage(site: try await site.start()), runsPageScripts: true)

        #expect(try await string("document.body.dataset.ran || 'no'", on: page) == "yes")
        #expect(try await string("document.getElementById('saved').naturalWidth", on: page) == "1")
        #expect(site.requests.value.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTappedLinkStillOpensInTheBrowser() async throws {
        let site = try CountingSite()
        defer { site.stop() }
        let opened = LockIsolated<[URL]>([])
        let page = try await open(SavedPage(site: try await site.start())) { url in
            opened.withValue { $0.append(url) }
        }

        _ = try await page.callJavaScript("document.getElementById('link').click()")
        try await eventually { !opened.value.isEmpty }

        #expect(opened.value == [URL(string: "https://example.com/elsewhere")!])
        #expect(site.requests.value.isEmpty)
    }

    private func open(
        _ saved: SavedPage,
        runsPageScripts: Bool = false,
        openExternalURL: @escaping @MainActor (URL) -> Void = { _ in }
    ) async throws -> WebPage {
        let page = ReaderWebPageFactory.makePage(
            openExternalURL: openExternalURL,
            runsPageScripts: runsPageScripts
        )
        let archive = try saved.archive()
        await ReaderOriginalPage.keepOffline(page, showing: archive)
        for try await event in page.load(
            archive,
            mimeType: "application/x-webarchive",
            characterEncoding: .utf8,
            baseURL: saved.address
        ) where event == .finished {
            break
        }
        await ReaderOriginalPage.installRuntime(on: page)
        // Long enough for a script to have asked for what it wants.
        try await Task.sleep(for: .milliseconds(700))
        return page
    }

    private func string(_ expression: String, on page: WebPage) async throws -> String? {
        try await page.callJavaScript("return String(\(expression))") as? String
    }
}

/// The contents list, in a page whose headings are its own and carry none of
/// the reader's block numbers.
@MainActor
@Suite
struct ReaderOriginalPageContentsTests {
    private let contents = [
        ReaderContentsEntry(blockIndex: 2, depth: 0, title: "The Beginning"),
        ReaderContentsEntry(blockIndex: 9, depth: 1, title: "Notes"),
        ReaderContentsEntry(blockIndex: 14, depth: 0, title: "It’s the “Middle”"),
        ReaderContentsEntry(blockIndex: 21, depth: 1, title: "Notes"),
        ReaderContentsEntry(blockIndex: 30, depth: 0, title: "The End"),
    ]

    /// The page a menu, the article and a list of other articles make.
    private let article = """
        <nav><h2>Notes</h2><h2>The End</h2></nav>
        <article>
        <h2 id="a">The Beginning</h2><p></p>
        <h3 id="b">Notes</h3><p></p>
        <h2 id="c"><span>It's   the</span> <em>"Middle"</em></h2><p></p>
        <h3 id="d">Notes</h3><p></p>
        <h2 id="e">The End</h2><p></p>
        </article>
        <aside><h2>Notes</h2><p></p></aside>
        """

    @Test
    func aTappedSectionComesToTheTop() async throws {
        let page = try await loaded(article)
        await ReaderOriginalPage.jump(to: 30, in: contents, on: page)
        #expect(try await isAtTop("e", on: page))
        await ReaderOriginalPage.jump(to: 2, in: contents, on: page)
        #expect(try await isAtTop("a", on: page))
        await ReaderOriginalPage.jump(to: 14, in: contents, on: page)
        #expect(try await isAtTop("c", on: page))
    }

    @Test
    func headingsWithTheSameTextAreToldApartByTheirOrder() async throws {
        let page = try await loaded(article)
        await ReaderOriginalPage.jump(to: 21, in: contents, on: page)
        #expect(try await isAtTop("d", on: page))
        await ReaderOriginalPage.jump(to: 9, in: contents, on: page)
        #expect(try await isAtTop("b", on: page))
    }

    @Test
    func aHeaderThatStaysOnScreenDoesNotCoverTheSection() async throws {
        let page = try await loaded(
            "<header style=\"position:sticky;top:0;height:90px;background:#fff\">Site</header>" + article
        )
        await ReaderOriginalPage.jump(to: 14, in: contents, on: page)
        let top = try await top(of: "c", on: page)
        #expect(top >= 90 && top <= 130)
    }

    @Test
    func aHeadingThePageDoesNotHaveGoesToTheSectionBeforeIt() async throws {
        let page = try await loaded(article.replacingOccurrences(of: "<h3 id=\"d\">Notes</h3>", with: "<p id=\"d\"></p>"))
        await ReaderOriginalPage.jump(to: 21, in: contents, on: page)
        #expect(try await isAtTop("c", on: page))
    }

    @Test
    func aPageWithNoneOfTheHeadingsStaysWhereItIs() async throws {
        let page = try await loaded("<p></p><h2>Something else</h2><p></p><p></p>")
        _ = try await page.callJavaScript("window.scrollTo({ top: 500, behavior: 'instant' })")
        await ReaderOriginalPage.jump(to: 21, in: contents, on: page)
        #expect(try await page.callJavaScript("return Math.round(window.scrollY)") as? Int == 500)
    }

    @Test
    func aSectionStyledAsPlainTextIsFoundToo() async throws {
        let page = try await loaded(
            article.replacingOccurrences(of: "<h2 id=\"e\">The End</h2>", with: "<p id=\"e\" style=\"height:auto\"><b>The End</b></p>")
        )
        await ReaderOriginalPage.jump(to: 30, in: contents, on: page)
        #expect(try await isAtTop("e", on: page))
    }

    @Test
    func aLinkToAPlaceOnThePageGoesThere() async throws {
        let page = try await loaded("<a id=\"toc\" href=\"#d\">Notes</a>" + article)
        _ = try await page.callJavaScript("document.getElementById('toc').click()")
        try await eventually { try await isAtTop("d", on: page) }
        #expect(try await isAtTop("d", on: page))
    }

    /// The reader's place is counted in blocks the original page has none
    /// of, so nothing that happens here may be taken for a new one.
    @Test
    func thePageReportsNoReadingPosition() async throws {
        let page = try await loaded(article)
        await ReaderOriginalPage.jump(to: 30, in: contents, on: page)
        #expect(await ReaderWebPageFactory.fetchTopBlockIndex(on: page) == nil)
    }

    private func loaded(_ body: String) async throws -> WebPage {
        let page = WebPage()
        let html = """
            <!doctype html><html style="scroll-behavior:smooth"><head><meta name="viewport" content="width=device-width">
            <style>body{margin:0}p{height:1500px;margin:0}h2,h3{margin:0;height:30px}</style></head><body>\(body)</body></html>
            """
        for try await event in page.load(html: html, baseURL: URL(string: "https://example.com/post")!)
        where event == .finished {
            break
        }
        await ReaderOriginalPage.installRuntime(on: page)
        return page
    }

    private func top(of id: String, on page: WebPage) async throws -> Double {
        let value = try await page.callJavaScript(
            "return document.getElementById('\(id)').getBoundingClientRect().top"
        )
        return try #require((value as? NSNumber)?.doubleValue)
    }

    private func isAtTop(_ id: String, on page: WebPage) async throws -> Bool {
        (0...40).contains(try await top(of: id, on: page))
    }
}

@MainActor
private func eventually(_ condition: () async throws -> Bool) async throws {
    for _ in 0..<60 {
        if try await condition() {
            return
        }
        try await Task.sleep(for: .milliseconds(50))
    }
}

/// A saved page: a picture, a stylesheet and a frame in its archive, and a
/// script that asks the site for more, as an ad's does.
private struct SavedPage {
    let site: URL

    var address: URL { site.appending(path: "article") }

    private static let png = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )

    /// How WebKit names a page's first frame, and finds its saved copy.
    private static let firstFrameName = "<!--frame1-->"

    func archive() throws -> Data {
        let html = """
            <html><head><link rel="stylesheet" href="/style.css"></head><body>
            <h1>Title</h1><img id="saved" src="/photo.png?w=1(2)+3"><img src="/never-saved.png">
            <noscript><p>Turn scripts on</p><img src="/pixel.png"></noscript>
            <iframe src="/frame"></iframe><a id="link" href="https://example.com/elsewhere">Elsewhere</a>
            <script src="/ad.js"></script></body></html>
            """
        let script = """
            document.body.dataset.ran = 'yes';
            fetch('/ad').catch(function() {}); navigator.sendBeacon('/beacon', 'x');
            var image = new Image(); image.src = '/ad.png'; document.body.append(image);
            var frame = document.createElement('iframe'); frame.src = '/frame'; document.body.append(frame);
            new WebSocket('ws://' + location.host + '/socket');
            """
        let frame = "<html><body>Framed<img src=\"/in-frame.png\"></body></html>"
        let png = try #require(Self.png)
        let photo = try #require(URL(string: "/photo.png?w=1(2)+3", relativeTo: site))
        let files = [
            resource(site.appending(path: "style.css"), "text/css", Data("h1{color:rgb(1,2,3)}".utf8)),
            resource(photo, "image/png", png),
            resource(site.appending(path: "ad.js"), "text/javascript", Data(script.utf8)),
        ]
        var framePage = resource(site.appending(path: "frame"), "text/html", Data(frame.utf8))
        framePage["WebResourceFrameName"] = Self.firstFrameName
        var savedFrame = [String: Any]()
        savedFrame["WebMainResource"] = framePage
        savedFrame["WebSubresources"] = [resource(site.appending(path: "in-frame.png"), "image/png", png)]
        var saved = [String: Any]()
        saved["WebMainResource"] = resource(address, "text/html", Data(html.utf8))
        saved["WebSubresources"] = files
        saved["WebSubframeArchives"] = [savedFrame]
        return try PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0)
    }

    private func resource(_ url: URL, _ type: String, _ data: Data) -> [String: Any] {
        var resource = [String: Any]()
        resource["WebResourceURL"] = url.absoluteString
        resource["WebResourceMIMEType"] = type
        resource["WebResourceTextEncodingName"] = "UTF-8"
        resource["WebResourceFrameName"] = ""
        resource["WebResourceData"] = data
        return resource
    }
}

/// The site the page was saved from, which notes everything asked of it.
private final class CountingSite: Sendable {
    let requests = LockIsolated<[String]>([])
    private let listener: NWListener
    private let queue = DispatchQueue(label: "CountingSite")

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [queue, requests] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let request = String(bytes: data ?? Data(), encoding: .utf8) ?? ""
                requests.withValue { $0.append(request.components(separatedBy: "\r\n").first ?? "") }
                connection.send(
                    content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                    completion: .contentProcessed { _ in connection.cancel() }
                )
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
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
        return try #require(URL(string: "http://localhost:\(port)/"))
    }

    func stop() {
        listener.cancel()
    }
}
