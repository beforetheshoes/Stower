import Foundation
@testable import StowerFeature
import Testing
import WebKit

/// A restored reading position has to survive whatever the page does after
/// the restore: pictures arriving, fonts loading, styles being applied.
@MainActor
@Suite
struct ReaderPositionHoldTests {
    @Test
    func aRestoredPositionSurvivesThePageBeingRestyled() async throws {
        let page = try await loadedPage()
        await ReaderWebPageFactory.scrollToBlock(12, on: page)
        #expect(await ReaderWebPageFactory.fetchTopBlockIndex(on: page) == 12)

        try await restyle(page, pushingContentDownBy: 900)

        #expect(await settledTopBlock(on: page, expecting: 12) == 12)
    }

    @Test
    func oncePagedByTheReaderThePageIsLeftWhereTheyPutIt() async throws {
        let page = try await loadedPage()
        await ReaderWebPageFactory.scrollToBlock(12, on: page)
        _ = try await page.callJavaScript("window.dispatchEvent(new Event('wheel'));")

        try await restyle(page, pushingContentDownBy: 900)
        try await Task.sleep(for: .milliseconds(400))

        let top = try #require(await ReaderWebPageFactory.fetchTopBlockIndex(on: page))
        #expect(top < 12)
    }

    @Test
    func aJumpFromTheContentsListIsNotPulledBackToTheRestoredPosition() async throws {
        let page = try await loadedPage()
        await ReaderWebPageFactory.scrollToBlock(12, on: page)
        await ReaderWebPageFactory.jumpToBlock(20, on: page)

        try await restyle(page, pushingContentDownBy: 900)
        try await Task.sleep(for: .milliseconds(400))

        let top = try #require(await ReaderWebPageFactory.fetchTopBlockIndex(on: page))
        #expect(top != 12)
    }

    /// The address of a note is on the article's website, so following the
    /// link as a link would leave the app.
    @Test
    func aTappedFootnoteScrollsToItsNote() async throws {
        let page = try await loadedPage(ending: "<p id=\"n&#246;te\" data-block-index=\"40\" style=\"height:900px\">Note</p>")
        let followed = try await page.callJavaScript("""
            const link = document.createElement('a');
            link.href = '#n%C3%B6te';
            document.body.prepend(link);
            return link.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
            """) as? Bool
        #expect(followed == false)
        #expect(await settledTopBlock(on: page, expecting: 40) == 40)
    }

    /// Find in page and a tap on the status bar scroll the page without
    /// any event on it that says the reader asked.
    @Test(.timeLimit(.minutes(1)))
    func aScrollThePageDidNotMakeItselfEndsTheHold() async throws {
        let page = try await loadedPage()
        await ReaderWebPageFactory.scrollToBlock(12, on: page)
        try await Task.sleep(for: .milliseconds(200))
        // The page hears of the scroll with its next frame, which a busy Mac
        // can take a while to get to.
        _ = try await page.callJavaScript("""
            await new Promise((resolve) => {
              window.addEventListener('scroll', resolve, { once: true });
              window.scrollTo(0, 0);
            });
            """)

        try await restyle(page, pushingContentDownBy: 900)
        try await Task.sleep(for: .milliseconds(400))

        let top = try #require(await ReaderWebPageFactory.fetchTopBlockIndex(on: page))
        #expect(top == 0)
    }

    @Test
    func theHoldLastsThroughOneChangeAfterAnother() async throws {
        let page = try await loadedPage()
        await ReaderWebPageFactory.scrollToBlock(12, on: page)
        for height in [300, 900, 100, 1500] {
            try await restyle(page, pushingContentDownBy: height)
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(await settledTopBlock(on: page, expecting: 12) == 12)
    }

    private func loadedPage(ending: String = "") async throws -> WebPage {
        let blocks = (0..<40)
            .map { "<p data-block-index=\"\($0)\" style=\"height:300px;margin:0\">Block \($0)</p>" }
            .joined()
        let html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width">
            <style>html,body{margin:0}</style></head>
            <body>\(blocks)\(ending)</body></html>
            """
        // The reader's own page, which takes the links its scripts report
        // through. A plain page hands them to the Mac, and the Mac asks
        // which app should open them.
        let page = ReaderWebPageFactory.makePage { _ in }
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
        return page
    }

    /// Padding on the body is what the reader stylesheet changes, and it is
    /// a change WebKit's own scroll anchoring does not follow.
    private func restyle(_ page: WebPage, pushingContentDownBy height: Int) async throws {
        _ = try await page.callJavaScript(
            "document.body.style.paddingTop = '\(height)px';"
        )
    }

    /// The page re-anchors when its next frame is laid out, so the answer is
    /// asked for until it is the one expected or time runs out.
    private func settledTopBlock(on page: WebPage, expecting expected: Int) async -> Int? {
        var top: Int?
        for _ in 0..<40 {
            top = await ReaderWebPageFactory.fetchTopBlockIndex(on: page)
            if top == expected { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return top
    }
}
