#if os(macOS)
import StowerData
@testable import StowerFeature
import Testing
import WebKit

/// How a table with more columns than a phone has room for is laid out. Its
/// columns used to be squeezed until words broke in the middle.
@Suite
@MainActor
struct ReaderTableLayoutTests {
    @Test
    func aWideTableScrollsInsteadOfBreakingItsWords() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        let links = LinkCatcher()
        view.navigationDelegate = links
        let table = """
            | Product | Key Features | Materials | Strength/Durability | Price |
            |---|---|---|---|---|
            | Mountain Boots | Higher stitch count, reinforced eyelets | Waterproof leather | Durable but prone to creasing | $80 (equivalent to $800) |
            """
        let document = ReaderDocument(title: "Boots", blocks: [.table(markdown: table), .paragraph([.text("The text.")])])
        let source = ReaderHTMLSource.document(
            ReaderDocumentPage(
                item: SavedItem(title: "Boots", content: ""),
                document: document,
                appearance: ReaderAppearanceSettings(),
                pageWidth: 390,
                fontScale: 1,
                restoreBlockIndex: nil,
                insets: .zero
            )
        )
        view.loadHTMLString(await source.build(), baseURL: nil)
        let deadline = ContinuousClock.now + .seconds(20)
        while try await view.evaluateJavaScript("document.readyState + document.querySelectorAll('td').length") as? String != "complete5",
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let broken = try #require(try await view.evaluateJavaScript("""
            [...document.querySelectorAll('th, td')].flatMap(cell => {
              const text = cell.firstChild; const words = [];
              for (const match of text.data.matchAll(/[A-Za-z0-9$]+/g)) {
                const range = document.createRange();
                range.setStart(text, match.index); range.setEnd(text, match.index + match[0].length);
                if (range.getClientRects().length > 1) words.push(match[0]);
              }
              return words;
            })
            """) as? [String])
        #expect(broken.isEmpty, "\(broken)")
        // The table scrolls, and the page does not.
        #expect(try await view.evaluateJavaScript("(t => t.scrollWidth > t.clientWidth)(document.querySelector('table'))") as? Bool == true)
        #expect(try await view.evaluateJavaScript("document.body.scrollWidth <= innerWidth") as? Bool == true)

        // The page reports the reading position by following a link. It has
        // to end here: macOS would ask which app should open it.
        while links.caught == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(links.caught?.scheme == "stower-reader")
    }
}

/// Lets the page itself load, and takes any link it follows.
@MainActor
private final class LinkCatcher: NSObject, WKNavigationDelegate {
    private(set) var caught: URL?

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, url.scheme != "about" else { return .allow }
        caught = url
        return .cancel
    }
}
#endif
