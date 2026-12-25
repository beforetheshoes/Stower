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
