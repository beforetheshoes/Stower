import Foundation
import SwiftSoup

/// Keeps links to a part of an article inside the article, in the copy that
/// is made of blocks. Blocks have no ids, so a footnote tapped while the page
/// was still being saved opened the website.
///
/// Works like the links inside a book (`EPUBInternalLinks`): each part that a
/// link leads to is marked before the article is parsed, and the mark says
/// afterwards which block the part became.
struct ArticleInternalLinks {
    private let page: String
    private var keysByPart = [String: Int]()
    private var blockByKey = [Int: Int]()
    private var markedBlocks = [ReaderBlock]()

    /// Marks the parts of `article` that its own links lead to.
    init(marking article: Element, sourceURL: URL) throws {
        page = Self.address(sourceURL)
        for link in try article.select("a[href*=#]").array() {
            guard let part = part(try link.attr("abs:href")), keysByPart[part] == nil else { continue }
            keysByPart[part] = keysByPart.count
        }
        guard !keysByPart.isEmpty else { return }
        for element in try article.select("[id], a[name]").array() {
            for name in Set([try element.attr("id"), try element.attr("name")]) {
                guard let key = keysByPart[name], let text = Self.text(at: element) else { continue }
                text.text(EPUBInternalLinks.sentinel(key) + text.getWholeText())
            }
        }
    }

    /// Takes the marks out of the parsed article again.
    mutating func removeMarks(from blocks: [ReaderBlock]) -> [ReaderBlock] {
        guard !keysByPart.isEmpty else { return blocks }
        (markedBlocks, blockByKey) = EPUBInternalLinks.extractAnchors(from: blocks)
        return markedBlocks
    }

    /// Points links at the blocks that their parts became. `blocks` are the
    /// parsed ones, less any that were left out since. A link to a part that
    /// is not in the article keeps its address.
    func resolve(in blocks: [ReaderBlock]) -> [ReaderBlock] {
        guard !blockByKey.isEmpty, !blocks.isEmpty else { return blocks }
        // Where each parsed block is now, or the one after it if it is gone.
        var positions = [Int]()
        var next = 0
        for block in markedBlocks {
            positions.append(min(next, blocks.count - 1))
            if next < blocks.count, blocks[next] == block { next += 1 }
        }
        return blocks.map { block in
            EPUBInternalLinks.mapInlines(of: block) { inline in
                guard case let .link(label, url) = inline, let part = part(url),
                      let index = keysByPart[part].flatMap({ blockByKey[$0] }) else { return inline }
                return .link(label: label, url: EPUBInternalLinks.fragmentURL(blockIndex: positions[index]))
            }
        }
    }

    /// The part of this article that `link` leads to.
    private func part(_ link: String) -> String? {
        guard link.contains("#"), let url = URL(string: link), Self.address(url) == page,
              let part = url.fragment(percentEncoded: false), !part.isEmpty else { return nil }
        return part
    }

    /// The page an address leads to, whatever the part of it.
    static func address(_ url: URL) -> String {
        [url.host() ?? "", url.path(), url.query() ?? ""].joined(separator: "\n")
    }

    private static let inline: Set<String> = ["a", "span", "sup", "sub", "em", "i", "strong", "b", "small", "cite"]
    private static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let textBlocks = headings.union(["p", "li", "dt", "dd", "blockquote", "pre"])

    /// The words that carry the mark for `element`: the first ones of the
    /// block it is in. Words in a link are passed over, because the parser
    /// tells a permalink from other links by its words.
    private static func text(at element: Element) -> TextNode? {
        var block = element
        while inline.contains(block.tagName().lowercased()) {
            guard let parent = block.parent() else { return nil }
            block = parent
        }
        let tag = block.tagName().lowercased()
        guard block === element || textBlocks.contains(tag) else { return nil }
        return firstText(in: block, skipping: ["a", "figure"])
            ?? (headings.contains(tag) ? firstText(in: block, skipping: []) : nil)
    }

    private static func firstText(in element: Element, skipping skipped: Set<String>) -> TextNode? {
        for node in element.getChildNodes() {
            if let text = node as? TextNode {
                if !text.isBlank() {
                    return text
                }
            } else if let child = node as? Element, !skipped.contains(child.tagName().lowercased()),
                      let text = firstText(in: child, skipping: skipped) {
                return text
            }
        }
        return nil
    }
}
