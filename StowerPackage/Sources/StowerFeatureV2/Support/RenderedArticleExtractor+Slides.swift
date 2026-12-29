import Foundation
import SwiftSoup

/// Takes pictures out of the controls a page keeps them in: buttons that open
/// them larger, and slideshows that hide every slide but one. Controls and
/// hidden parts are removed from an article, and the pictures went with them.
extension RenderedArticleExtractor {
    /// Where the capture notes a picture that a button shows at full size.
    static let largeAttribute = "data-stower-large"

    /// Where the capture records the caption that a slideshow gives a picture
    /// when it is that picture's turn. On the slideshow itself, the one
    /// caption that stays the same for all of them.
    static let slideCaptionAttribute = "data-stower-caption"

    /// The most text a slide has. A hidden dialog can have pictures too.
    static let longestSlideText = 300

    static func releasePictures(in root: Element) throws {
        try releaseFromButtons(root)
        try showSlides(root)
        for show in try root.select(slideshowSelector).array() where isAttached(show, to: root) {
            try settleSlideshow(show)
        }
    }

    // MARK: - Buttons

    private static let opensLarger = "\\b(enlarge|expand|zoom(able)?|full[ -]?screen|full[ -]?size|larger|lightbox)\\b"

    private static func releaseFromButtons(_ root: Element) throws {
        for button in try root.select("button").array() {
            let pictures = try outermostPictures(in: button)
            guard try pictures.contains(where: { try photo(in: $0) != nil }) else { continue }
            let label = try unpicturedText(of: button)
            guard label.isEmpty || matches(label, opensLarger) else { continue }
            let words = try "\(label) \(button.attr("aria-label")) \(button.attr("title")) \(button.className())"
            guard !matches(words, "\\b(play|watch|video)\\b") else { continue }
            let isLarge = try matches(words, opensLarger) || button.select("img").array().contains {
                try $0.hasAttr(largeAttribute) || Int($0.attr("width")) ?? 0 >= 200
            }
            guard isLarge else { continue }
            for picture in pictures {
                try button.before(picture)
            }
            try button.remove()
        }
    }

    // MARK: - Slides

    private static let slideshowNames = ["carousel", "slider", "slideshow", "swiper", "splide", "slick", "flickity", "glide", "embla"]

    private static let slideshowSelector = (["[aria-roledescription=carousel]"] + slideshowNames.map { "[class*=\($0)]" })
        .joined(separator: ",")

    private static let hidingAttributes = ["aria-hidden", "inert", "hidden"]

    private static func showSlides(_ root: Element) throws {
        for slide in try root.select("[aria-hidden=true], [inert], [hidden]").array() where try isSlide(slide) {
            for name in hidingAttributes {
                try slide.removeAttr(name)
            }
        }
    }

    /// Whether something hidden is a picture waiting for its turn: it is in
    /// a slideshow, or stands next to a picture that is shown.
    private static func isSlide(_ element: Element) throws -> Bool {
        guard try photo(in: element) != nil, try element.text().count <= longestSlideText,
              !element.hasAncestor(matching: ["nav", "aside", "footer", "form"]) else { return false }
        // A slideshow that goes round has copies of its first and last.
        let names = try element.className().lowercased()
        guard !names.contains("clone"), !names.contains("duplicate") else { return false }
        if let page = URL(string: element.getBaseUri()),
           try element.select("a[href]").array().contains(where: { try leadsToStory($0, on: page) }) {
            return false
        }
        let isBesidePicture = try element.parent()?.children().array().contains { other in
            try other !== element && other.tagName() == element.tagName() && !isHiddenSlide(other) && photo(in: other) != nil
        } ?? false
        return try isBesidePicture || isInSlideshow(element)
    }

    private static func isHiddenSlide(_ element: Element) throws -> Bool {
        try element.attr("aria-hidden") == "true" || element.hasAttr("inert") || element.hasAttr("hidden")
    }

    private static func isWithinHidden(_ picture: Element, in show: Element) throws -> Bool {
        var current: Element? = picture
        while let node = current, node !== show {
            if try isHiddenSlide(node) {
                return true
            }
            current = node.parent()
        }
        return false
    }

    private static func isInSlideshow(_ element: Element) throws -> Bool {
        var current: Element? = element
        while let node = current, !["html", "body", "main", "article"].contains(node.tagName().lowercased()) {
            let names = try node.className().lowercased()
            if try node.attr("aria-roledescription").lowercased() == "carousel" || slideshowNames.contains(where: names.contains) {
                return true
            }
            current = node.parent()
        }
        return false
    }

    // MARK: - Slideshows

    /// Removes the "1 / 3" of a slideshow and, where it is nothing but
    /// pictures and a caption, puts them one below the other.
    private static func settleSlideshow(_ show: Element) throws {
        var seen = Set<String>()
        let pictures = try outermostPictures(in: show, besides: show).filter { picture in
            guard let photo = try photo(in: picture), try !isWithinHidden(picture, in: show) else { return false }
            return seen.insert(mediaIdentity(try photo.attr("abs:src"))).inserted
        }
        guard pictures.count > 1 else { return }

        let counters = try show.select("p, div, span").array().filter { element in
            try !element.hasAncestor(matching: ["figcaption"])
                && matches(cleanText(element.text()), "^\\d+ ?(/|of) ?\(pictures.count)$")
        }
        for counter in counters {
            try counter.remove()
        }

        let isPlain = try show.tagName() == "figure" || show.attr("aria-roledescription").lowercased() == "carousel"
        guard isPlain, show.parent() != nil, try show.select("video, audio, iframe, canvas, table").isEmpty() else { return }
        let caption = try outerCaption(of: show, pictures: pictures)
        let captionText = cleanText(try caption?.text() ?? "")
        guard try unpicturedText(of: show, besides: ["button"]) == captionText else { return }

        // The caption that goes with a counter is about the picture shown.
        let isShared = show.hasAttr(slideCaptionAttribute) || counters.isEmpty
        let first = isShared ? pictures.count - 1 : 0
        let isKnown = try pictures.contains { try photo(in: $0)?.hasAttr(slideCaptionAttribute) == true }
        for (index, picture) in pictures.enumerated() {
            let known = try photo(in: picture)?.attr(slideCaptionAttribute) ?? ""
            let text = isKnown ? known : index == first ? captionText : ""
            if picture.tagName() == "figure", text.isEmpty {
                try show.before(picture)
                continue
            }
            let figure = Element(try Tag.valueOf("figure"), show.getBaseUri())
            try show.before(figure)
            try figure.appendChild(picture)
            if !text.isEmpty {
                try figure.appendElement("figcaption").text(text)
            }
        }
        try show.remove()
    }

    private static func outerCaption(of show: Element, pictures: [Element]) throws -> Element? {
        try show.select("figcaption").array().first { caption in
            !pictures.contains { picture in caption.parents().array().contains { $0 === picture } }
        }
    }

    // MARK: - Pictures

    /// The pictures in `element`, each with the figure around it.
    private static func outermostPictures(in element: Element, besides ignored: Element? = nil) throws -> [Element] {
        let all = try element.select("figure, picture, img").array().filter { $0 !== ignored }
        return all.filter { picture in
            !picture.parents().array().contains { parent in all.contains { $0 === parent } }
        }
    }

    private static func photo(in element: Element) throws -> Element? {
        try element.select("img").array().first {
            try !$0.hasAttr(renderedSizeAttribute) && couldBeHero($0) && isPhoto($0)
        }
    }

    private static func unpicturedText(of element: Element, besides ignored: [String] = []) throws -> String {
        guard let copy = element.copy() as? Element else { return "" }
        for part in try copy.select((["figure", "picture", "img"] + ignored).joined(separator: ",")).array() where part !== copy {
            try part.remove()
        }
        return cleanText(try copy.text())
    }
}
