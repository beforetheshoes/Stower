import Foundation
import SwiftSoup

/// Takes out the advertisements a site sets between the paragraphs. They
/// give themselves away by the name of their box, by a link or a frame that
/// goes to an ad server, or by the label above them.
extension RenderedArticleExtractor {
    private static let adWords: Set<Substring> = ["ad", "ads", "advert", "adslot", "adunit", "adsbygoogle"]
    /// Before or after the word, these say that the ad is somewhere else,
    /// or not there at all.
    private static let wordsBefore: Set<Substring> = [
        "no", "non", "not", "has", "have", "with", "without", "hide", "before", "after",
    ]
    private static let wordsAfter: Set<Substring> = ["free", "block", "blocker", "blocking"]
    private static let adHost = """
        ^(ads?|adclick|adserver)\\.[^.]+\\..+|^imasdk\\.googleapis\\.com$\
        |(^|\\.)(doubleclick\\.net|googlesyndication\\.com|googleadservices\\.com|amazon-adsystem\\.com)$
        """
    /// Never the name of a section.
    private static let adLabel = """
        ^(paid (advertisement|content)|sponsored (message|content)|advertisements?\
        |(advertisement|story|article) continues below( this)? (ad|advertisement)\
        |advertisement\\W+(scroll|story|article|keep|continue)\\b.{0,50})$
        """
    /// Counts only when it is not set as a heading.
    private static let adWord = "^(advertising|sponsored|promoted|ads?|(paid|sponsored) (advert|ad|post|message|promotion)s?)$"

    /// Runs before the article is sanitised, which takes the names with it.
    static func removeMarkedAds(_ article: Element) throws {
        let length = try article.text().count
        for element in try article.select("[class], [id]").array() where isAttached(element, to: article) {
            guard try isNamedAsAd(element),
                  try !containsProse(element), try element.text().count <= length / 2,
                  try element.select("figcaption").isEmpty() else { continue }
            try element.remove()
        }
        for link in try article.select("a[href]").array() where !link.hasAncestor(matching: ["figure"]) {
            guard try !link.select("img").isEmpty(), try leadsToAdServer(link) else { continue }
            try link.remove()
        }
        for frame in try article.select("iframe[src]").array() where try leadsToAdServer(frame) || isTooSmallToSee(frame) {
            try frame.remove()
        }
    }

    private static func isNamedAsAd(_ element: Element) throws -> Bool {
        // The id of a heading is made from its words, and a paragraph can
        // be named for the ad that goes next to it.
        let isText = ["h1", "h2", "h3", "h4", "h5", "h6", "p", "li", "blockquote"].contains(element.tagName().lowercased())
        guard try !isText || element.text().isEmpty, element.ownText().count < 120 else { return false }
        if matches(element.id(), "^(div-gpt-ad|google_ads|ad[-_]?slot)") {
            return true
        }
        return try element.className().lowercased().split(whereSeparator: \.isWhitespace).contains { name in
            let words = name.split { $0 == "-" || $0 == "_" }
            guard let index = words.firstIndex(where: adWords.contains) else { return false }
            return wordsBefore.isDisjoint(with: words[..<index]) && wordsAfter.isDisjoint(with: words[(index + 1)...])
        }
    }

    private static func leadsToAdServer(_ element: Element) throws -> Bool {
        try ["href", "data-href", "src"].contains { attribute in
            guard let host = URL(string: try element.attr(attribute))?.host() else { return false }
            return matches(host, adHost)
        }
    }

    /// A frame of no size has nothing to show. Ads count their viewers and
    /// share what they know of them through such frames.
    private static func isTooSmallToSee(_ frame: Element) throws -> Bool {
        let style = try frame.attr("style")
        return try ["width", "height"].allSatisfy { side in
            // The style wins over the attribute, as it does on the page.
            matches(style, "(^|[;\\s])\(side)\\s*:")
                ? matches(style, "(^|[;\\s])\(side)\\s*:\\s*[01](px)?\\s*(;|$|!)")
                : matches(try frame.attr(side).trimmingCharacters(in: .whitespaces), "^[01](px)?$")
        }
    }

    static func isAdLabel(_ unit: Unit) -> Bool {
        guard unit.text.count <= 80 else { return false }
        let label = unit.text.trimmingCharacters(in: .alphanumerics.inverted)
        return matches(label, adLabel) || (!unit.isHeading && matches(label, adWord))
    }

    /// Removes the label of an ad, and the banner it is on. What follows a
    /// label is often the article's own photo, below an ad that never
    /// loaded, so only a picture that links to another site goes with it.
    static func removeLabelledAd(_ label: Element, in article: Element, sourceURL: URL) throws {
        let box = try surroundings(of: label, in: article)
        if box === label, let next = try label.nextElementSibling(),
           try next.text().isEmpty, try next.select("figcaption").isEmpty() {
            let links = try next.select("a[href]").array().filter { try !$0.select("img").isEmpty() }
            let site = sourceURL.host()
            if !links.isEmpty, try links.allSatisfy({ link in
                guard let host = URL(string: try link.attr("abs:href"))?.host() else { return false }
                return host != site
            }) {
                try next.remove()
            }
        }
        try box.remove()
    }
}
