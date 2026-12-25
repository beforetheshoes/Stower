import Foundation
import SwiftSoup

/// Takes off what the site puts around an article: its menu and logo, the
/// trail back to its front page, buttons to share and to comment, and the
/// cards for other stories below.
extension RenderedArticleExtractor {
    // MARK: - Marked as such

    private static let shareAddresses = [
        "facebook.com/sharer", "facebook.com/share.php", "twitter.com/intent", "twitter.com/share", "x.com/intent",
        "linkedin.com/sharearticle", "linkedin.com/sharing", "linkedin.com/cws/share", "reddit.com/submit",
        "pinterest.com/pin/create", "news.ycombinator.com/submitlink", "bsky.app/intent", "t.me/share",
        "api.whatsapp.com/send", "google.com/preferences/source", "mailto:?",
    ]
    private static let commentAnchors = ["#comments", "#comment", "#respond", "#disqus_thread"]

    /// Removes the page's own controls. Runs before the article is
    /// sanitised, which takes the evidence with it.
    static func removePageControls(_ article: Element, sourceURL: URL) throws {
        try article.select("[data-audience=non-subscriber], .mw-editsection").remove()
        // A radio story's player: its buttons, and the code to embed it.
        for player in try article.select(".audio-module, .podcast-tools").array() where try proseLength(player) == 0 {
            try player.remove()
        }
        for trail in try article.select("[class*=breadcrumb]").array() where try proseLength(trail) == 0 {
            try trail.remove()
        }
        for link in try article.select("a[href]").array() {
            let address = try link.attr("href").lowercased()
            guard shareAddresses.contains(where: address.contains) || commentAnchors.contains(where: address.hasSuffix)
            else { continue }
            try removeControl(link, in: article)
        }
        // An image whose address was left empty resolves to the page.
        for image in try article.select("img[src]").array()
        where try image.attr("src").isEmpty || image.attr("abs:src") == sourceURL.absoluteString {
            try image.remove()
        }
    }

    private static let sitePartNames: Set<String> = [
        "sidebar", "footer", "masthead", "nav", "navbar", "navigation", "menu", "widget", "newsletter", "donation",
        "sponsored", "sponsor",
    ]

    /// Removes the menu, the margins and the foot of the page from beside
    /// the part that holds most of the paragraphs, at each level down to it.
    ///
    /// The text-first copy has no Readability to say where the article is,
    /// and a page without an `<article>` was shown from its menu on.
    static func removeSiteParts(_ article: Element) throws {
        var part = article
        while true {
            let children = part.children().array()
            let lengths = try children.map(paragraphLength)
            guard let main = lengths.indices.max(by: { lengths[$0] < lengths[$1] }), lengths[main] * 2 > lengths.reduce(0, +)
            else { return }
            let holdsPage = try !children[main].select("main, article").isEmpty()
            for (index, child) in children.enumerated()
            where try index != main && (isSitePart(child) || holdsPage && child.tagName() == "aside") {
                try child.remove()
            }
            part = children[main]
        }
    }

    /// Removes what the text-first copy has above the title: notices, a
    /// sidebar, the logo of a podcast. A photo stays if there is no other.
    static func removeWhatPrecedesTitle(_ article: Element, title: String) throws {
        let headings = try article.select("h1").array()
        guard let heading = try headings.first(where: { comparableHeadingText(try $0.text()) == comparableHeadingText(title) }) else { return }
        var before = [Element]()
        var node = heading
        while node !== article, let parent = node.parent() {
            before += parent.children().array().prefix { $0 !== node }
            node = parent
        }
        // A title printed again at the foot has the article above it.
        let length = try before.reduce(0) { $0 + (try paragraphLength($1)) }
        guard try length * 3 < paragraphLength(article) else { return }
        let below = try article.select("h1, p, img").array().drop { $0 !== heading }
        let opening = try below.prefix { try $0.tagName() != "p" || $0.text().count < 120 }
        let hasPhotoBelow = try opening.contains { try $0.tagName() == "img" && couldBeHero($0) && isPhoto($0) }
        for element in before {
            if !hasPhotoBelow {
                try keepLeadPhoto(of: element)
            }
            if element.tagName() != "figure" || hasPhotoBelow {
                try element.remove()
            }
        }
    }

    /// The headline as the page prints it, where that is not the title in
    /// its data. Publishers write one for search results and one to read.
    static func headline(of document: Document, title: String, siteName: String?) throws -> String? {
        let title = comparableHeadingText(title)
        // Or the start of it: "Basilica of the Sacred Heart in Notre Dame".
        let printsTitle = try document.select("h1, h2").array().contains { heading in
            let text = try heading.text()
            return comparableHeadingText(text) == title
                || heading.tagName() == "h1" && text.split(separator: " ").count >= 4 && title.hasPrefix(comparableHeadingText(text))
        }
        guard !printsTitle else { return nil }
        var headlines = [String: String]()
        for heading in try document.select("h1").array() where !heading.hasAncestor(matching: ["aside", "nav", "footer"]) {
            let text = cleanText(try heading.text())
            guard text.count <= 200, text.split(separator: " ").count >= 4, comparableHeadingText(text) != comparableHeadingText(siteName ?? "") else { continue }
            headlines[comparableHeadingText(text)] = text
        }
        return headlines.count == 1 ? headlines.values.first : nil
    }

    /// Whether a box named after furniture is the one around the article:
    /// "articles-and-sidebar" leaves nothing to read without it, and nor
    /// does the form some sites put around the whole page.
    static func holdsArticle(_ element: Element, in root: Element) throws -> Bool {
        let names = try (element.className() + " " + element.id()).lowercased()
        guard !["comment", "newsletter", "subscribe", "cookie", "advert", "social", "share"].contains(where: names.contains),
              !["nav", "footer", "aside"].contains(element.tagName()),
              !["hidden", "aria-hidden", "inert", "role", "x-cloak", "data-stower-hidden"].contains(where: element.hasAttr)
        else { return false }
        let length = try paragraphLength(element)
        return try length >= 200 && paragraphLength(root) - length < 200
    }

    private static func paragraphLength(_ element: Element) throws -> Int {
        try element.select("p, li").array().reduce(0) { $0 + (try $1.text().count) }
    }

    private static func isSitePart(_ element: Element) throws -> Bool {
        // A sidebar can have headings as large as a title, of fewer words.
        let headings = try element.select("h1").array()
        guard try headings.allSatisfy({ try $0.text().split(separator: " ").count < 4 }) else { return false }
        if ["header", "footer", "nav"].contains(element.tagName()) {
            return headings.isEmpty
        }
        let names = try (element.className() + " " + element.id()).lowercased().split { !$0.isLetter }
        return names.contains { sitePartNames.contains(String($0)) }
    }

    /// Removes a link and the few words that lead up to it, but not a link
    /// in the middle of a sentence.
    private static func removeControl(_ link: Element, in article: Element) throws {
        let length = try link.text().count
        var control = link
        while let parent = control.parent(), parent !== article, try parent.text().count <= length + 12,
              try parent.select("a").count == 1 {
            control = parent
        }
        guard control !== link || (link.parent()?.ownText().count ?? 0) <= 40 else { return }
        try control.remove()
    }

    /// A box that opened to show buttons is empty without them. One that
    /// lost its label to them is opened for good.
    static func settleDisclosures(_ article: Element) throws {
        for details in try article.select("details").array() {
            let label = try details.select("summary").array().map { try $0.text() }.joined()
            let length = cleanText(try details.text()).count
            if length <= cleanText(label).count, try details.select("img, video, svg").isEmpty() {
                try details.remove()
            } else if label.allSatisfy(\.isWhitespace) {
                try details.select("summary").remove()
                try details.tagName("div")
            }
        }
    }

    // MARK: - Outside the article

    /// Removes what is above the first paragraph or below the last one, and
    /// not in the part of the page that holds the paragraphs. Photos above
    /// the text, sentences, and lists and tables that are not links stay.
    static func removePageAroundText(_ article: Element, facts: HeaderFacts, sourceURL: URL) throws {
        let all = try units(in: article)
        guard let container = textContainer(all.filter(\.isProse), share: facts.isTextFirst ? 0.9 : 1), container !== article,
              let first = all.firstIndex(where: { $0.isProse && contains(container, $0.element) }),
              let last = all.lastIndex(where: { $0.isProse && contains(container, $0.element) }), first < last
        else { return }
        var keepsNext = false
        for index in all.indices.reversed() where !(first...last).contains(index) && !contains(container, all[index].element) {
            let unit = all[index]
            let keeps: Bool
            if unit.isPicture {
                keeps = try index < first && isPhotoOfArticle(unit.element, facts: facts, sourceURL: sourceURL)
            } else if unit.isList || unit.tag == "table" {
                let links = try unit.element.select("a[href]").array()
                // Each with a link of its own: the foot of the site.
                let isDirectory = try facts.isTextFirst && index > last && unit.isList
                    && unit.element.select("li").array().allSatisfy { try !$0.select("a[href]").isEmpty() }
                keeps = try unit.linkShare < 0.3 && !isDirectory
                    || links.allSatisfy { try !leadsElsewhere($0, on: sourceURL) && $0.attr("href").contains("#") }
            } else if ["figure", "blockquote", "pre", "math"].contains(unit.tag) {
                keeps = try index < first || unit.tag != "figure" || !unit.element.select("figcaption").isEmpty()
            } else if unit.element.hasClass("stower-caption") {
                keeps = try index > 0 && index < first && all[index - 1].isPicture
                    && isPhotoOfArticle(all[index - 1].element, facts: facts, sourceURL: sourceURL)
            } else {
                let isSentence = unit.linkShare < 0.3 && unit.text.count >= 40
                    && (index < first || unit.tag == "p" && unit.text.last.map(".!?\u{201D})".contains) == true)
                keeps = isSentence || unit.isHeading && keepsNext
            }
            keepsNext = keeps && !unit.isPicture && !(index < first && unit.isHeading)
            if !keeps { try unit.element.remove() }
        }
    }

    private static func isPhotoOfArticle(_ element: Element, facts: HeaderFacts, sourceURL: URL) throws -> Bool {
        guard let image = element.tagName() == "img" ? element : try element.select("img").first() else { return true }
        let file = try image.attr("src").split(separator: "?").first?.split(separator: "/").last?.lowercased() ?? ""
        let isLogo = try file.contains("logo") || comparableHeadingText(image.attr("alt")) == comparableHeadingText(facts.siteName ?? "-")
        guard !isLogo, couldBeHero(image), try isPhoto(image) else { return false }
        var link: Element? = image
        while let node = link, node.tagName() != "a" {
            link = node.parent()
        }
        return try link.map { try !leadsToStory($0, on: sourceURL) } ?? true
    }

    private static func contains(_ container: Element, _ element: Element) -> Bool {
        var current: Element? = element
        while let node = current {
            if node === container {
                return true
            }
            current = node.parent()
        }
        return false
    }

    /// The smallest element that holds `share` of the text of `paragraphs`.
    private static func textContainer(_ paragraphs: [Unit], share: Double) -> Element? {
        let total = paragraphs.reduce(0) { $0 + $1.text.count }
        guard let longest = paragraphs.max(by: { $0.text.count < $1.text.count }) else { return nil }
        var candidate = longest.element.parent()
        while let node = candidate {
            let held = paragraphs.reduce(0) { $0 + (contains(node, $1.element) ? $1.text.count : 0) }
            if Double(held) >= share * Double(total) {
                return node
            }
            candidate = node.parent()
        }
        return nil
    }

    // MARK: - Above the first paragraph

    private static let jobTitle = "^([a-z]+ ){0,3}(reporter|correspondent|editor|writer|journalist)$"

    /// Whether something above the first paragraph is only there to get
    /// around the site, or says again what the reader's header says.
    static func isPageHeader(_ unit: Unit, in article: Element, facts: HeaderFacts, sourceURL: URL) throws -> Bool {
        guard unit.text.count <= 300, !["table", "pre", "math", "blockquote", "figure"].contains(unit.tag) else { return false }
        if comparableHeadingText(unit.text) == comparableHeadingText(facts.title), !comparableHeadingText(facts.title).isEmpty {
            return true
        }
        if !unit.text.contains(where: \.isLetter) {
            // A divider, a comment count or a running time, and not a
            // chapter called "1984" or a score of "7/10".
            return !unit.text.contains(where: \.isNumber) || !unit.isHeading && matches(unit.text, "^(\\d{1,3}(,\\d{3})*|\\d+:\\d\\d)$")
        }
        if matches(unit.text, "^home$") || matches(unit.text, jobTitle)
            || comparableHeadingText(unit.text) == comparableHeadingText(facts.siteName ?? "-") {
            return true
        }
        let links = try unit.element.select("a[href]").array()
        if !links.isEmpty, try links.allSatisfy({ try $0.text().count <= 40 && leadsElsewhere($0, on: sourceURL) }) {
            // Sections and topics, on their own or with the date.
            let parts = unit.isList ? try unit.element.select("li").array() : [unit.element]
            let rest = try parts.map(unlinkedText)
            let isBare = rest.allSatisfy { !$0.contains(where: \.isLetter) || repeats($0, facts) }
            let isDated = rest.contains { repeats($0, facts) }
            if isBare, unit.isList || isDated {
                return true
            }
        }
        // The caption of the lead photo, set beside the title as well.
        let captions = try article.select("figcaption").array()
        return try !unit.isList && captions.contains { try normalizedText($0.text()) == normalizedText(unit.text) }
    }

    private static func unlinkedText(_ element: Element) throws -> String {
        guard let copy = element.copy() as? Element else { return "" }
        try copy.select("a").remove()
        return cleanText(try copy.text())
    }

    // MARK: - Below the last paragraph

    /// Removes the cards for other stories, each an article of its own or a
    /// box that leads to another page, and the heading above them.
    static func removeStoriesBelow(_ article: Element, sourceURL: URL) throws {
        let cards = try article.select("article, [class*=card]").array().filter { card in
            guard card !== article, try card.text().count <= 600 else { return false }
            let titles = try card.tagName() == "article" ? card.select("h1 a, h2 a, h3 a, h4 a").array() : card.select("a[href]").array()
            return try !titles.isEmpty && titles.allSatisfy { try leadsElsewhere($0, on: sourceURL) }
                && (card.tagName() == "article" || card.select("figcaption, p a").isEmpty())
        }
        guard !cards.isEmpty else { return }
        let all = try units(in: article)
        guard let last = all.lastIndex(where: { unit in unit.isProse && !cards.contains { contains($0, unit.element) } }) else { return }
        let below = cards.filter { card in all[(last + 1)...].contains { contains(card, $0.element) } }
        let length = try below.reduce(0) { $0 + (try $1.text().count) }
        guard try length * 2 < article.text().count else { return }
        for card in below where contains(article, card) {
            let heading = try card.previousElementSibling()
            try removeWithHeading(card, in: article)
            if let heading, matches(heading.tagName(), "^h[1-6]$"), try heading.nextElementSibling().map({ !below.contains($0) }) ?? true {
                try heading.remove()
            }
        }
    }

    /// The box about the author, wherever it stands.
    static func removeAuthorBox(_ article: Element) throws {
        for unit in try units(in: article) where unit.text.count <= 40 && matches(unit.text, "^about the authors?:?$") {
            guard contains(article, unit.element) else { continue }
            if let box = unit.element.parent(), box !== article, try box.text().count <= 900 {
                try box.remove()
            } else {
                if let text = try unit.element.nextElementSibling(), try text.text().count <= 900 { try text.remove() }
                try unit.element.remove()
            }
        }
    }
}
