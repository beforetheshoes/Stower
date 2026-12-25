#if os(macOS)
import StowerData
@testable import StowerFeature
import Testing
import WebKit

/// The distance between the lines of a title, as WebKit sets it. A title
/// used to take the spacing of the text below it, which at the size of a
/// title left gaps as tall as the words.
@Suite
@MainActor
struct ReaderHeadingSpacingTests {
    private static let fontSizes = [
        ReaderAppearanceSettings.fontSizeRange.lowerBound, 19, ReaderAppearanceSettings.fontSizeRange.upperBound,
    ]
    private static let lineSpacings = [
        ReaderAppearanceSettings.lineSpacingRange.lowerBound, 8, ReaderAppearanceSettings.lineSpacingRange.upperBound,
    ]

    /// One page takes every setting in turn. A page for each is a WebKit
    /// process for each, which a small Mac spends longer starting than
    /// measuring.
    @Test
    func titlesAndHeadingsKeepTheirLinesTogether() async throws {
        let headings = (1...6).map { "<h\($0)>A heading</h\($0)>" }.joined()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        let page = """
            <html><head><style></style></head><body>
            <main id="stower-reader-document"><header class="stower-header"><h1>The title</h1></header>
            <article id="stower-reader-article">\(headings)<p>The text.</p></article></main>
            <div class="stower-article"><h1>The title of a text item</h1>\(headings)</div></body></html>
            """
        view.loadHTMLString(page, baseURL: nil)
        let deadline = ContinuousClock.now + .seconds(20)
        while try await view.evaluateJavaScript("document.readyState + document.querySelectorAll('p').length") as? String != "complete1",
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        for fontSize in Self.fontSizes {
            for lineSpacing in Self.lineSpacings {
                try await expectLinesTogether(in: view, fontSize: fontSize, lineSpacing: lineSpacing)
            }
        }
    }

    private func expectLinesTogether(in view: WKWebView, fontSize: Double, lineSpacing: Double) async throws {
        var settings = ReaderAppearanceSettings()
        settings.fontSize = fontSize
        settings.lineSpacing = lineSpacing
        let setting: Comment = "font size \(fontSize), line spacing \(lineSpacing)"
        let measured = try await view.callAsyncJavaScript(
            """
            document.querySelector('style').textContent = css;
            const ratios = (selector) => [...document.querySelectorAll(selector)].map((element) => {
              const style = getComputedStyle(element);
              return parseFloat(style.lineHeight) / parseFloat(style.fontSize);
            });
            return {
              size: [parseFloat(getComputedStyle(document.querySelector('p')).fontSize)],
              headings: ratios('h1, h2, h3, h4, h5, h6'),
              text: ratios('p'),
            };
            """,
            arguments: ["css": settings.readerCSS(pageWidth: 390)],
            contentWorld: .page
        )
        let values = try #require(measured as? [String: [Double]], setting)
        // The page is showing this setting, not the one before it.
        #expect(values["size"] == [fontSize], setting)
        let ratios = try #require(values["headings"], setting)
        #expect(ratios.count == 14, setting)
        #expect(ratios.allSatisfy { $0 > 1.1 && $0 < 1.3 }, "\(setting): \(ratios)")
        // The text itself follows the setting.
        let text = try #require(values["text"], setting)
        #expect(abs((text.first ?? 0) - (1.4 + lineSpacing / 20)) < 0.02, setting)
    }
}
#endif
