import Foundation
import SwiftSoup

/// Puts back what Readability takes out of an article along with the page's
/// furniture. It judges elements by their class names and length, so a short
/// heading in a wrapper of its own goes the way of a menu, and the class
/// names that say what is a caption are gone from its answer.
extension RenderedArticleExtractor {
    private static let headings: Set<String> = ["h2", "h3", "h4", "h5", "h6"]
    private static let blocks: Set<String> = [
        "p", "ul", "ol", "dl", "blockquote", "pre", "table", "figure", "img", "div",
    ]
    /// Longest text that can sit between a heading and the first block of its
    /// section without being taken for the heading's own content.
    private static let asideLength = 40

    /// Reinserts the headings of `document` that `article` lost, each above
    /// the block it introduced.
    ///
    /// A heading only comes back when what follows it is in the article:
    /// "Most popular" is followed by a list that is not. A notice or picture
    /// that was left out in between makes no difference.
    static func restoreHeadings(in article: Element, from document: Document) throws {
        let kept = try article.select(blocks.sorted().joined(separator: ",")).array()
        var keys = [String]()
        var places = [String: [Int]]()
        for (index, block) in kept.enumerated() {
            let key = try blockKey(block) ?? ""
            keys.append(key)
            if !key.isEmpty { places[key, default: []].append(index) }
        }
        var present = [String: Int]()
        for heading in try article.select("h1,h2,h3,h4,h5,h6").array() {
            present[comparableHeadingText(try heading.text()), default: 0] += 1
        }

        var pending = [Element]()
        var cursor = 0
        for element in try document.select((headings.sorted() + blocks.sorted()).joined(separator: ",")).array() {
            let tag = element.tagName().lowercased()
            if headings.contains(tag) {
                let text = comparableHeadingText(try element.text())
                if let count = present[text], count > 0 {
                    // Already there; what came before it has no section left.
                    present[text] = count - 1
                    pending = []
                } else if !text.isEmpty, text.count <= 200, try !isFurniture(element) {
                    pending.append(element)
                }
                continue
            }
            guard let key = try blockKey(element) else { continue }
            if let index = places[key]?.first(where: { $0 >= cursor }) {
                // Whatever stands above the first block is the page's own
                // header, which the reader draws itself.
                if index > 0, cursor > 0 {
                    for heading in pending where try introduces(heading, element) {
                        let restored = Element(try Tag.valueOf(heading.tagName()), article.getBaseUri())
                        try restored.text(try heading.text())
                        try outermost(kept[index], in: article).before(restored)
                    }
                }
                pending = []
                cursor = index + 1
            } else if ["p", "ul", "ol", "dl", "blockquote", "pre"].contains(tag), key.count > asideLength {
                pending = []
            }
        }
    }

    /// Marks the paragraphs of `article` that `document` calls captions.
    static func markCaptions(in article: Element, from document: Document) throws {
        let texts = try document.select("[class*=caption], [class*=caption] p, [class*=credit]").array().compactMap { element -> String? in
            let text = normalizedText(try element.text())
            return text.isEmpty || text.count > 600 ? nil : text
        }
        guard !texts.isEmpty else { return }
        let captions = Set(texts)
        for element in try article.select("p, div, span, b").array()
        where !element.hasAncestor(matching: ["figcaption"]) {
            guard captions.contains(normalizedText(try element.text())),
                  try element.select("img, video, picture, p, div").count <= (["p", "div"].contains(element.tagName()) ? 1 : 0),
                  try followsMedia(element)
            else { continue }
            if element.hasAncestor(matching: ["figure"]) {
                if try enclosingFigure(element)?.select("figcaption").isEmpty() == true {
                    try element.tagName("figcaption")
                }
            } else {
                try element.tagName("p").addClass("stower-caption")
            }
        }
    }

    private static let screenReaderOnly =
        ".sr-only, .visuallyhidden, [class*=screen-reader], [class*=visually-hidden]"

    /// Drops the words publishers add to a link for screen readers.
    static func removeScreenReaderText(_ article: Element) throws {
        try article.select(screenReaderOnly).remove()
        let links = try article.select("a, a *").array()
        let linkText = links.flatMap { $0.textNodes() }
        for node in linkText {
            let text = node.getWholeText()
            let trimmed = text.replacingOccurrences(
                of: "\\s*\\(opens?\\s+(in\\s+)?(a\\s+)?new\\s+(tab|window)\\)",
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            if trimmed != text {
                node.text(trimmed)
            }
        }
    }

    /// Whether the heading and the block are in the same part of the page:
    /// the smallest element holding more than the heading also holds `block`.
    private static func introduces(_ heading: Element, _ block: Element) throws -> Bool {
        let length = try heading.text().count + asideLength
        var container = heading.parent()
        while let node = container, try node.text().count <= length, try node.select("img").isEmpty() {
            container = node.parent()
        }
        var ancestor = block.parent()
        while let node = ancestor {
            if node === container {
                return true
            }
            ancestor = node.parent()
        }
        return false
    }

    /// Identifies a block by the start of its text, or by its picture.
    private static func blockKey(_ element: Element) throws -> String? {
        let tag = element.tagName().lowercased()
        // Only a `div` standing in for a paragraph is a block of its own.
        if tag == "div", element.children().array().contains(where: {
            let child = $0.tagName().lowercased()
            return blocks.contains(child) || headings.contains(child) || ["section", "article", "h1"].contains(child)
        }) {
            return nil
        }
        let text = String(normalizedText(try element.text()).prefix(160))
        if !text.isEmpty {
            return text
        }
        let image = tag == "img" ? element : try element.select("img").first()
        let source = try image?.attr("abs:src") ?? ""
        return source.isEmpty ? nil : mediaIdentity(source)
    }

    private static func isFurniture(_ element: Element) throws -> Bool {
        var current: Element? = element
        while let node = current {
            if ["nav", "aside", "footer", "header", "figure", "form"].contains(node.tagName().lowercased())
                || node.hasAttr("hidden") || node.hasAttr("data-stower-hidden") {
                return true
            }
            current = node.parent()
        }
        return false
    }

    /// The figure, list or quotation a block is part of, so that a heading
    /// is never put inside one.
    private static func outermost(_ element: Element, in article: Element) throws -> Element {
        var result = element
        var current = element.parent()
        while let node = current, node !== article {
            if blocks.contains(node.tagName().lowercased()), node.tagName().lowercased() != "div" { result = node }
            current = node.parent()
        }
        return result
    }

    private static func enclosingFigure(_ element: Element) -> Element? {
        var current = element.parent()
        while let node = current, node.tagName().lowercased() != "figure" {
            current = node.parent()
        }
        return current
    }

    private static let media = ["img", "video", "picture", "iframe"]

    /// Whether a picture or video comes directly before the element.
    private static func followsMedia(_ element: Element) throws -> Bool {
        var current = element
        for _ in 0..<4 {
            var sibling = try current.previousElementSibling()
            while let empty = sibling, try empty.text().isEmpty, !media.contains(empty.tagName()),
                  try empty.select(media.joined(separator: ", ")).isEmpty() {
                sibling = try empty.previousElementSibling()
            }
            if let previous = sibling {
                return try previous.hasClass("stower-caption") || !previous.select(".stower-caption").isEmpty()
                    || media.contains(previous.tagName().lowercased())
                    || !previous.select(media.joined(separator: ", ")).isEmpty()
                    && previous.text().trimmingCharacters(in: .whitespaces).isEmpty
            }
            guard let parent = current.parent() else { return false }
            current = parent
        }
        return false
    }
}
