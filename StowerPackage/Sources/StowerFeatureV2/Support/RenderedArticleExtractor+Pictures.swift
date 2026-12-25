import Foundation
import SwiftSoup

/// Keeps the photos and diagrams that are lost with what surrounds them:
/// the ones Readability takes for furniture, and the lead photo in the
/// block above an article that holds its title and byline.
extension RenderedArticleExtractor {
    private static let textBlocks = "p, ul, ol, dl, blockquote, pre, table"

    /// Reinserts the figures of `document` that `article` lost, each above
    /// the block that follows it.
    ///
    /// A figure comes back when it stands between two blocks that are in
    /// the article, or is the first between the title and the article.
    static func restoreFigures(in article: Element, from document: Document) throws {
        let kept = try article.select(textBlocks).array()
        var places = [String: [Int]]()
        for (index, block) in kept.enumerated() {
            if let key = try textKey(block) { places[key, default: []].append(index) }
        }
        let present = Dictionary(
            try article.select("img").array().map { (mediaIdentity(try $0.attr("abs:src")), $0) }
        ) { first, _ in first }

        var pending = [Element]()
        var isBelowTitle = false
        var cursor = 0
        for element in try document.select("h1, figure, \(textBlocks)").array()
        where !element.hasAncestor(matching: ["figure"]) {
            if element.tagName() == "h1" {
                isBelowTitle = true
                pending = []
                continue
            }
            if element.tagName() == "figure" {
                if let image = try element.select("img[src]").array().compactMap({ present[mediaIdentity(try $0.attr("abs:src"))] }).first {
                    if cursor > 0 { try insert(pending, above: image, in: article) }
                    pending = []
                } else if try isPartOfArticle(element, page: document.location()) {
                    pending.append(element)
                }
                continue
            }
            guard let key = try textKey(element) else { continue }
            if let index = places[key]?.first(where: { $0 >= cursor }) {
                let figures = cursor > 0 ? pending : isBelowTitle ? Array(pending.prefix(1)) : []
                try insert(figures, above: kept[index], in: article)
                pending = []
                cursor = index + 1
            } else if cursor > 0, key.count > 40 {
                // Something else on the page, and its pictures with it.
                pending = []
            }
        }
    }

    private static func insert(_ figures: [Element], above block: Element, in article: Element) throws {
        for figure in figures {
            guard let copy = figure.copy() as? Element else { continue }
            try keepOneSize(copy)
            try outermostBlock(block, in: article).before(copy)
        }
    }

    /// Moves the lead photo out of a block that is about to be removed.
    static func keepLeadPhoto(of block: Element) throws {
        for picture in try block.select("figure, picture, img").array() {
            guard let image = picture.tagName() == "img" ? picture : try picture.select("img[src]").first(),
                  couldBeHero(image), try isPhoto(image), try !isPortrait(image, in: block), !isHidden(picture) else { continue }
            guard picture.tagName() != "figure" else {
                try block.before(picture)
                return
            }
            let figure = Element(try Tag.valueOf("figure"), block.getBaseUri())
            let caption = try block.select("figcaption, [class*=caption]").first()?.text() ?? ""
            try block.before(figure)
            try figure.appendChild(picture)
            if !caption.isEmpty, caption.count <= 300 {
                try figure.appendElement("figcaption").text(caption)
            }
            return
        }
    }

    /// WordPress calls the lead photo a thumbnail, whatever its size, and a
    /// thumbnail is about to be removed.
    static func keepLargeThumbnails(_ article: Element, sourceURL: URL) throws {
        for element in try article.select("[class*=thumbnail]").array() {
            let images = element.tagName() == "img" ? [element] : try element.select("img").array()
            guard images.count == 1, let image = images.first, Int(try image.attr("width")) ?? 0 >= 600 else { continue }
            var link: Element? = image
            while let node = link, node.tagName() != "a" {
                link = node.parent()
            }
            if let link, try leadsToStory(link, on: sourceURL) { continue }
            try element.removeAttr("class")
        }
    }

    static func isPhoto(_ image: Element) throws -> Bool {
        let source = try image.attr("abs:src").lowercased()
        if DrawnFigures.isDrawn(source) {
            return true
        }
        guard source.hasPrefix("http"), URL(string: source)?.pathExtension != "svg" else { return false }
        let words = try [image.className(), image.parent()?.className() ?? "", image.attr("alt")].joined(separator: " ").lowercased()
        return !isLikelyAvatarImage(combined: words, width: Int(try image.attr("width")), height: Int(try image.attr("height")))
            && !words.contains("logo")
    }

    /// Whether a picture in the block above an article belongs to its byline.
    private static func isPortrait(_ image: Element, in block: Element) throws -> Bool {
        var current = image.parent()
        while let node = current, node !== block {
            let names = "\(try node.className()) \(node.id())".lowercased()
            if ["author", "avatar", "byline", "bio-"].contains(where: names.contains) {
                return true
            }
            current = node.parent()
        }
        return false
    }

    private static func isPartOfArticle(_ figure: Element, page: String) throws -> Bool {
        let images = try figure.select("img[src]").array()
        guard !images.isEmpty, !isHidden(figure), !figure.hasAncestor(matching: ["nav", "footer", "form"]),
              try images.contains(where: { try couldBeHero($0) && isPhoto($0) }) else { return false }
        // The picture of another story leads to it. One that opens larger
        // leads to an image.
        guard let address = URL(string: page) else { return true }
        return try !figure.select("a[href]").array().contains { try !$0.select("img").isEmpty() && leadsToStory($0, on: address) }
    }

    /// Whether the link around a picture goes to another page, and not to
    /// the picture itself at its full size.
    static func leadsToStory(_ link: Element, on page: URL) throws -> Bool {
        let isImage = ["jpg", "jpeg", "png", "webp", "gif", "avif"]
            .contains(URL(string: try link.attr("abs:href"))?.pathExtension.lowercased() ?? "")
        return try !isImage && leadsElsewhere(link, on: page)
    }

    /// A page can hold a picture twice, for wide and for narrow screens, and
    /// hide one of them with its own styles.
    private static func keepOneSize(_ figure: Element) throws {
        let images = try figure.select("img[src]").array()
        let narrow = try images.filter { try $0.attr("src").lowercased().contains("-mobile") }
        guard !narrow.isEmpty, narrow.count < images.count else { return }
        for image in narrow {
            try image.remove()
        }
    }

    private static func isHidden(_ element: Element) -> Bool {
        var current: Element? = element
        while let node = current {
            if node.hasAttr("hidden") || node.hasAttr("data-stower-hidden") {
                return true
            }
            current = node.parent()
        }
        return false
    }

    private static func textKey(_ element: Element) throws -> String? {
        let text = String(normalizedText(try element.text()).prefix(160))
        return text.isEmpty ? nil : text
    }

    private static func outermostBlock(_ element: Element, in article: Element) -> Element {
        var result = element
        var current = element.parent()
        while let node = current, node !== article {
            if ["ul", "ol", "dl", "blockquote", "table", "figure"].contains(node.tagName()) { result = node }
            current = node.parent()
        }
        return result
    }
}
