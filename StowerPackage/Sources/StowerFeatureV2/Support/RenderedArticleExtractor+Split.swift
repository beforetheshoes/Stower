import Foundation
import SwiftSoup

extension RenderedArticleExtractor {
    /// The part of the page that holds the whole article, when `readable` is
    /// only one of the boxes the page sets it in.
    ///
    /// Ars Technica closes the box around its text for a wide photo and
    /// opens another of the same name below it. Readability returned the
    /// second, and the article was saved without its opening.
    static func whole(of readable: Element, in document: Document) throws -> Element? {
        guard let box = try originalBox(of: readable, in: document) else { return nil }
        let name = try box.className()
        guard !name.isEmpty else { return nil }
        let article = ancestor(of: box, tagged: "article")
        let others = try document.select(box.tagName()).array().filter { other in
            try other !== box && other.className() == name
                && !isAttached(other, to: box) && !isAttached(box, to: other)
                && ancestor(of: other, tagged: "article") === article
                && !isBesideArticle(other)
                && proseLength(other) >= 240
        }
        guard !others.isEmpty else { return nil }
        var whole = box
        while let parent = whole.parent(), !others.allSatisfy({ isAttached($0, to: whole) }) {
            whole = parent
        }
        // A second headline is a second article.
        return try whole.select("h1").count <= 1 ? whole : nil
    }

    /// `readable` with the sections above it on the page.
    ///
    /// A long story is often a row of sections of very different lengths.
    /// Readability returned the longest, and the article was saved without
    /// the paragraph that opens it.
    static func opened(_ readable: Element, in document: Document) throws -> Element? {
        guard let box = try originalBox(of: readable, in: document) else { return nil }
        var section: Element? = box
        while let current = section, current.tagName() != "section" {
            section = current.parent()
        }
        guard let section, let parent = section.parent(), try !document.select("h1").isEmpty(),
              try section.select("h1").isEmpty(), try parent.select("h1").count <= 1 else { return nil }
        let readableText = normalizedText(try readable.text())
        let above = try parent.children().array().prefix { $0 !== section }.filter { other in
            guard other.tagName() == "section", try !isBesideArticle(other) else { return false }
            let paragraphs = try other.select("p").array().map { normalizedText(try $0.text()) }.filter { $0.count >= 80 }
            // Readability may have kept it.
            return !paragraphs.isEmpty && !paragraphs.contains(where: readableText.contains)
        }
        guard !above.isEmpty else { return nil }
        for other in above.reversed() {
            if let copy = other.copy() as? Element { try readable.prependChild(copy) }
        }
        return readable
    }

    /// The smallest part of the page with every long paragraph of `readable`.
    private static func originalBox(of readable: Element, in document: Document) throws -> Element? {
        let texts = Set(try readable.select("p").array().map { normalizedText(try $0.text()) }.filter { $0.count >= 80 })
        guard !texts.isEmpty else { return nil }
        let paragraphs = try document.select("p").array().filter { texts.contains(normalizedText(try $0.text())) }
        var box = paragraphs.first?.parent()
        while let current = box, !paragraphs.allSatisfy({ isAttached($0, to: current) }) {
            box = current.parent()
        }
        return box
    }

    private static func ancestor(of element: Element, tagged tag: String) -> Element? {
        var current = element.parent()
        while let node = current, node.tagName().lowercased() != tag {
            current = node.parent()
        }
        return current
    }

    private static func isBesideArticle(_ element: Element) throws -> Bool {
        var current: Element? = element
        while let node = current, node.tagName().lowercased() != "body" {
            let names = "\(try node.className()) \(node.id())".lowercased()
            if names.contains("comment") || ["aside", "footer", "nav"].contains(node.tagName().lowercased()) {
                return true
            }
            current = node.parent()
        }
        return false
    }
}
