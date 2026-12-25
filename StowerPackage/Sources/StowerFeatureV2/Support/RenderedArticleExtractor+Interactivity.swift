import Foundation
import StowerData
import SwiftSoup

/// Decides whether an article opens as the page its site made, because
/// Reader View would lose what the article is about.
extension RenderedArticleExtractor {
    /// Whether the page contains content the structured reader genuinely
    /// cannot represent, in which case the article is stored as `.webView` and
    /// opens as the raw archived page.
    ///
    /// This is a heavy call: `.webView` articles get no reader typography, no
    /// theme, and are laid out at the width they were captured at — so on a
    /// phone they arrive as a shrunken desktop page with all the site's own
    /// chrome. It must therefore be reserved for pages that would be
    /// *destroyed* by structured rendering, not merely pages that contain some
    /// embedded media.
    ///
    /// `iframe`, `video` and `audio` used to force `.webView`, which was much
    /// too broad — an ordinary essay with two embedded videos is still an
    /// ordinary essay, and practically every modern article carries an iframe
    /// somewhere. The structured reader already renders `.video` and `.embed`
    /// blocks natively, so those are representable and no longer count.
    ///
    /// Nor does a long article with a chart in it: its words are what was
    /// saved, and the page as it was is still one tap away.
    ///
    /// Only what is in the article counts. Ads are drawn on canvases too, and
    /// menus and loading signs are animated.
    static func isInteractive(_ document: Document, prose: [String]) throws -> Bool {
        if prose.count >= 12, prose.reduce(0, { $0 + $1.count }) >= 3000 {
            return false
        }
        // A library is often loaded far from the chart it draws.
        for script in try document.select("script[src]").array() where names(try script.attr("src"), libraryFile) {
            return true
        }
        let article = try container(of: prose, in: document)
        for element in try article.select(drawingSelector).array() where try !isAdOrLoadingSign(element) {
            return true
        }
        for script in try article.select("script").array() where try !isAdOrLoadingSign(script) {
            if names(script.data(), libraryCall) || names(script.data(), libraryImport) {
                return true
            }
        }
        return false
    }

    /// Asks the same of a page that was saved earlier.
    @concurrent
    static func isInteractive(savedPage html: String, document: ReaderDocument) async throws -> Bool {
        let prose = document.blocks.compactMap { block in
            guard case .paragraph(let inlines) = block else { return nil as String? }
            let text = inlineText(inlines)
            return text.count >= 120 ? text : nil
        }
        return try isInteractive(SwiftSoup.parse(html), prose: prose)
    }

    /// The part of the page that holds the article: the innermost article or
    /// main element with most of its paragraphs, or else all of the page.
    private static func container(of prose: [String], in document: Document) throws -> Element {
        let wanted = Set(prose.map(opening))
        let paragraphs = try document.select("p").array().filter { try wanted.contains(opening($0.text())) }
        guard let first = paragraphs.first else { return document }
        return first.parents().array().first { parent in
            let isArticle = ["article", "main"].contains(parent.tagName().lowercased())
                || ["article", "main"].contains((try? parent.attr("role")) ?? "")
            guard isArticle else { return false }
            return paragraphs.count { $0.parents().array().contains { $0 === parent } } * 2 > paragraphs.count
        } ?? document
    }

    /// Enough of a paragraph to know it by, whatever was cleaned up in it.
    private static func opening(_ text: String) -> String {
        String(text.lowercased().filter(\.isLetter).prefix(60))
    }

    private static func isAdOrLoadingSign(_ element: Element) throws -> Bool {
        try ([element] + element.parents().array()).contains { box in
            guard !["html", "body", "article", "main"].contains(box.tagName().lowercased()) else { return false }
            return names("\(box.id()) \(try box.className())", adOrLoadingSign)
        }
    }

    private static func names(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let adOrLoadingSign =
        "(?<![a-z])(ads?|advert|advertisement|adslot|adunit|sponsor|sponsored|spinner|loader|loading)(?![a-z])"

    /// Canvas and model-viewer have no structured equivalent at all. A
    /// scripted or animated SVG is a chart or a simulation, as opposed to
    /// the icons every site ships.
    private static let drawingSelector = [
        "canvas", "model-viewer",
        "svg [onclick]", "svg script", "svg animate", "svg animateTransform",
        "svg animateMotion", "svg set", "svg[role=application]",
    ].joined(separator: ",")

    /// Data-visualisation toolkits, by the name of the file or folder they
    /// come in: a script about Las Vegas is not Vega.
    private static let libraryFile = """
        (?<![a-z0-9])(d3\\.js|d3\\.min\\.js|d3/|three\\.js|three\\.min\\.js|chart\\.js|chartjs|highcharts|plotly|vega\
        |observablehq|webgl)(?![a-z])
        """
    /// The same, in the imports of a script that is set in the article.
    private static let libraryImport = "(from|import)\\s*\\(?\\s*[\"'][^\"']*" + libraryFile
    /// Calls that draw something. A list of names is not one.
    private static let libraryCall = """
        \\bnew Chart\\(|\\bHighcharts\\.\\w*chart\\(|\\bPlotly\\.(newPlot|react|plot)\\(|\\bvegaEmbed\\(\
        |\\bd3\\.select(All)?\\(|\\bTHREE\\.WebGLRenderer\\(
        """
}
