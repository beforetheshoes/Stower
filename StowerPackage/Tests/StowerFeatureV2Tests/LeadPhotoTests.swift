import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing
import WebKit

/// The lead photo is on screen from the first view of a new article to the
/// copy that is kept, once, and only if it is a photo.
struct LeadPhotoTests {
    private static let hero = "https://www.example.com/uploads/lead.jpg"
    private static let prose = String(repeating: "The surveyor cut a mark into the wall. ", count: 8)

    private func document(_ blocks: [ReaderBlock]) -> ReaderDocument {
        ReaderDocument(title: "Levels", blocks: blocks)
    }

    private func figure(_ address: String, width: Int? = nil) -> ReaderBlock {
        .figure(media: MediaDescriptor(kind: .image, sourceURL: address, width: width))
    }

    @Test
    func anArticleWithoutItsPhotoGetsIt() {
        #expect(LeadPhoto.address(Self.hero, above: document([.paragraph([.text(Self.prose)])])) == Self.hero)
    }

    @Test(arguments: [
        "https://www.example.com/uploads/lead-640x427.jpg",
        "https://i0.wp.com/www.example.com/uploads/lead.jpg?w=780",
    ])
    func aPhotoTheArticleOpensWithIsNotAddedAgain(address: String) {
        let article = document([.paragraph([.text("Kicker")]), figure(address), .paragraph([.text(Self.prose)])])
        #expect(LeadPhoto.address(Self.hero, above: article) == nil)
    }

    /// Image services put the size they serve in the address itself.
    @Test(arguments: [
        (
            "https://upload.wikimedia.org/wikipedia/en/c/cd/Selvage.jpg?utm_content=original",
            "https://thumb.wikimedia.org/wikipedia/en/thumb/c/cd/Selvage.jpg/500px-Selvage.jpg?utm_content=thumbnail"
        ),
        (
            "https://substackcdn.com/image/fetch/w_1200,h_675,c_fill,f_jpg/https%3A%2F%2Fmedia.example.com%2Fimages%2F506086f0_1280x800.webp",
            "https://substackcdn.com/image/fetch/w_1456,c_limit,f_webp/https%3A%2F%2Fmedia.example.com%2Fimages%2F506086f0_1280x800.webp"
        ),
        ("https://www.example.com/uploads/lead-1200x630.jpg", "https://cdn.example.net/uploads/lead-scaled.webp"),
    ])
    func aResizedCopyIsTheSamePhoto(hero: String, shown: String) {
        #expect(LeadPhoto.address(hero, above: document([figure(shown), .paragraph([.text(Self.prose)])])) == nil)
        let another = shown.replacing("Selvage", with: "Shawl").replacing("506086f0", with: "444a0f68").replacing("lead", with: "chart")
        #expect(LeadPhoto.address(hero, above: document([figure(another), .paragraph([.text(Self.prose)])])) == hero)
    }

    /// Sites store a second copy for sharing, under a name of its own.
    /// Every address of this service ends in the same few words.
    @Test
    func aPhotoResizedByBrightspotIsKnownByItsOriginal() {
        func served(_ size: String, _ name: String) -> String {
            "https://assets.example.com/dims4/default/5eef7cb/2147483647/resize/\(size)!/quality/85/"
                + "?url=https%3A%2F%2Ffiles.example.net%2F2b%2F\(name).jpg"
        }
        let hero = served("1200x630", "lead")
        #expect(LeadPhoto.address(hero, above: document([figure(served("420x280", "lead"))])) == nil)
        #expect(LeadPhoto.address(hero, above: document([figure(served("420x280", "chart"))])) == hero)
    }

    @Test
    func aLargePictureAtTheTopIsTheLeadPhoto() {
        let above = document([figure("https://www.example.com/uploads/opening.jpg", width: 1200), .paragraph([.text(Self.prose)])])
        #expect(LeadPhoto.address(Self.hero, above: above) == nil)
        let below = document([.paragraph([.text(Self.prose)]), figure("https://www.example.com/uploads/chart.jpg", width: 1200)])
        #expect(LeadPhoto.address(Self.hero, above: below) == Self.hero)
        let small = document([figure("https://www.example.com/uploads/portrait.jpg", width: 120), .paragraph([.text(Self.prose)])])
        #expect(LeadPhoto.address(Self.hero, above: small) == Self.hero)
    }

    /// A list is one block however long it is, so the same photo further
    /// down can be few blocks and many screens away.
    @Test
    func aPhotoFarBelowTheTopDoesNotCount() {
        let list = ReaderBlock.list(ordered: false, items: Array(repeating: [.text(Self.prose)], count: 8))
        let article = document([.paragraph([.text("Kicker")]), list, figure(Self.hero), .paragraph([.text(Self.prose)])])
        #expect(LeadPhoto.address(Self.hero, above: article) == Self.hero)
    }

    @Test(arguments: [
        nil, "", "file:///tmp/lead.jpg", "https://www.example.com/site-logo.png", "https://www.example.com/favicon.png",
    ])
    func whatIsNotAPhotoIsLeftOut(address: String?) {
        #expect(LeadPhoto.address(address, above: document([.paragraph([.text(Self.prose)])])) == nil)
    }

    @Test
    func theSavedCopyHasThePhotoInItsHeader() throws {
        var extraction = try RenderedArticleExtractor.extract(
            renderedHTML: """
                <html><head><title>Levels</title><meta property="og:image" content="\(Self.hero)?a=1&amp;b=2"></head>
                <body><article><h1>Levels</h1><p>\(Self.prose)</p><p>\(Self.prose)</p></article></body></html>
                """,
            sourceURL: try #require(URL(string: "https://www.example.com/levels"))
        )
        #expect(!extraction.readerHTML.contains("stower-hero"))
        extraction.addLeadPhoto(above: document([.paragraph([.text(Self.prose)])]))
        let photo = try #require(extraction.readerHTML.range(of: "<img class=\"stower-hero\" src=\"\(Self.hero)?a=1&amp;b=2\" alt=\"\"></header>"))
        let article = try #require(extraction.readerHTML.range(of: "<article id=\"stower-reader-article\">"))
        #expect(photo.upperBound <= article.lowerBound)
    }
}

/// The same, through a real capture.
@MainActor
@Suite(.serialized)
struct LeadPhotoCaptureTests {
    private func savedCopy(photo: String?) async throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lead-photo-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = LocalArchiveServer(archiveDir: folder, articlePath: "/", originURL: nil)
        let port = try await server.start()
        defer { server.stop() }
        let prose = String(repeating: "<p>The surveyor cut a mark into the wall, and measured every height from it.</p>", count: 8)
        try Data("""
            <!doctype html><html><head><title>Levels</title>
            <meta property="og:image" content="http://localhost:\(port)/lead.svg"></head>
            <body><article><h1>Levels</h1>\(prose)</article></body></html>
            """.utf8).write(to: folder.appendingPathComponent("index.html"))
        if let photo {
            try Data(photo.utf8).write(to: folder.appendingPathComponent("lead.svg"))
        }
        let captured = try await WebArticleCaptureClient.live.capture(try #require(URL(string: "http://localhost:\(port)/")))
        let itemID = UUID()
        defer {
            AssetArchiver.deleteArchive(for: itemID)
            try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent())
        }
        try ArticleCapturePackage.install(captured.artifact, for: itemID)
        let archive = try Data(contentsOf: #require(ArticleCapturePackage.archiveURL(for: itemID, original: false)))
        let unpacked = try #require(await ReaderCaptureArchive.unpack(archive))
        if unpacked.html.contains("class=\"stower-hero\"") {
            // In the archive itself, and so there without a connection.
            #expect(!unpacked.resources.isEmpty)
        }
        return unpacked.html
    }

    private func picture(width: Int, height: Int) -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"\(height)\"><rect width=\"100%\" height=\"100%\" fill=\"teal\"/></svg>"
    }

    @Test(.timeLimit(.minutes(1)))
    func thePhotoIsKeptWithTheSavedCopy() async throws {
        #expect(try await savedCopy(photo: picture(width: 1200, height: 800)).contains("class=\"stower-hero\""))
    }

    @Test(.timeLimit(.minutes(1)))
    func aTinyPictureIsLeftOut() async throws {
        #expect(try await !savedCopy(photo: picture(width: 64, height: 64)).contains("class=\"stower-hero\""))
    }

    @Test(.timeLimit(.minutes(1)))
    func aPhotoThatCannotBeFetchedLeavesNoGap() async throws {
        #expect(try await !savedCopy(photo: nil).contains("class=\"stower-hero\""))
    }
}

/// The page shown while an article is saved.
@MainActor
struct LeadPhotoEarlyPageTests {
    @Test(.timeLimit(.minutes(1)))
    func aPhotoThatFailsToLoadOnceIsAskedForAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("early-photo-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = LocalArchiveServer(archiveDir: folder, articlePath: "/", originURL: nil)
        let port = try await server.start()
        defer { server.stop() }
        let item = SavedItem(
            title: "Levels",
            content: "Body",
            sourceURL: "http://localhost:\(port)/",
            renderFormat: .structuredV1,
            heroImageURL: "http://localhost:\(port)/lead.svg"
        )
        let html = ReaderDocumentHTMLBuilder.buildReaderHTML(
            item: item,
            document: ReaderDocument(title: item.title, blocks: [.paragraph([.text("Body")])]),
            appearance: ReaderAppearanceSettings()
        )
        // Takes the links the page follows, which would otherwise go to macOS.
        let page = ReaderWebPageFactory.makePage { _ in }
        for try await event in page.load(html: html, baseURL: try #require(URL(string: "http://localhost:\(port)/")))
        where event == .finished {
            break
        }
        let photo = "document.querySelector('.stower-hero')"
        let hasFailed = try await waits(for: "\(photo) === null || (\(photo).complete && \(photo).naturalWidth === 0)", on: page)
        #expect(hasFailed)
        try Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1200\" height=\"800\"/>".utf8)
            .write(to: folder.appendingPathComponent("lead.svg"))
        let isShown = try await waits(for: "\(photo) !== null && \(photo).naturalWidth === 1200", on: page)
        #expect(isShown)
    }

    private func waits(for condition: String, on page: WebPage) async throws -> Bool {
        for _ in 0 ..< 60 {
            if try await page.callJavaScript("return \(condition);") as? Bool == true {
                return true
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}

/// What is being read stays on screen until what replaces it is ready.
@MainActor
struct ReaderPageSwapTests {
    private let item = UUID()

    private func key(_ version: Int) -> ReaderWebViewSession.LoadKey {
        ReaderWebViewSession.LoadKey(contentVersion: version, itemID: item)
    }

    @Test
    func theEarlierPageStaysUntilTheNextIsReady() {
        let session = ReaderWebViewSession()
        let early = WebPage()
        let finished = WebPage()
        session.beginLoading(key(1), keepingPage: false)
        session.page = early
        session.reveal()

        session.beginLoading(key(2), keepingPage: true)
        #expect(session.shownPages().map(\.id) == [ObjectIdentifier(early)])
        // A second change before the first was ready.
        session.page = WebPage()
        session.beginLoading(key(3), keepingPage: true)
        #expect(session.shownPages().map(\.id) == [ObjectIdentifier(early)])

        session.page = finished
        #expect(session.shownPages().map(\.id) == [ObjectIdentifier(early), ObjectIdentifier(finished)])
        session.reveal()
        #expect(session.shownPages().map(\.id) == [ObjectIdentifier(finished)])
    }

    @Test
    func anotherArticleDoesNotShowTheOneBefore() {
        let session = ReaderWebViewSession()
        session.beginLoading(key(1), keepingPage: false)
        session.page = WebPage()
        session.reveal()
        session.beginLoading(key(2), keepingPage: false)
        #expect(session.shownPages().isEmpty)
    }
}
