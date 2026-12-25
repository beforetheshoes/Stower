import ConcurrencyExtras
import Foundation
@testable import StowerFeature
import Testing
import WebKit

/// A player on an original page has nothing to play: its video was not in
/// the saved copy, and nothing may be fetched. In its place is a link.
@MainActor
@Suite(.serialized)
struct ReaderOriginalVideoTests {
    @Test
    func aPlayerWaitingForItsScriptIsReplacedWithItsSpinner() async throws {
        let page = try await loaded("""
            <p>Before</p>
            <div id="player" style="position:relative;width:320px;height:180px">
            <video poster="https://example.com/poster.jpg" style="width:100%;height:100%"></video>
            <div id="spinner" style="position:absolute;inset:0"><svg width="40" height="40"></svg>Next</div></div>
            <p id="after">After</p>
            """)
        #expect(try await isShown("spinner", on: page) == false)
        #expect(try await text(on: page) == ["This video isn’t in the saved copy. Open in Browser"])
        #expect(try await addresses(on: page) == ["https://example.com/post"])
        // What follows stays where it was.
        #expect(try await number("document.getElementById('after').offsetTop", on: page) == 180 + 20)
    }

    /// A player's own menus lie over the video too, shown or not.
    @Test
    func aPlayerIsNotTakenForABackgroundBecauseOfItsMenus() async throws {
        let languages = "Arabic Chinese Danish Dutch English French German Greek Italian Japanese Korean Polish"
        let page = try await loaded("""
            <div id="player" style="position:relative;width:320px;height:180px"><video style="width:100%;height:100%"></video>
            <div style="position:absolute;inset:0;opacity:0"><div>\(languages)</div></div>
            <div style="position:absolute;inset:0;visibility:hidden">\(languages)</div>
            <button style="position:absolute;inset:0">\(languages)</button>
            <div style="position:absolute;top:181px;width:1px;height:1px;overflow:hidden;white-space:nowrap">Video Muted</div></div>
            """)
        #expect(try await isShown("player", on: page) == false)
        #expect(try await addresses(on: page) == ["https://example.com/post"])
    }

    @Test
    func anEmbeddedVideoLinksToItsOwnPage() async throws {
        let page = try await loaded("""
            <iframe src="https://www.youtube.com/embed/abc_123-XYZ?feature=oembed" title="Old jeans" width="300" height="170"></iframe>
            <div style="position:relative;width:300px;height:0;padding-bottom:170px">
            <iframe src="https://player.vimeo.com/video/998877?h=1" style="position:absolute;top:0;left:0;width:100%;height:100%"></iframe></div>
            <iframe src="https://media.example.org/play/7" allow="autoplay; fullscreen" width="300" height="80"></iframe>
            """)
        #expect(try await addresses(on: page) == [
            "https://www.youtube.com/watch?v=abc_123-XYZ",
            "https://vimeo.com/998877",
            "https://media.example.org/play/7",
        ])
        #expect(try await text(on: page) == [
            "Old jeans This video isn’t in the saved copy. Open in Browser",
            "This video isn’t in the saved copy. Open in Browser",
            "This player isn’t in the saved copy. Open in Browser",
        ])
        let second = "document.querySelectorAll('[data-stower-video]')[1].getBoundingClientRect()"
        #expect(try await number("\(second).width", on: page) == 300)
        #expect(try await number("\(second).height", on: page) == 170)
    }

    @Test
    func aVideoWhoseFileCannotBeReachedIsReplaced() async throws {
        let site = try LocalSite()
        let address = try await site.start()
        defer { site.stop() }
        let page = try await loaded("""
            <video src="\(address)gone.mp4" controls style="width:320px;height:180px"></video>
            <video controls preload="none" style="width:320px;height:180px"><source src="\(address)gone.webm"></video>
            """)
        try await eventually { try await addresses(on: page).count == 2 }
        #expect(try await addresses(on: page).count == 2)
    }

    @Test
    func whatIsNotAPlayerIsLeftAlone() async throws {
        let page = try await loaded("""
            <iframe id="chart" srcdoc="<p>A chart</p>" width="300" height="170"></iframe>
            <iframe id="post" src="https://social.example.com/post/1" width="300" height="170"></iframe>
            <iframe src="https://www.youtube.com/embed/abc" width="1" height="1"></iframe>
            <video style="display:none"></video>
            <div style="position:relative;width:320px;height:180px"><video style="position:absolute;width:100%;height:100%"></video>
            <h1 id="over" style="position:relative;font-size:16px">A headline set over a moving background, long enough to be the title of a story</h1></div>
            """)
        #expect(try await addresses(on: page).isEmpty)
        for id in ["chart", "post", "over"] {
            #expect(try await isShown(id, on: page), "\(id)")
        }
    }

    /// A player pinned to a corner follows the reader down the page.
    @Test
    func aPlayerThatFollowsTheReaderIsPutAway() async throws {
        let page = try await loaded("""
            <p>Text</p><div id="pinned" style="position:fixed;bottom:0;right:0;width:320px;height:180px">
            <video style="width:100%;height:100%"></video></div>
            """)
        #expect(try await isShown("pinned", on: page) == false)
        #expect(try await addresses(on: page).isEmpty)
    }

    /// Where the page's scripts run, one may still give the player its video.
    @Test
    func anInteractivePageKeepsAPlayerItsScriptsMayFill() async throws {
        let page = try await loaded("<video id='v' style='width:320px;height:180px'></video>", runsPageScripts: true)
        #expect(try await isShown("v", on: page))
        #expect(try await addresses(on: page).isEmpty)
    }

    @Test
    func theLinkOpensInTheBrowser() async throws {
        let opened = LockIsolated<[URL]>([])
        let page = ReaderWebPageFactory.makePage(
            openExternalURL: { url in opened.withValue { $0.append(url) } },
            runsPageScripts: false
        )
        try await load("<video style='width:320px;height:180px'></video>", in: page)
        _ = try await page.callJavaScript(
            "document.querySelector('[data-stower-video]').shadowRoot.querySelector('a').click()"
        )
        try await eventually { !opened.value.isEmpty }
        #expect(opened.value.map(\.absoluteString) == ["https://example.com/post"])
    }

    // MARK: - Helpers

    private func loaded(_ body: String, runsPageScripts: Bool = false) async throws -> WebPage {
        let page = ReaderWebPageFactory.makePage(openExternalURL: { _ in }, runsPageScripts: runsPageScripts)
        try await load(body, in: page, runsPageScripts: runsPageScripts)
        return page
    }

    private func load(_ body: String, in page: WebPage, runsPageScripts: Bool = false) async throws {
        let html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width">
            <style>body{margin:0}p{height:20px;margin:0}video,iframe{display:block;border:0}</style></head><body>\(body)</body></html>
            """
        await ReaderOriginalPage.keepOffline(page, showing: Data())
        for try await event in page.load(html: html, baseURL: URL(string: "https://example.com/post#part")!)
        where event == .finished {
            break
        }
        await ReaderOriginalPage.installRuntime(on: page, runsPageScripts: runsPageScripts)
    }

    private func strings(_ expression: String, on page: WebPage) async throws -> [String] {
        try await page.callJavaScript("""
            return Array.from(document.querySelectorAll('[data-stower-video]')).map(function(host) {
                var link = host.shadowRoot.querySelector('a');
                return \(expression);
            });
            """) as? [String] ?? []
    }

    private func addresses(on page: WebPage) async throws -> [String] {
        try await strings("link.href", on: page)
    }

    private func text(on page: WebPage) async throws -> [String] {
        try await strings("Array.from(link.querySelectorAll('span')).map(s => s.textContent).join(' ')", on: page)
    }

    private func number(_ expression: String, on page: WebPage) async throws -> Double? {
        (try await page.callJavaScript("return \(expression)") as? NSNumber)?.doubleValue
    }

    private func isShown(_ id: String, on page: WebPage) async throws -> Bool {
        try await page.callJavaScript("return document.getElementById('\(id)').getClientRects().length > 0") as? Bool == true
    }

    private func eventually(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if try await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
