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
    nonisolated private static let fontSizes = [
        ReaderAppearanceSettings.fontSizeRange.lowerBound, 19, ReaderAppearanceSettings.fontSizeRange.upperBound,
    ]
    nonisolated private static let lineSpacings = [
        ReaderAppearanceSettings.lineSpacingRange.lowerBound, 8, ReaderAppearanceSettings.lineSpacingRange.upperBound,
    ]

    @Test(arguments: fontSizes, lineSpacings)
    func titlesAndHeadingsKeepTheirLinesTogether(fontSize: Double, lineSpacing: Double) async throws {
        var settings = ReaderAppearanceSettings()
        settings.fontSize = fontSize
        settings.lineSpacing = lineSpacing
        let headings = (1...6).map { "<h\($0)>A heading</h\($0)>" }.joined()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        let page = """
            <html><head><style>\(settings.readerCSS(pageWidth: 390))</style></head><body>
            <main id="stower-reader-document"><header class="stower-header"><h1>The title</h1></header>
            <article id="stower-reader-article">\(headings)<p>The text.</p></article></main>
            <div class="stower-article"><h1>The title of a text item</h1>\(headings)</div></body></html>
            """
        view.loadHTMLString(page, baseURL: nil)
        let script = """
            [...document.querySelectorAll('SELECTOR')].map(e => {
              const s = getComputedStyle(e); return parseFloat(s.lineHeight) / parseFloat(s.fontSize)
            })
            """
        let deadline = ContinuousClock.now + .seconds(20)
        while try await view.evaluateJavaScript("document.readyState + document.querySelectorAll('p').length") as? String != "complete1",
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let ratios = try #require(
            try await view.evaluateJavaScript(script.replacingOccurrences(of: "SELECTOR", with: "h1, h2, h3, h4, h5, h6")) as? [Double]
        )
        #expect(ratios.count == 14)
        #expect(ratios.allSatisfy { $0 > 1.1 && $0 < 1.3 }, "\(ratios)")
        // The text itself follows the setting.
        let text = try #require(try await view.evaluateJavaScript(script.replacingOccurrences(of: "SELECTOR", with: "p")) as? [Double])
        #expect(abs((text.first ?? 0) - (1.4 + lineSpacing / 20)) < 0.02)
    }
}
#endif
