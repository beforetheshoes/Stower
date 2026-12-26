import ComposableArchitecture
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing
import WebKit

@MainActor
@Suite(.serialized)
struct ReaderImageTests {
    private static func picture(width: Int, height: Int, color: String = "red") -> String {
        let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='\(width)' height='\(height)'><rect width='100%' height='100%' fill='\(color)'/></svg>"
        return "data:image/svg+xml;base64,\(Data(svg.utf8).base64EncodedString())"
    }

    private static func load(_ body: String, asked: LockIsolated<[String]> = LockIsolated([])) async throws -> WebPage {
        let page = WebPage(
            configuration: WebPage.Configuration(),
            navigationDecider: ReaderNavigationDecider(
                openExternalURL: { url in asked.withValue { $0.append(url.absoluteString) } },
                openInlineEmbed: { _ in },
                toggleChrome: { asked.withValue { $0.append("toolbar") } },
                playVideo: {},
                enlargeImage: { asked.withValue { $0.append("image") } }
            )
        )
        for try await event in page.load(html: body, baseURL: URL(string: "https://example.com/story/")!) where event == .finished { break }
        await ReaderImageTap.install(on: page)
        _ = try await page.callJavaScript(ReaderWebPageFactory.contentTapScript)
        return page
    }

    private static func waitUntil(_ condition: @MainActor () async throws -> Bool) async throws -> Bool {
        for _ in 0 ..< 250 {
            if try await condition() {
                return true
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    // MARK: - Tapping

    @Test
    func aTapOnAnImageOpensItAndLeavesTheToolbarAlone() async throws {
        let asked = LockIsolated<[String]>([])
        let page = try await Self.load("<p id='text'>Text</p><img id='image' alt='A table' src=\"\(Self.picture(width: 300, height: 200))\">", asked: asked)
        _ = try await page.callJavaScript("document.getElementById('image').click();")
        #expect(try await Self.waitUntil { !asked.value.isEmpty })
        #expect(asked.value == ["image"])
        let image = try #require(await ReaderImageTap.tapped(on: page))
        #expect(image == ReaderImage(picture: .file(address: Self.picture(width: 300, height: 200), saved: nil), label: "A table", fullSizeAddress: nil))
        // It is told once.
        #expect(await ReaderImageTap.tapped(on: page) == nil)

        _ = try await page.callJavaScript("document.getElementById('text').click();")
        #expect(try await Self.waitUntil { asked.value.count > 1 })
        #expect(asked.value == ["image", "toolbar"])
    }

    @Test(arguments: [
        // A link to the same picture, larger, opens the picture.
        ("<a href='/full.png'><img id='image' src='PICTURE'></a>", "https://example.com/full.png"),
        // Any other link stays a link.
        ("<a href='/another-story'><img id='image' src='PICTURE'></a>", nil),
        ("<img id='image' src='PICTURE' style='width: 60px; height: 40px'>", nil),
        ("<button><img id='image' src='PICTURE'></button>", nil),
        ("<div class='stower-yt'><img id='image' src='PICTURE'></div>", nil),
    ])
    func onlyAnImageWorthACloserLookOpens(body: String, fullSize: String?) async throws {
        let page = try await Self.load(body.replacingOccurrences(of: "PICTURE", with: Self.picture(width: 300, height: 200)))
        // The page is not to go anywhere, whatever the tap does.
        _ = try await page.callJavaScript("document.addEventListener('click', (e) => e.preventDefault()); document.getElementById('image').click();")
        #expect(await ReaderImageTap.tapped(on: page)?.fullSizeAddress == fullSize)
    }

    /// A new article is on screen before all of it is saved, and stays there
    /// while the page with the rest of it loads.
    @Test
    func anImageOpensWhileANewerPageLoads() async throws {
        let item = UUID()
        let session = ReaderWebViewSession()
        session.beginLoading(ReaderWebViewSession.LoadKey(contentVersion: 1, itemID: item), keepingPage: false)
        let shown = try await Self.load("<img id='image' alt='A table' src=\"\(Self.picture(width: 300, height: 200))\">")
        session.page = shown
        session.reveal()
        session.beginLoading(ReaderWebViewSession.LoadKey(contentVersion: 2, itemID: item), keepingPage: true)

        for newer in [nil, try await Self.load("<p>More</p>")] {
            session.page = newer
            _ = try await shown.callJavaScript("document.getElementById('image').click();")
            let opened = LockIsolated<[String]>([])
            session.enlargeImage { image in opened.withValue { $0.append(image.label) } }
            #expect(try await Self.waitUntil { !opened.value.isEmpty })
            #expect(opened.value == ["A table"])
        }
    }

    @Test
    func aDrawingIsTakenWhole() async throws {
        let page = try await Self.load("<svg id='outer' width='300' height='200' aria-label='A map'><svg><rect id='shape' width='300' height='200'></rect></svg></svg>")
        _ = try await page.callJavaScript("document.getElementById('shape').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));")
        let image = try #require(await ReaderImageTap.tapped(on: page))
        guard case .drawing(let markup) = image.picture else {
            Issue.record("The drawing was not taken")
            return
        }
        #expect(markup.contains("id=\"outer\""))
        #expect(markup.contains("viewBox=\"0 0 300 200\""))
        #expect(image.label == "A map")
    }

    @Test
    func aSavedImageBringsItsBytes() throws {
        let saved = ReaderCaptureArchive.Resource(data: Data([1]), mimeType: "image/png")
        let address = "\(ReaderCaptureArchive.scheme)://item/0.png"
        let image = ReaderImage(["address": address, "label": "", "fullSize": ""]) { _ in saved }
        #expect(image == ReaderImage(picture: .file(address: address, saved: saved), label: "", fullSizeAddress: nil))
        #expect(ReaderImage(["label": "Nothing"]) { _ in saved } == nil)
    }

    /// What is shown until the page with the image has loaded.
    @Test
    func aSavedPhotoIsReadyBeforeItsPage() async throws {
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        let photo = ReaderCaptureArchive.Resource(data: try #require(Data(base64Encoded: png)), mimeType: "image/png")
        #expect(await ReaderImage(picture: .file(address: "", saved: photo), label: "").preview() != nil)
        #expect(await ReaderImage(picture: .file(address: "", saved: nil), label: "").preview() == nil)
        #expect(await ReaderImage(picture: .drawing(markup: "<svg></svg>"), label: "").preview() == nil)
    }

    // MARK: - Opening and closing

    @Test
    func openingAndClosingAnImage() async {
        let image = ReaderImage(picture: .drawing(markup: "<svg></svg>"), label: "A map")
        let store = TestStore(initialState: ReaderFeature.State(item: SavedItem(title: "Maps", content: "Body"))) {
            ReaderFeature()
        }
        await store.send(.imageTapped(image)) {
            $0.enlargedImage = ReaderImageFeature.State(image: image)
        }
        await store.send(.enlargedImage(.presented(.closeButtonTapped)))
        await store.receive(\.enlargedImage.dismiss) {
            $0.enlargedImage = nil
        }
        await store.send(.imageTapped(image)) {
            $0.enlargedImage = ReaderImageFeature.State(image: image)
        }
        await store.send(.enlargedImage(.presented(.swipedDown)))
        await store.receive(\.enlargedImage.dismiss) {
            $0.enlargedImage = nil
        }
    }

    // MARK: - The enlarged image

    private static func enlarge(_ image: ReaderImage, onSwipeDown: @escaping @MainActor () -> Void = {}) async throws -> WebPage {
        let page = ReaderImagePage.make(for: image, onSwipeDown: onSwipeDown)
        let html = ReaderImagePage.html(for: image, appearance: ReaderAppearanceSettings())
        for try await event in page.load(html: html, baseURL: URL(string: "about:blank")!) where event == .finished { break }
        return page
    }

    private static func width(on page: WebPage) async throws -> Double {
        try await page.callJavaScript("return document.getElementById('image').getBoundingClientRect().width / innerWidth;") as? Double ?? 0
    }

    @Test
    func aClickZoomsInAndAnotherBackOut() async throws {
        let image = ReaderImage(picture: .file(address: Self.picture(width: 4000, height: 400), saved: nil), label: "A \"wide\" <table>")
        let page = try await Self.enlarge(image)
        #expect(try await Self.waitUntil { try await abs(Self.width(on: page) - 1) < 0.01 })
        #expect(try await page.callJavaScript("return document.getElementById('image').alt;") as? String == "A \"wide\" <table>")
        let click = "document.getElementById('image').dispatchEvent(new PointerEvent('click', { pointerType: 'mouse', clientX: innerWidth - 1, clientY: innerHeight / 2, bubbles: true }));"
        _ = try await page.callJavaScript(click)
        #expect(try await Self.width(on: page) > 2)
        // It zooms to the place that was clicked.
        #expect(try await page.callJavaScript("return scrollX;") as? Double ?? 0 > 0)
        _ = try await page.callJavaScript(click)
        #expect(try await abs(Self.width(on: page) - 1) < 0.01)
    }

    @Test
    func aSavedImageIsShownFromItsBytes() async throws {
        let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='1600' height='900'></svg>"
        let saved = ReaderCaptureArchive.Resource(data: Data(svg.utf8), mimeType: "image/svg+xml")
        let image = ReaderImage(picture: .file(address: "\(ReaderCaptureArchive.scheme)://resource/3", saved: saved), label: "")
        let page = try await Self.enlarge(image)
        #expect(try await Self.waitUntil {
            try await page.callJavaScript("return document.getElementById('image').naturalWidth;") as? Int == 1600
        })
        #expect(try await Self.waitUntil { try await abs(Self.width(on: page) - 1) < 0.01 })
    }

    /// The drawing is a web page's, and none of its scripts are to run.
    @Test
    func aDrawingCannotRunScripts() async throws {
        let markup = "<svg viewBox='0 0 100 100'><script>window.didRun = true;</script><rect width='100' height='100' onclick='window.didRun = true'></rect></svg>"
        let page = try await Self.enlarge(ReaderImage(picture: .drawing(markup: markup), label: ""))
        _ = try await page.callJavaScript("document.querySelector('rect').dispatchEvent(new MouseEvent('click', { bubbles: true }));")
        #expect(try await page.callJavaScript("return window.didRun === true;") as? Bool == false)
        #expect(try await page.callJavaScript("return document.getElementById('image').style.width !== '';") as? Bool == true)
    }

    /// One finger, put down at the middle and lifted `distance` further down.
    private static func touch(_ page: WebPage, movingDown distance: Int = 0) async throws {
        let script = """
            const x = innerWidth / 2;
            const send = (type, y) => {
              const touch = { clientX: x, clientY: y };
              const event = new Event(type, { bubbles: true });
              Object.assign(event, { touches: type === 'touchend' ? [] : [touch], changedTouches: [touch] });
              document.getElementById('image').dispatchEvent(event);
            };
            send('touchstart', 100); send('touchmove', 100 + distance); send('touchend', 100 + distance);
            """
        _ = try await page.callJavaScript(script, arguments: ["distance": distance])
    }

    @Test
    func pullingTheImageDownClosesIt() async throws {
        let closed = LockIsolated(0)
        let drawing = ReaderImage(picture: .drawing(markup: "<svg viewBox='0 0 100 100'></svg>"), label: "")
        let page = try await Self.enlarge(drawing) { closed.withValue { $0 += 1 } }
        try await Self.touch(page, movingDown: 40)
        #expect((try await page.callJavaScript("return document.getElementById('image').style.transform;") as? String)?.isEmpty == true)
        try await Self.touch(page, movingDown: 200)
        #expect(try await Self.waitUntil { closed.value > 0 })
        #expect(closed.value == 1)
    }

    @Test
    func twoTapsZoomInAndTwoMoreBackOut() async throws {
        let closed = LockIsolated(0)
        let drawing = ReaderImage(picture: .drawing(markup: "<svg viewBox='0 0 100 100'></svg>"), label: "")
        let page = try await Self.enlarge(drawing) { closed.withValue { $0 += 1 } }
        let fitted = try await Self.width(on: page)
        try await Self.touch(page)
        #expect(try await Self.width(on: page) == fitted)
        try await Self.touch(page)
        #expect(try await Self.width(on: page) > fitted * 1.4)
        // Enlarged, it is moved around and not pulled away.
        try await Self.touch(page, movingDown: 200)
        #expect(try await Self.width(on: page) > fitted * 1.4)
        try await Self.touch(page)
        try await Self.touch(page)
        #expect(try await Self.width(on: page) == fitted)
        #expect(closed.value == 0)
    }

    // MARK: - The full-size version

    nonisolated private static func file(_ width: Int, _ height: Int) -> LocalSite.Page {
        LocalSite.Page(
            contentType: "image/svg+xml",
            body: "<svg xmlns='http://www.w3.org/2000/svg' width='\(width)' height='\(height)'><rect width='100%' height='100%' fill='red'/></svg>"
        )
    }

    /// A picture of a table is often shown small, and links to a readable one.
    @Test(.timeLimit(.minutes(2)))
    func aSmallImageThatLinksToItsFullSizeIsSavedAtThatSize() async throws {
        let prose = (1...6).map { "<p>Part \($0): the surveyor cut a mark into the wall of the lock house, and measured every height in the valley from it.</p>" }
        let site = try LocalSite()
        site.pages.withValue {
            $0["/"] = LocalSite.Page(body: """
                <!doctype html><html><head><title>Heights</title></head><body><main><h1>Heights</h1>\(prose.joined())
                <a href="/table-full.png"><img src="/table.png" alt="table"></a>
                <a href="/other-full.png"><img src="/other.png" alt="other"></a>\(prose.joined())</main></body></html>
                """)
            $0["/table.png"] = Self.file(400, 300)
            $0["/table-full.png"] = Self.file(1600, 1200)
            $0["/other.png"] = Self.file(400, 300)
            // Not the same picture.
            $0["/other-full.png"] = Self.file(1600, 400)
        }
        let address = try await site.start()
        defer { site.stop() }
        let captured = try await WebArticleCaptureSession.capture(address)
        defer { try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent()) }
        let addresses = captured.ingestion.document.blocks.flatMap { block -> [String] in
            guard case .figure(let media) = block else { return [] }
            return [media.sourceURL]
        }
        #expect(addresses.map { URL(string: $0)?.lastPathComponent } == ["table-full.png", "other.png"])
    }
}
