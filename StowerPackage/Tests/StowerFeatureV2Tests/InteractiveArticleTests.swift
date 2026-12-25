import ComposableArchitecture
import DependenciesTestSupport
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing
import WebKit

/// What makes an article open as the page its site made instead of in Reader
/// View. A short news story once did because of an ad: the ad's script lists
/// "Vega OS" among the devices it knows, and Vega is also a charting library.
@Suite
struct InteractiveArticleTests {
    static let prose = """
        <p>The update is out today for every phone and tablet that can run it, and it is small enough \
        to be downloaded in a minute or two on most connections.</p>
        <p>There is nothing new to look at once it has been installed, but the flaw that it closes is \
        serious enough that nobody should wait until the weekend.</p>
        """
    static let adScript = "<script>var os=[[/kepler (aft)/i],[`Vega OS`],['webgl','Three.js']]</script>"
    static let adFrame = """
        <div class="adnm-html-topscroll-frame-wrapper" style="height: 1092.8px">\
        <canvas></canvas><svg><animate attributeName="x"/></svg></div>
        """

    private func isInteractive(_ body: String, head: String = "") throws -> Bool {
        try RenderedArticleExtractor.extract(
            renderedHTML: "<html><head><title>A small update</title>\(head)</head><body>\(body)</body></html>",
            sourceURL: #require(URL(string: "https://example.com/news/update"))
        ).isInteractive
    }

    @Test(arguments: [
        adScript + "<article>\(prose)</article>",
        "<article>\(prose)\(adScript)</article>",
        "<article>\(prose)</article><script src=\"https://ads.example.net/las-vegas-hotels.js\"></script>",
        adFrame + "<article>\(prose)</article>",
        "<main><article>\(prose)</article><div><canvas></canvas></div></main>",
        "<article>\(prose)<div id=\"ad-slot-3\"><canvas></canvas></div></article>",
        "<article>\(prose)<div class=\"loading-spinner\"><svg><animateTransform/></svg></div></article>",
        "<article>\(prose)</article><article><p>Another story</p><canvas></canvas></article>",
    ])
    func whatIsAroundAnArticleDoesNotMakeItInteractive(body: String) throws {
        #expect(try !isInteractive(body))
    }

    @Test(arguments: [
        "<article><div>\(prose)</div><div class=\"demo\"><canvas></canvas></div></article>",
        "<div>\(prose)</div><div><canvas></canvas></div>",
        "<article>\(prose)<div id=\"chart\"></div><script>Plotly.newPlot('chart', data)</script></article>",
        "<article>\(prose)<script src=\"https://cdn.example.com/npm/vega@5.30\"></script></article>",
        """
        <article>\(prose)<script type="module">
        import {Runtime} from "https://cdn.example.com/npm/@observablehq/runtime@5/dist/runtime.js"
        </script></article>
        """,
    ])
    func whatIsInAnArticleStillDoes(body: String) throws {
        #expect(try isInteractive(body))
    }

    @Test
    func aLibraryLoadedInTheHeadStillCounts() throws {
        #expect(try isInteractive("<article>\(Self.prose)</article>", head: "<script src=\"/js/d3.min.js\"></script>"))
    }
}

/// How an article that was saved as interactive opens.
@MainActor
@Suite
struct InteractiveArticleReaderTests {
    private let document = ReaderDocument(
        title: "A small update",
        blocks: InteractiveArticleTests.prose.split(separator: "</p>").map { part in
            .paragraph([.text(part.replacing("<p>", with: "").trimmingCharacters(in: .whitespacesAndNewlines))])
        }
    )

    private var saved: SavedItem {
        var item = SavedItem(
            title: "A small update",
            content: "Text",
            id: UUID(1),
            sourceURL: "https://example.com/news/update",
            renderFormat: .webView
        )
        item.captureVersion = 1
        return item
    }

    private func page(_ extra: String) -> String {
        "<html><body>\(InteractiveArticleTests.adScript)<article>\(InteractiveArticleTests.prose)\(extra)</article></body></html>"
    }

    private func store(
        _ state: ReaderFeature.State,
        sourceHTML: String?,
        preference: RenderFormat? = nil,
        written: LockIsolated<[RenderFormat]> = LockIsolated([])
    ) -> TestStoreOf<ReaderFeature> {
        let store = TestStore(initialState: state) {
            ReaderFeature()
        } withDependencies: { [document] in
            $0.continuousClock = ImmediateClock()
            $0.stowerRepository.loadReaderDocument = { _ in document }
            $0.stowerRepository.loadSourceHTML = { _ in sourceHTML }
            $0.stowerRepository.saveRenderFormat = { _, format in written.withValue { $0.append(format) } }
            $0.readerDisplayPreferenceClient.load = { _ in preference }
            $0.cloudAssetClient.download = { _, _ in throw URLError(.notConnectedToInternet) }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)
        return store
    }

    @Test
    func anArticleSavedAsInteractiveByMistakeOpensInReaderView() async {
        let written = LockIsolated<[RenderFormat]>([])
        let store = store(ReaderFeature.State(item: saved), sourceHTML: page(""), written: written)
        // Neither view is shown before it is known which.
        #expect(store.state.isChoosingFormat)

        await store.send(.load)
        await store.receive(\.formatChecked)

        #expect(!store.state.isChoosingFormat)
        #expect(store.state.effectiveRenderFormat == .structuredV1)
        #expect(store.state.renderModeOverride == nil)
        #expect(written.value == [.structuredV1])
        await store.skipInFlightEffects(strict: false)
    }

    @Test(arguments: ["<canvas></canvas>", nil])
    func anInteractiveArticleStillOpensAsItsPage(extra: String?) async {
        let written = LockIsolated<[RenderFormat]>([])
        let store = store(ReaderFeature.State(item: saved), sourceHTML: extra.map(page), written: written)

        await store.send(.load)
        await store.receive(\.formatChecked)

        #expect(!store.state.isChoosingFormat)
        #expect(store.state.effectiveRenderFormat == .webView)
        #expect(written.value.isEmpty)
        await store.skipInFlightEffects(strict: false)
    }

    @Test(arguments: [RenderFormat.webView, .structuredV1])
    func theViewChosenForASiteWins(choice: RenderFormat) async {
        let written = LockIsolated<[RenderFormat]>([])
        let store = store(ReaderFeature.State(item: saved), sourceHTML: page(""), preference: choice, written: written)

        await store.send(.load)
        await store.receive(\.displayPreferenceLoaded)

        #expect(!store.state.isChoosingFormat)
        #expect(store.state.effectiveRenderFormat == choice)
        await store.skipInFlightEffects(strict: false)
    }

    @Test
    func anArticleBeingReadStaysInReaderViewWhenItsPageArrives() async {
        var early = saved
        early.renderFormat = .structuredV1
        early.captureVersion = 0
        var state = ReaderFeature.State(item: early)
        state.document = document
        let store = store(state, sourceHTML: page("<canvas></canvas>"))

        await store.send(.finishedCaptureLoaded(saved, document, page("<canvas></canvas>")))

        #expect(store.state.effectiveRenderFormat == .structuredV1)
        #expect(!store.state.isChoosingFormat)
        // Original View is still what the menu offers.
        #expect(store.state.hasInteractiveContent)
        await store.send(.switchRenderMode(.webView))
        #expect(store.state.effectiveRenderFormat == .webView)
        await store.skipInFlightEffects(strict: false)
    }

    @Test
    func aPageThatCannotBeReadGivesWayToReaderView() async {
        let store = store(ReaderFeature.State(item: saved), sourceHTML: page("<canvas></canvas>"))
        await store.send(.load)
        await store.receive(\.formatChecked)
        await store.send(.originalPageUnreadable)
        #expect(store.state.effectiveRenderFormat == .structuredV1)

        // One that was asked for stays.
        await store.send(.switchRenderMode(.webView))
        await store.send(.originalPageUnreadable)
        #expect(store.state.effectiveRenderFormat == .webView)
        await store.skipInFlightEffects(strict: false)
    }

    /// An imported website, or a page with no text, has no Reader View.
    @Test(arguments: [0, 1])
    func aPageWithNothingElseToShowStays(captureVersion: Int) async {
        var item = saved
        item.captureVersion = captureVersion
        var state = ReaderFeature.State(item: item)
        state.document = captureVersion == 0 ? document : ReaderDocument(title: "", blocks: [])
        let store = store(state, sourceHTML: nil)

        await store.send(.originalPageUnreadable)

        #expect(store.state.effectiveRenderFormat == .webView)
    }

    @Test(.dependencies { $0.controlRepositoryWrites() })
    func theCorrectedFormatIsKeptAndNothingIsSynced() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        let source = "https://example.com/news/update"
        let item = try await repository.createItemFromIngestion(
            IngestionResult(
                title: "A small update",
                sourceURL: source,
                canonicalURL: source,
                excerpt: "Text",
                author: nil,
                publishedAt: nil,
                siteName: nil,
                heroImageURL: nil,
                readingTimeMinutes: 1,
                hasRichMedia: false,
                renderFormat: .webView,
                processingState: .ready,
                processingError: nil,
                document: document,
                plainText: "Text",
                media: [],
                embeds: []
            )
        )
        #expect(item.renderFormat == .webView)
        try await repository.saveRenderFormat(item.id, .structuredV1)
        let corrected = try #require(try await repository.loadItem(item.id))
        #expect(corrected.renderFormat == .structuredV1)
        #expect(corrected.updatedAt == item.updatedAt)
    }
}

/// An original page can start with a screen of nothing: the room an ad had
/// on the page, without the ad.
@MainActor
@Suite(.serialized)
struct BlankOriginalPageTests {
    nonisolated private static let text = InteractiveArticleTests.prose
    nonisolated private static let ad = """
        <div style="height: 5000px; background: white"><span>Advertisement</span>\
        <iframe title="3rd party ad content" style="width: 300px; height: 600px"></iframe></div>
        """

    @Test(.timeLimit(.minutes(1)), arguments: [
        (ad + text, true),
        ("", true),
        ("<div style=\"display: none\">\(text)</div>", true),
        (text + ad, false),
        ("<p>Try it</p><canvas width=\"300\" height=\"300\"></canvas>" + ad, false),
        ("<iframe srcdoc=\"A model\" style=\"width: 300px; height: 300px\"></iframe>", false),
    ])
    func aPageIsBlankWhenItsFirstScreenIs(body: String, isBlank: Bool) async throws {
        let page = ReaderWebPageFactory.makePage { _ in }
        for try await event in page.load(html: "<html><body>\(body)</body></html>", baseURL: URL(string: "about:blank")!)
        where event == .finished {
            break
        }
        #expect(await ReaderOriginalPage.looksBlank(page) == isBlank)
    }
}
