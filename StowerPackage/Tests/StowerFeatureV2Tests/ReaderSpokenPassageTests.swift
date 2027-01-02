import CustomDump
import Foundation
@testable import StowerFeature
import Testing
import WebKit

/// What is read aloud has to be highlighted and kept on screen in the page
/// the reader shows, whatever the page's blocks are numbered.
@MainActor
@Suite
struct ReaderSpokenPassageTests {
    @Test
    func theSentenceBeingReadIsHighlightedWhereverThePageHasIt() async throws {
        // As saved articles really are: the page has a picture and a table
        // that are not read, so its second block is the document's first.
        let page = try await loadedPage("""
            <h1 data-block-index="-1">Squeaky floors</h1>
            <figure data-block-index="0"><img alt=""><figcaption>A floor.</figcaption></figure>
            <p data-block-index="1">Boards rub on <a href="https://example.com">each other</a>.<sup>1</sup> Nails work loose.</p>
            <table data-block-index="2"><tr><td>Nails work loose in winter.</td></tr></table>
            <ul data-block-index="3"><li>Use “talc”.</li><li>Nails work loose.</li></ul>
            """)
        let passages = Self.passages([
            (0, "Boards rub on each other."),
            (0, "1 Nails work loose."),
            (1, "Use “talc” ."),
            (1, "Nails work loose."),
        ])

        var highlighted = [String?]()
        for passage in passages {
            _ = await show(passage.sequence, of: passages, on: page)
            highlighted.append(await highlight(on: page))
        }

        expectNoDifference(
            highlighted,
            ["Boards rub on each other", "1 Nails work loose", "Use “talc", "Nails work loose"]
        )
        let element = try await page.callJavaScript(
            "return [...CSS.highlights.get('stower-speech')][0].startContainer.parentElement.tagName;"
        ) as? String
        #expect(element == "LI")

        await ReaderSpokenPassagePage.clear(on: page)
        #expect(await highlight(on: page) == nil)
    }

    @Test
    func aPassageThatIsNotOnThePageLeavesTheOthersInPlace() async throws {
        let page = try await loadedPage(Self.paragraphs(20))
        var passages = (0..<20).map { SpeechBlock(index: $0, kind: .paragraph, text: Self.sentence($0)) }
        passages[4] = SpeechBlock(index: 4, kind: .paragraph, text: "19")

        _ = await show(4, of: passages, on: page)
        #expect(await highlight(on: page) == nil)
        _ = await show(5, of: passages, on: page)
        #expect(await highlight(on: page) == Self.sentence(5).dropLast().description)
    }

    @Test
    func thePageFollowsTheReadingUntilTheReaderScrollsAway() async throws {
        // The reader leaves room above an article for what covers its top.
        let page = try await loadedPage("<div style=\"height:60px\"></div>" + Self.paragraphs(40))
        let passages = (0..<40).map { SpeechBlock(index: $0, kind: .paragraph, text: Self.sentence($0)) }

        for sequence in 0..<10 {
            #expect(await show(sequence, of: passages, on: page) == true)
            #expect(try await isHighlightOnScreen(page), "Sentence \(sequence)")
        }

        // Long enough ago that the page is no longer moving by itself.
        try await Task.sleep(for: .seconds(1))
        _ = try await page.callJavaScript("scrollTo(0, document.documentElement.scrollHeight);")
        #expect(await show(10, of: passages, on: page) == false)
        #expect(try await !isHighlightOnScreen(page))

        #expect(await show(10, of: passages, on: page, mustFollow: true) == true)
        #expect(try await isHighlightOnScreen(page))
    }

    @Test
    func readingStartsAtWhatIsOnScreen() async throws {
        let page = try await loadedPage(Self.paragraphs(40))
        let passages = (0..<40).map { SpeechBlock(index: $0, kind: .paragraph, text: Self.sentence($0)) }
        let insets = ReaderInsets(top: 100, bottom: 0)

        #expect(await ReaderSpokenPassagePage.firstOnScreen(of: passages, insets: insets, on: page) == nil)

        // Paragraph 12 is then just below what covers the top of the page.
        _ = try await page.callJavaScript("scrollTo(0, 12 * 300 - 110);")
        #expect(await ReaderSpokenPassagePage.firstOnScreen(of: passages, insets: insets, on: page) == 12)

        // At the end there is nothing left to read, so it starts over.
        _ = try await page.callJavaScript("scrollTo(0, document.documentElement.scrollHeight);")
        #expect(await ReaderSpokenPassagePage.firstOnScreen(of: passages, insets: insets, on: page) == nil)
    }

    @Test
    func aPageThatChangedWhileItIsReadIsSearchedAgain() async throws {
        let page = try await loadedPage(Self.paragraphs(10))
        let passages = (0..<10).map { SpeechBlock(index: $0, kind: .paragraph, text: Self.sentence($0)) }
        _ = await show(0, of: passages, on: page)

        _ = try await page.callJavaScript("const all = document.body.innerHTML; document.body.innerHTML = all;")
        _ = await show(1, of: passages, on: page)
        #expect(await highlight(on: page) == Self.sentence(1).dropLast().description)
    }

    /// A PDF is shown as pictures of its pages, which have no words in them.
    @Test
    func aPageOfPicturesGoesToThePictureBeingRead() async throws {
        let page = try await loadedPage(
            (0..<10).map { "<figure data-block-index=\"\($0)\" style=\"height:900px;margin:0\"></figure>" }.joined()
        )
        let passages = (0..<10).map { SpeechBlock(index: $0, kind: .paragraph, text: Self.sentence($0)) }

        #expect(await show(6, of: passages, on: page) == true)
        #expect(await ReaderWebPageFactory.fetchTopBlockIndex(on: page) != 0)
        let top = try await page.callJavaScript(
            "return document.querySelector('[data-block-index=\"6\"]').getBoundingClientRect().top < innerHeight;"
        ) as? Bool
        #expect(top == true)
    }

    // MARK: - Helpers

    private static let names = ["ash", "birch", "cedar", "elm", "fir", "hazel", "larch", "maple", "oak", "pine"]

    private static func sentence(_ number: Int) -> String {
        "Floor \(number) is made of \(names[number % 10]) and it creaks."
    }

    private static func paragraphs(_ count: Int) -> String {
        (0..<count)
            .map { "<p data-block-index=\"\($0 + 3)\" style=\"height:300px;margin:0\">\(sentence($0))</p>" }
            .joined()
    }

    private static func passages(_ texts: [(Int, String)]) -> [SpeechBlock] {
        texts.enumerated().map { SpeechBlock(index: $1.0, kind: .paragraph, text: $1.1, sequence: $0) }
    }

    private func show(
        _ sequence: Int,
        of passages: [SpeechBlock],
        on page: WebPage,
        mustFollow: Bool = false
    ) async -> Bool? {
        await ReaderSpokenPassagePage.show(
            ReaderSpokenPassage(
                passages: passages,
                current: sequence,
                followRequest: 0,
                insets: ReaderInsets(top: 50, bottom: 80),
                isDark: false
            ),
            mustFollow: mustFollow,
            on: page
        )
    }

    private func highlight(on page: WebPage) async -> String? {
        let text = try? await page.callJavaScript(
            "const shown = CSS.highlights.get('stower-speech'); return shown && shown.size ? [...shown][0].toString() : null;"
        )
        return text as? String
    }

    private func isHighlightOnScreen(_ page: WebPage) async throws -> Bool {
        let isOnScreen = try await page.callJavaScript("""
            const box = [...CSS.highlights.get('stower-speech')][0].getBoundingClientRect();
            return box.top >= 50 && box.bottom <= innerHeight - 80;
            """)
        return isOnScreen as? Bool ?? false
    }

    private func loadedPage(_ body: String) async throws -> WebPage {
        let html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width">
            <style>html,body{margin:0}</style></head>
            <body><main id="stower-reader-document">\(body)</main></body></html>
            """
        let page = ReaderWebPageFactory.makePage { _ in }
        for try await event in page.load(
            Data(html.utf8),
            mimeType: "text/html",
            characterEncoding: .utf8,
            baseURL: URL(string: "https://example.com/article")!
        ) where event == .finished {
            break
        }
        return page
    }
}
