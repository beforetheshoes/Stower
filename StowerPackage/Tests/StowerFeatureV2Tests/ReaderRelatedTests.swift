import ComposableArchitecture
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing
import WebKit

@MainActor
@Suite
struct ReaderRelatedTests {
    nonisolated private static let articles = [
        RelatedArticle(id: UUID(1), title: "Comets & <b>dust</b>", siteName: "Harbor News", point: "Dust came back."),
        RelatedArticle(id: UUID(2), title: "The Moon"),
    ]

    // MARK: On the page

    private func page(_ reports: LockIsolated<[Double]>, opened: LockIsolated<[UUID]>) async throws -> WebPage {
        let blocks = (0..<10)
            .map { "<p data-block-index=\"\($0)\" style=\"height:600px;margin:0\">Block \($0)</p>" }
            .joined()
        let html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width">
            <style>html,body{margin:0}</style></head>
            <body><div id="stower-reader-document">\(blocks)</div></body></html>
            """
        let page = ReaderWebPageFactory.makePage(
            openExternalURL: { _ in Issue.record("A tap left the app") },
            reportProgress: { report in reports.withValue { $0.append(report.fraction ?? -1) } },
            openRelated: { id in opened.withValue { $0.append(id) } }
        )
        for try await event in page.load(
            Data(html.utf8),
            mimeType: "text/html",
            characterEncoding: .utf8,
            baseURL: URL(string: "https://example.com/article")!
        ) where event == .finished {
            break
        }
        await ReaderWebPageFactory.installReaderRuntime(on: page)
        await ReaderWebPageFactory.installProgressReporter(on: page)
        // The reader's own style, which hides a site's menus.
        await ReaderWebPageFactory.updateCSS(ReaderAppearanceSettings().readerCSS(pageWidth: 800), on: page)
        return page
    }

    /// How far the page scrolls.
    private func endOfPage(_ page: WebPage) async throws -> Double {
        let end = try await page.callJavaScript("return document.documentElement.scrollHeight - innerHeight;")
        return try #require(end as? Double)
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            if try await condition() {
                return true
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    @Test(.timeLimit(.minutes(1)))
    func theListFollowsTheArticleAndATapOpensOne() async throws {
        let opened = LockIsolated([UUID]())
        let page = try await page(LockIsolated([]), opened: opened)
        await ReaderRelatedSection.show(Self.articles, on: page)
        // Shown again, it replaces itself.
        await ReaderRelatedSection.show(Self.articles, on: page)
        let titles = try await page.callJavaScript("""
            return [...document.querySelectorAll('#stower-related .title')].map((title) => title.textContent);
            """) as? [String]
        #expect(titles == ["Comets & <b>dust</b>", "The Moon"])
        let isLast = try await page.callJavaScript("""
            var list = document.getElementById('stower-reader-document').lastElementChild;
            return list.id === 'stower-related' && !list.querySelector('[data-block-index]') && !list.dataset.blockIndex;
            """) as? Bool
        #expect(isLast == true)
        let hidden = try await page.callJavaScript("""
            return [...document.querySelectorAll('#stower-related, #stower-related :is(h2, a, span)')]
                .filter((part) => part.getBoundingClientRect().height === 0).length;
            """) as? Int
        #expect(hidden == 0)

        _ = try await page.callJavaScript("document.querySelector('#stower-related a').click();")
        #expect(try await waitUntil { opened.value == [UUID(1)] })

        await ReaderRelatedSection.show([], on: page)
        #expect(try await page.callJavaScript("return document.querySelectorAll('#stower-related').length;") as? Int == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func theEndOfTheTextIsStillTheEndOfTheArticle() async throws {
        let reports = LockIsolated([Double]())
        let page = try await page(reports, opened: LockIsolated([]))
        let many = (1...12).map { RelatedArticle(id: UUID($0), title: "Article \($0)", point: "A point.") }
        let end = try await endOfPage(page)
        await ReaderRelatedSection.show(many, on: page)
        #expect(try await endOfPage(page) > end + 600)
        _ = try await page.callJavaScript("window.scrollTo(0, end);", arguments: ["end": end])
        #expect(try await waitUntil { reports.value.last == 1 })
    }

    /// Reading aloud finds its place by words. Those of the list are not the
    /// article's, and the article is over where its own text is.
    @Test(.timeLimit(.minutes(1)))
    func readingAloudTakesNoNoticeOfTheList() async throws {
        let page = try await page(LockIsolated([]), opened: LockIsolated([]))
        let missing = "A sentence that only the list has and that the article does not have."
        let passages = (0..<10).map { SpeechBlock(index: $0, kind: .paragraph, text: "Block \($0)") }
            + [SpeechBlock(index: 10, kind: .paragraph, text: missing)]
        let many = (1...12).map { RelatedArticle(id: UUID($0), title: "Article \($0)", point: missing) }
        let end = try await endOfPage(page)
        await ReaderRelatedSection.show(many, on: page)

        // Where the article alone would end, there is nothing left to read.
        _ = try await page.callJavaScript("window.scrollTo(0, end);", arguments: ["end": end])
        #expect(await ReaderSpokenPassagePage.firstOnScreen(of: passages, insets: .zero, on: page) == nil)

        for sequence in [9, 10] {
            let passage = ReaderSpokenPassage(
                passages: passages,
                current: sequence,
                followRequest: 0,
                insets: .zero,
                isDark: false
            )
            _ = await ReaderSpokenPassagePage.show(passage, mustFollow: false, on: page)
            let highlighted = try await page.callJavaScript(
                "return [...CSS.highlights.get('stower-speech')].map((range) => range.toString()).join();"
            ) as? String
            // What is not in the article leaves the last passage lit.
            #expect(highlighted == "Block 9")
        }
    }

    // MARK: In the reader

    @Test
    func theReaderAsksForThreeAndWaitsForATap() async {
        let asked = LockIsolated<Int?>(nil)
        let store = TestStore(initialState: ReaderRelatedFeature.State(itemID: UUID(9))) {
            ReaderRelatedFeature()
        } withDependencies: {
            $0.stowerRepository.related.articles = { _, limit in
                asked.setValue(limit)
                return Self.articles
            }
        }
        await store.send(.appeared)
        await store.receive(.loaded(Self.articles)) { $0.articles = Self.articles }
        #expect(asked.value == 3)
        await store.send(.articleTapped(UUID(1)))
    }

    // MARK: Opening

    private func appStore(_ state: AppFeature.State) -> TestStoreOf<AppFeature> {
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.date.now = Date(timeIntervalSince1970: 1000)
        }
        store.exhaustivity = .off
        return store
    }

    @Test
    func aRelatedArticleTakesTheReadersPlace() async {
        var state = AppFeature.State()
        state.reader = ReaderFeature.State(itemID: UUID(1))
        state.readerQueue = [UUID(1), UUID(5)]
        let store = appStore(state)
        await store.send(.reader(.presented(.related(.articleTapped(UUID(2)))))) {
            $0.reader = ReaderFeature.State(itemID: UUID(2), appearance: $0.cachedAppearance)
            $0.readerQueue = [UUID(2)]
            $0.library.openItemID = UUID(2)
        }
        await store.skipInFlightEffects()
    }

    @Test
    func aShelfCardOpensItsArticle() async {
        let store = appStore(AppFeature.State())
        await store.send(.library(.shelf(.articleTapped(UUID(3))))) {
            $0.reader = ReaderFeature.State(itemID: UUID(3), appearance: $0.cachedAppearance)
            $0.library.openItemID = UUID(3)
        }
        await store.skipInFlightEffects(strict: false)
    }

    @Test
    func theShelfIsChosenWhenTheAppOpensAndWhenItComesBack() async {
        let days = LockIsolated([String]())
        let now = LockIsolated(Date(timeIntervalSince1970: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.date = DateGenerator { now.value }
            $0.libraryShelfDay = { [calendar] in LibraryShelfDay(now.value, calendar: calendar) }
            $0.stowerRepository.related.prepareShelf = { day in
                days.withValue { $0.append(day.key) }
                throw CancellationError()
            }
        }
        store.exhaustivity = .off
        await store.send(.startupFinished)
        await store.send(.sceneDidEnterBackground)
        await store.skipInFlightEffects(strict: false)
        now.setValue(Date(timeIntervalSince1970: 86_400))
        await store.send(.sceneDidBecomeActive)
        await store.skipInFlightEffects(strict: false)
        #expect(days.value.last == "1970-01-02")
    }
}
