import Foundation
import SwiftSoup

/// Says in markup what a page said with its style sheet, which the reader
/// does not have: that a bold line is a heading, that a line under a photo
/// is its credit, that a number belongs to the note beside it.
extension RenderedArticleExtractor {
    static func settleShapes(_ article: Element) throws {
        try settleHeadings(article)
        try settleCredits(article)
        try settleFootnotes(article)
        try joinLabels(article)
        try promoteBoldLines(article)
        try removeEmpty(article)
    }

    /// Bullets, links and rules with nothing left to show.
    private static func removeEmpty(_ article: Element) throws {
        for link in try article.select("a[href]").array()
        where try cleanText(link.text()).isEmpty && link.select("img, video, picture").isEmpty() && !link.select("svg").isEmpty() {
            try link.remove()
        }
        for emptied in ["li", "ul, ol, table"] {
            for element in try article.select(emptied).array()
            where try cleanText(element.text()).isEmpty
                && element.children().array().allSatisfy { try $0.find("img, video, audio, svg, li, math").isEmpty() } {
                try element.remove()
            }
        }
        while let last = article.children().last(), last.tagName() == "hr" {
            try last.remove()
        }
    }

    private static func settleHeadings(_ article: Element) throws {
        for heading in try article.select("h1, h2, h3, h4, h5, h6").array()
        where try cleanText(heading.text()).isEmpty && !heading.select("img").isEmpty() {
            try heading.tagName("figure")
        }
        for label in try article.find("div, p").array() {
            let text = cleanText(try label.text())
            guard (2...80).contains(text.count), try label.find("div, p, img").count <= 1,
                  try label.select("h1, h2, h3, h4, h5, h6").isEmpty() else { continue }
            let isHeading = try label.className().lowercased().split(whereSeparator: \.isWhitespace).contains {
                $0.hasSuffix("heading") && !$0.hasSuffix("subheading")
            }
            let names = "^(in this (recipe|article|story|post|guide)|table of contents|contents|on this page)$"
            let isContents = text.range(of: names, options: [.regularExpression, .caseInsensitive]) != nil
            guard isHeading || isContents,
                  !label.hasAncestor(matching: ["li", "table", "figure", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6"])
            else { continue }
            if text.hasSuffix(":") {
                // It leads into a list rather than starting a section.
                try label.tagName("p").html("")
                try label.appendElement("strong").text(text)
            } else {
                try label.tagName("h3").text(text)
            }
        }
    }

    /// Puts the credit beside a photo into the photo's caption.
    private static func settleCredits(_ article: Element) throws {
        for figure in try article.select("figure").array() where try figure.select("img").count == 1 {
            let caption = try figure.select("figcaption").first()
            for credit in try figure.select("span, div, p").array()
            where !credit.hasAncestor(matching: ["figcaption"]) && credit.parent() != nil {
                let text = cleanText(credit.ownText())
                guard !text.isEmpty, text.count <= 100, try credit.select("img, figcaption, a").isEmpty() else { continue }
                if let caption {
                    if try !caption.text().contains(text) {
                        try caption.appendText(" ")
                        try caption.appendElement("span").addClass("stower-credit").text(text)
                    }
                    try credit.remove()
                } else if try cleanText(figure.text()) == text {
                    try credit.tagName("figcaption")
                }
            }
        }
    }

    private static func settleFootnotes(_ article: Element) throws {
        for note in try article.select("[class*=footnote]").array() {
            let children = note.children().array()
            guard children.count == 2, let text = try children[1].select("p").first() else { continue }
            let number = cleanText(try children[0].text())
            guard number.range(of: "^\\[?\\d{1,3}[\\].]?$", options: .regularExpression) != nil else { continue }
            try text.prependText(" ")
            try text.prependChild(children[0])
        }
    }

    /// "Prep Time:" and "10 mins" stood side by side on the page.
    private static func joinLabels(_ article: Element) throws {
        for pair in try article.find("div").array() {
            let children = try pair.children().array().filter { try !$0.text().isEmpty || !$0.find("img").isEmpty() }
            guard children.count == 2, cleanText(pair.ownText()).isEmpty,
                  children.allSatisfy({ ["div", "span", "p"].contains($0.tagName().lowercased()) && $0.children().isEmpty() })
            else { continue }
            let label = cleanText(try children[0].text())
            let value = cleanText(try children[1].text())
            guard label.hasSuffix(":"), label.count <= 40, !value.isEmpty, value.count <= 40 else { continue }
            try pair.tagName("p")
            try children[0].tagName("strong")
            try children[0].after(" ")
            try children[1].tagName("span").removeAttr("data-block-index")
        }
    }

    /// Bold lines standing alone between paragraphs are how many writers
    /// title their sections. One may be anything; two or more are a habit.
    private static func promoteBoldLines(_ article: Element) throws {
        let lines = try article.select("p").array().filter { line in
            let text = cleanText(try line.text())
            guard (2...80).contains(text.count), text.contains(where: \.isLetter),
                  let ending = text.last, !".,;:!…\"”".contains(ending),
                  try line.select("img, a, br").isEmpty(),
                  try !line.hasClass("stower-caption") && !line.select("strong, b").isEmpty(),
                  !line.hasAncestor(matching: ["li", "table", "figure", "blockquote", "dl"])
            else { return false }
            let bold = try line.select("strong, b").array().filter { !$0.hasAncestor(matching: ["strong", "b"]) }
            guard cleanText(try bold.map { try $0.text() }.joined(separator: " ")) == text else { return false }
            return try followingBlock(line).map { try !isBoldLine($0) } ?? false
        }
        guard lines.count >= 2 else { return }
        let level = try article.select("h2, h3").isEmpty() ? "h2" : "h3"
        for line in lines {
            let text = cleanText(try line.text())
            try line.tagName(level)
            try line.text(text)
        }
    }

    private static func followingBlock(_ element: Element) throws -> Element? {
        var next = try element.nextElementSibling()
        while let block = next, try cleanText(block.text()).isEmpty, try block.find("img, video").isEmpty() {
            next = try block.nextElementSibling()
        }
        return next
    }

    private static func isBoldLine(_ element: Element) throws -> Bool {
        let text = cleanText(try element.text())
        return try !text.isEmpty && cleanText(element.select("strong, b").first()?.text() ?? "") == text
    }

    /// Keeps links to a part of the article inside the article. Resolved
    /// against the page's address they left the app for the website, so a
    /// footnote opened a browser.
    static func settleInternalLinks(_ article: Element, sourceURL: URL) throws {
        let page = address(sourceURL)
        var parts = try ArticleParts(article)
        try removeStaleContents(article, page: page, parts: &parts)
        for link in try article.select("a[href*=#]").array() {
            guard let url = URL(string: try link.attr("href")), let fragment = url.fragment(percentEncoded: false),
                  !fragment.isEmpty, address(url) == page,
                  parts.contains(fragment) else { continue }
            try link.attr("href", "#" + (url.fragment ?? fragment))
            try link.removeAttr("target")
            try link.removeAttr("rel")
        }
    }

    /// Takes out of a table of contents the parts that are not in the
    /// article, as long as the list leads to some that are.
    private static func removeStaleContents(_ article: Element, page: String, parts: inout ArticleParts) throws {
        func target(_ item: Element) throws -> String? {
            let links = item.children().array().filter { $0.tagName() == "a" }
            guard links.count == 1, let link = links.first, cleanText(item.ownText()).isEmpty,
                  let url = URL(string: try link.attr("href")), address(url) == page,
                  let fragment = url.fragment(percentEncoded: false), !fragment.isEmpty else { return nil }
            return fragment
        }
        for list in try article.select("ul, ol").array()
        where !list.hasAncestor(matching: ["li"]) {
            let items = try list.select("li").array().compactMap { item in try target(item).map { (item, $0) } }
            guard items.contains(where: { parts.contains($0.1) }) else { continue }
            for (item, fragment) in items.reversed()
            where try !parts.contains(fragment) && item.find("li").count == 1 {
                let parent = item.parent()
                try parts.remove(item)
                if let parent, parent !== list, parent.children().isEmpty() {
                    try parts.remove(parent)
                }
            }
        }
    }

    private static func address(_ url: URL) -> String {
        [url.host() ?? "", url.path(), url.query() ?? ""].joined(separator: "\n")
    }
}

/// The parts of an article that a link can lead to.
///
/// SwiftSoup reads the whole article again to find an id after any change to
/// it, even to an attribute. Changing links one by one while looking up where
/// each leads read a long guide thousands of times over.
private struct ArticleParts {
    /// How many elements have each id. Compared byte for byte, as a browser
    /// does: two strings can be equal in Swift and be written differently.
    private var counts: [[UInt8]: Int]

    init(_ article: Element) throws {
        counts = Dictionary(try Self.ids(in: article).map { ($0, 1) }, uniquingKeysWith: +)
    }

    func contains(_ fragment: String) -> Bool {
        let id = Array(fragment.trimmingCharacters(in: Self.space).utf8)
        return !id.isEmpty && counts[id, default: 0] > 0
    }

    /// Takes `element` out of the article, and with it every part inside it.
    mutating func remove(_ element: Element) throws {
        for id in try Self.ids(in: element) {
            counts[id, default: 0] -= 1
        }
        try element.remove()
    }

    private static let space = CharacterSet(charactersIn: " \t\n\u{0B}\u{0C}\r")

    private static func ids(in element: Element) throws -> [[UInt8]] {
        try element.find("[id]").array().map { Array(try $0.attr("id").utf8) }
    }
}
