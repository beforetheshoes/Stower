import Foundation
import StowerData
import SwiftSoup

/// Takes out what a page puts around, between and after the paragraphs of
/// an article: promotions, player controls, bylines the reader's own header
/// already shows, and the links to other stories that follow the last line.
///
/// Nothing here names a site. Words and shapes decide, and prose is never
/// removed for standing near furniture.
extension RenderedArticleExtractor {
    /// What the reader's header shows, to be recognised when the page says
    /// it again.
    struct HeaderFacts {
        var title: String
        var author: String?
        var siteName: String?
        var hasDate: Bool
        var deck: String?
        /// Whether this is the copy shown until the page has been rendered,
        /// which has no Readability to say where the article is.
        var isTextFirst = false
    }

    /// One thing after another, as a reader meets them: a paragraph, a
    /// heading, a list, a picture.
    struct Unit {
        let element: Element
        let tag: String
        let text: String
        /// How much of the text is links, from 0 to 1.
        let linkShare: Double
        let hasOwnText: Bool

        var isProse: Bool { text.count >= 120 && linkShare < 0.5 }
        var isList: Bool { ["ul", "ol", "dl"].contains(tag) }
        var isHeading: Bool { ["h1", "h2", "h3", "h4", "h5", "h6"].contains(tag) }
        var isPicture: Bool { text.isEmpty }
    }

    private static let unitTags: Set<String> = [
        "ul", "ol", "dl", "table", "pre", "blockquote", "figure", "h1", "h2", "h3", "h4", "h5", "h6", "p", "math",
    ]
    private static let blockTags = unitTags.subtracting(["math"])
        .union(["div", "section", "article", "aside", "header", "main", "img", "video", "audio"])

    /// Everything that needs the sanitised article, in an order that
    /// matters: a promotion must be gone before what is left can be told to
    /// come before or after the prose.
    static func removeFurniture(_ article: Element, facts: HeaderFacts, sourceURL: URL) throws {
        try settleDisclosures(article)
        try removeAuthorBox(article)
        try removeWordedFurniture(article, sourceURL: sourceURL)
        try removeStoriesBelow(article, sourceURL: sourceURL)
        try removePageAroundText(article, facts: facts, sourceURL: sourceURL)
        try removeStoryCards(article, sourceURL: sourceURL)
        try removeRepeatedProducts(article)
        try removeAuthorBiography(article, author: facts.author)
        try removeRepeatedHeader(article, facts: facts, sourceURL: sourceURL)
        try trimTrailingLinks(article, sourceURL: sourceURL)
        if facts.isTextFirst {
            // The title of a section whose script has yet to fill it in.
            for unit in try units(in: article).reversed() {
                guard unit.isHeading, try unit.element.parent()?.children().array().contains { try !$0.find("p").isEmpty() } == false else { break }
                try unit.element.remove()
            }
        }
    }

    // MARK: - Reading the article

    static func units(in root: Element) throws -> [Unit] {
        var result = [Unit]()
        for child in root.children().array() {
            let tag = child.tagName().lowercased()
            let ownText = child.ownText().contains { !$0.isWhitespace }
            let blocks = child.hasDescendant(tagged: blockTags)
            if !unitTags.contains(tag), blocks, !ownText {
                result += try units(in: child)
                continue
            }
            var text = cleanText(try child.text())
            // Some sites hyphenate every word themselves. Looked for first,
            // as replacing takes longer than all the rest of this.
            if text.unicodeScalars.contains("\u{AD}") {
                text = text.replacingOccurrences(of: "\u{AD}", with: "")
            }
            let isMedia = ["img", "video", "audio", "picture", "svg"].contains(tag)
            guard try !text.isEmpty || isMedia || !child.find("img, video, audio, svg").isEmpty() else { continue }
            let linked = tag == "a" || child.hasAncestor(matching: ["a"])
                ? text.count
                : try child.find("a").array().reduce(0) { $0 + cleanText(try $1.text()).count }
            result.append(Unit(
                element: child,
                tag: tag,
                text: text,
                linkShare: text.isEmpty ? 0 : min(1, Double(linked) / Double(text.count)),
                hasOwnText: ownText
            ))
        }
        return result
    }

    static func proseLength(_ element: Element) throws -> Int {
        try units(in: element).filter(\.isProse).reduce(0) { $0 + $1.text.count }
    }

    static func containsProse(_ element: Element, besides ignored: Element? = nil) throws -> Bool {
        guard try element.text().count >= 120 else { return false }
        return try units(in: element).contains { $0.isProse && $0.element !== ignored }
    }

    /// The largest part of the page around `element` that has no prose in it
    /// and at most a couple of pictures, none of them captioned.
    static func surroundings(of element: Element, in article: Element) throws -> Element {
        var result = element
        while let parent = result.parent(), parent !== article,
              try !containsProse(parent, besides: element),
              try parent.find("figure, figcaption, table, pre, blockquote").isEmpty(),
              try parent.select("img").count <= 2 || !(try element.find("img").isEmpty()) {
            result = parent
        }
        return result
    }

    static func isAttached(_ element: Element, to article: Element) -> Bool {
        var current = element.parent()
        while let node = current {
            if node === article {
                return true
            }
            current = node.parent()
        }
        return false
    }

    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - Marked as furniture

    private static let furnitureClassParts = [
        "ugc", "mashsb", "next-prev", "post-navigation", "noprint", "hatnote", "shortdescription",
        "page-metadata", "post-metadata", "article-metadata", "entry-metadata",
    ]

    /// Whole passages asking for money or an address, which read as prose.
    private static let promotionClassParts = ["promo-", "-promo", "call-to-action", "after-content", "after-entry", "after-post", "content-cta", "newspack-popup"]

    /// Lists a page's script fills in when they are opened. Saved, they are
    /// a row of placeholders.
    private static let unloadedClassParts = ["backlinks", "include-loading"]

    /// Removes what the page's own markup gives away. Runs before the
    /// article is sanitised, which takes the evidence with it.
    static func removeMarkedFurniture(_ article: Element) throws {
        try article.select("annotation, annotation-xml, .ltx_tag_item, #siteSub, iframe[src*=disqus.com]").remove()
        for biography in try article.select("[class~=^authors?$] > .about, [class~=^authors?$] > .bio").array()
        where try biography.text().count <= 600 {
            try biography.remove()
        }
        try listAuthors(article)
        try moveAuthorNotes(article)
        for player in try article.select("lite-youtube[videoid]").array() {
            let frame = Element(try Tag.valueOf("iframe"), article.getBaseUri())
            try frame.attr("src", "https://www.youtube.com/watch?v=" + player.attr("videoid"))
            try player.replaceWith(frame)
        }
        // One waiting for a script, or for consent to cookies, still says
        // which video it is for.
        for frame in try article.select("iframe:not([src])[data-src]").array() {
            let address = try frame.attr("abs:data-src")
            if let url = URL(string: address), YouTubeURLDetector.match(url) != nil {
                try frame.attr("src", address)
            }
        }
        let length = try article.text().count
        for element in try article.find("[class]").array() where isAttached(element, to: article) {
            let names = try element.className().lowercased()
            let tokens = names.split(whereSeparator: \.isWhitespace)
            if tokens.contains(where: { $0 == "jwplayer" || $0 == "video-js" || $0.hasPrefix("jw-") }) {
                // The player's own controls. The video, if it has an
                // address, is kept.
                for video in try element.select("video").array() where try videoAddress(video) != nil {
                    try element.before(video)
                }
                try element.remove()
            } else if furnitureClassParts.contains(where: names.contains),
                      try !containsProse(element) || names.contains("ugc") {
                try element.remove()
            } else if promotionClassParts.contains(where: names.contains), try element.text().count < length / 2 {
                try element.remove()
            } else if unloadedClassParts.contains(where: names.contains), try element.text().count < length / 2 {
                try removeWithHeading(element, in: article)
            }
        }
        for link in try article.select("a[href^=#]").array()
        where matches(cleanText(try link.text()), "^(skip|jump) to\\b") {
            try link.remove()
        }
        for image in try article.select("img[src]").array() {
            let name = try image.attr("src").split(separator: "?").first?.split(separator: "/").last ?? ""
            if name.lowercased().contains("placeholder") {
                try image.remove()
            }
        }
    }

    /// Removes an element, and the section it leaves with only a heading.
    static func removeWithHeading(_ element: Element, in article: Element) throws {
        var parent = element.parent()
        try element.remove()
        while let section = parent, section !== article, try units(in: section).allSatisfy(\.isHeading) {
            parent = section.parent()
            try section.remove()
        }
    }

    /// Gives each author of a paper a line. The names, places and addresses
    /// are set apart by the paper's own styles, and without them ran into
    /// one another.
    private static func listAuthors(_ article: Element) throws {
        for authors in try article.select(".ltx_authors").array() {
            let creators = try authors.select(".ltx_creator").array()
            guard creators.count > 1, try creators.allSatisfy({ try $0.select(".ltx_personname").count == 1 }) else { continue }
            var lines = [String]()
            for creator in creators {
                // A short note is about this author; a long one is about
                // the paper, and goes below.
                var remarks = [String]()
                for note in try creator.select(".ltx_note").array() {
                    let text = try authorNote(note.select(".ltx_note_content").first())
                    if (4...80).contains(text.count) {
                        remarks.append(text.hasSuffix(".") ? String(text.dropLast()) : text)
                    } else if text.count > 80 {
                        _ = try authors.after(paragraph(text, in: article))
                    }
                    try note.remove()
                }
                try creator.select(".ltx_contact_name").remove()
                let parts = try creator
                    .select(".ltx_personname, .ltx_contact")
                    .array()
                    .map { cleanText(try $0.text()) }
                    .filter { !$0.isEmpty }
                lines.append(parts.joined(separator: ", ") + (remarks.isEmpty ? "" : " (\(remarks.joined(separator: "; ")))"))
            }
            authors.empty()
            let list = try authors.appendElement("p")
            for (index, line) in lines.enumerated() {
                if index > 0 { _ = try list.appendElement("br") }
                _ = try list.appendText(line)
            }
        }
    }

    private static func paragraph(_ text: String, in article: Element) throws -> Element {
        try Element(try Tag.valueOf("p"), article.getBaseUri()).text(text)
    }

    /// What a note says, without its mark. Empty where the note is only a
    /// mark for one written out elsewhere.
    private static func authorNote(_ content: Element?) throws -> String {
        guard let content else { return "" }
        let text = cleanText(try content.text())
            .replacingOccurrences(of: "^[†‡*∗\\d\\s]*(thanks: )?", with: "", options: .regularExpression)
        return text.hasPrefix("footnotemark") ? "" : text
    }

    /// A paper's note on its authors is set in the margin. In the reader it
    /// fell between two of their names.
    private static func moveAuthorNotes(_ article: Element) throws {
        for authors in try article.select(".ltx_authors").array() {
            for note in try authors.select(".ltx_note_outer").array().reversed() {
                let text = try authorNote(note.select(".ltx_note_content").first() ?? note)
                try note.remove()
                guard text.count > 3 else { continue }
                _ = try authors.after(paragraph(text, in: article))
            }
        }
    }

    private static func videoAddress(_ video: Element) throws -> String? {
        for element in [video] + (try video.select("source").array()) {
            let address = try element.attr("src")
            if !address.isEmpty, !address.hasPrefix("blob:") {
                return address
            }
        }
        return nil
    }

    /// A player whose script never gave it a video is an empty box. Its
    /// poster, if it has one, still says what was there.
    static func settleVideos(_ article: Element) throws {
        for video in try article.select("video").array() where try videoAddress(video) == nil {
            let poster = try video.attr("poster")
            if poster.isEmpty {
                try video.remove()
            } else {
                let image = Element(try Tag.valueOf("img"), article.getBaseUri())
                try image.attr("src", poster)
                try video.replaceWith(image)
            }
        }
    }

    // MARK: - Recognised by its words

    private static let disclosure = [
        "independently (selected|chosen|reviewed|tested)[^.]*\\.[^.]*\\b(buy|purchase|commission|compensation)\\b",
        "\\bwe (may|might|could) (earn|receive|get)\\b[^.]*\\b(commission|compensation)\\b",
        "\\bparticipa(tes|nt) in the\\b[^!?]*\\baffiliate (advertising )?programs?\\b",
    ]
    private static let pitch = [
        "^follow (topics|authors)\\b",
        "\\baccept money for (coverage|interviews)\\b.*\\bsuch an offer or request\\b",
        "^donate (now|today)\\b",
        "\\bsupport from readers\\b",
        "^(add (us|.{1,40}) (as (a )?preferred source|(to|on) google)\\b|add as (a )?preferred source|click to tell google)",
        "^keep up with .{1,40}:$",
        "^(get|discover|join|receive|find)\\b.{0,90}\\bour (\\w+ )?newsletters?\\b.{0,30}$",
        "^paypal, venmo \\(@.{0,60}$",
        "^.{0,60}\\bsubscribe to (our|the|my|his|her|their) .{0,40}newsletter\\b.{0,40}$",
        "\\bsign up (to receive|for|to get) (our|the|a|his|her|their)\\b.{0,60}\\b(newsletter|stories|email|inbox|briefing)",
    ]
    /// Never the name of a section.
    private static let interjection = """
        ^(sponsor(ed)? (message|content)|advertiser content( from)?|keep screen awake\
        |article continues (after|below).{0,40}|read later|edit this (listing|page|article)|make an edit|add photos\
        |share this( \\w+)?|.{0,80}\\bget the app)$
        """
    /// The name of a section of links, unless prose follows it.
    private static let elsewhere = """
        ^(most (popular|read)|trending( now)?|popular (stories|posts|articles)|up next|(what to )?read next|keep reading\
        |related( (articles|stories|posts|content|reading|coverage|topics))?|more (from|on|in) .{1,50}\
        |more (stories|articles|posts|like this)|(you )?(may|might) also (like|enjoy)|recommended( (for you|reading|stories))?\
        |explore more:?|sponsor & subscribe|subscribe to .{1,50}|sign up for .{1,50}|follow us.{0,40}\
        |(previous|next) (article|post|story)|filed under:?.{0,60}|leave a (comment|reply)\
        |see (more|all)( (posts|stories|articles))?( (about|in|on))?|(related )?tags|(email |our )?newsletter|(reviews|comments) ?\\(\\d+\\)|\\d+ (comments|reviews)) ?:?$
        """

    static func removeWordedFurniture(_ article: Element, sourceURL: URL) throws {
        guard try containsProse(article) else { return }
        for unit in try units(in: article) where unit.text.count <= 400 && unit.tag != "blockquote" && !unit.isList {
            guard isAttached(unit.element, to: article) else { continue }
            let isRights = unit.tag != "figure" && matches(unit.text, "^(©|copyright\\b).{0,120}\\ball rights reserved\\.?$")
            if isRights || disclosure.contains(where: { matches(unit.text, $0) }) {
                try unit.element.remove()
            } else if isAdLabel(unit) {
                try removeLabelledAd(unit.element, in: article, sourceURL: sourceURL)
            } else if pitch.contains(where: { matches(unit.text, $0) }) || matches(unit.text, interjection) {
                try surroundings(of: unit.element, in: article).remove()
            } else if unit.text.count <= 80, matches(unit.text, elsewhere) {
                let section = try surroundings(of: unit.element, in: article)
                if section === unit.element {
                    // On its own among the paragraphs: a label for what
                    // follows, so it goes only if that is links.
                    var next = try section.nextElementSibling()
                    if let following = next, try !isLinks(following), !matches(unit.text, "^filed under") { continue }
                    while let following = next, try isLinks(following) {
                        next = try following.nextElementSibling()
                        try following.remove()
                    }
                }
                try section.remove()
            }
        }
    }

    private static func isLinks(_ element: Element) throws -> Bool {
        let text = cleanText(try element.text())
        let linked = try element.find("a").array().reduce(0) { $0 + cleanText(try $1.text()).count }
        return !text.isEmpty && Double(linked) >= Double(text.count) * 0.9
    }

    // MARK: - Recognised by its shape

    /// Cards for other stories set between the paragraphs: a small picture
    /// and a link to another page of the same site.
    static func removeStoryCards(_ article: Element, sourceURL: URL) throws {
        for card in try article.find("div, aside, section").array() where isAttached(card, to: article) {
            let names = try card.className().lowercased()
            let marked = ["internallink", "recirc", "read-more", "readmore", "teaser", "promo"].contains(where: names.contains)
            let small = try card.select("img").array().contains { image in
                try ["width", "height"].allSatisfy { (1...160).contains(Int(try image.attr($0)) ?? 0) }
            }
            guard marked || small, try card.text().count <= 250 else { continue }
            let links = try card.select("a[href]").array()
            guard !links.isEmpty, try links.allSatisfy({ try leadsElsewhere($0, on: sourceURL) }),
                  try card.select("figcaption, p a").isEmpty() else { continue }
            try card.remove()
        }
    }

    /// Whether a link goes to a different page of the same site.
    static func leadsElsewhere(_ link: Element, on sourceURL: URL) throws -> Bool {
        let address = try link.attr("abs:href")
        guard let url = URL(string: address.isEmpty ? try link.attr("href") : address, relativeTo: sourceURL)?.absoluteURL
        else { return false }
        return url.host() == sourceURL.host() && url.path() != sourceURL.path()
    }

    /// Reviews repeat their "buy" box after every section.
    static func removeRepeatedProducts(_ article: Element) throws {
        var seen = [String: Element]()
        for box in try article.select("[class*=product]").array() where isAttached(box, to: article) {
            let text = normalizedText(try box.text())
            guard text.count >= 20, try !containsProse(box) else { continue }
            guard let first = seen[text] else {
                seen[text] = box
                continue
            }
            if !isAttached(box, to: first) {
                try box.remove()
            }
        }
    }

    private static func names(in byline: String) -> [String] {
        byline.replacingOccurrences(of: " and ", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The paragraph introducing the article's author, and the card it is on.
    static func removeAuthorBiography(_ article: Element, author: String?) throws {
        guard let author, !author.isEmpty else { return }
        let names = names(in: author).filter { $0.contains(" ") }
        guard !names.isEmpty else { return }
        let all = try units(in: article)
        let prose = all.filter(\.isProse)
        let biographies = all.filter { unit in
            unit.text.count <= 600 && names.contains { name in
                // "Based in Seoul, Ada Byron writes about cities."
                matches(
                    unit.text,
                    "^(based in [^.]{1,40}, )?\(NSRegularExpression.escapedPattern(for: name)),? (is (an?|the)|cover(s|ed)|writes|reports|has (been|written|covered)|joined|was previously)\\b"
                )
            }
        }
        for unit in biographies {
            // Before the article or after it; inside, it is part of it.
            let others = prose.filter { other in !biographies.contains { $0.element === other.element } }
            guard let first = others.first, let last = others.last,
                  let place = all.firstIndex(where: { $0.element === unit.element }),
                  let start = all.firstIndex(where: { $0.element === first.element }),
                  let end = all.firstIndex(where: { $0.element === last.element }),
                  place < start || place > end
            else { continue }
            var card = unit.element
            while let parent = card.parent(), parent !== article, try parent.text().count <= unit.text.count + 120 {
                card = parent
            }
            try card.remove()
        }
    }

    /// Bylines, dates, section names and author photos between the reader's
    /// header and the first paragraph.
    static func removeRepeatedHeader(_ article: Element, facts: HeaderFacts, sourceURL: URL) throws {
        let all = try units(in: article)
        guard let start = all.firstIndex(where: \.isProse) else { return }
        for (index, unit) in all[..<start].enumerated() {
            if index + 2 < start, all[index + 1].isPicture, !unit.isPicture, all[index + 2].text == unit.text,
               index == 0 || !all[index - 1].isPicture {
                // The caption, set above the photo for one width of page
                // and below it for another.
                try unit.element.remove()
            } else if unit.isPicture, try isPictureOfTitle(unit.element, facts.title) {
                try unit.element.remove()
            } else if unit.isPicture {
                let images = unit.tag == "img" ? [unit.element] : try unit.element.select("img").array()
                let isSmall = try !images.isEmpty && images.allSatisfy { image in
                    try ["width", "height"].allSatisfy { (1...100).contains(Int(try image.attr($0)) ?? 0) }
                }
                if isSmall { try unit.element.remove() }
            } else if !unit.isList, unit.text.count <= 160, !unit.element.hasAncestor(matching: ["li"]) {
                let links = try unit.element.find("a[href]").array()
                let isTopics = try links.count >= 3 && unlinkedLetters(unit.element) == 0
                    && links.allSatisfy { try $0.text().count <= 40 && leadsElsewhere($0, on: sourceURL) }
                let isSectionName = try unit.linkShare >= 0.9 && unit.tag != "p" && unit.text.count <= 40
                    && leadsElsewhere(unit.element.tagName() == "a" ? unit.element : unit.element.select("a").first() ?? unit.element, on: sourceURL)
                if isTopics || isSectionName || repeats(unit.text, facts) {
                    try unit.element.remove()
                }
            }
            guard isAttached(unit.element, to: article), !unit.isPicture else { continue }
            if try isPageHeader(unit, in: article, facts: facts, sourceURL: sourceURL) {
                try unit.element.remove()
            } else if unit.isHeading, let deck = facts.deck, comparableHeadingText(deck) == comparableHeadingText(unit.text) {
                try unit.element.tagName("p")
            }
        }
    }

    /// A heading drawn as an image, as pages did before web fonts.
    private static func isPictureOfTitle(_ element: Element, _ title: String) throws -> Bool {
        guard let image = element.tagName() == "img" ? element : try element.select("img").first(),
              let height = Int(try image.attr("height")), height <= 60 else { return false }
        return try normalizedText(image.attr("alt")) == normalizedText(title)
    }

    /// Whether `text` says nothing but who wrote the article and when.
    static func repeats(_ text: String, _ facts: HeaderFacts) -> Bool {
        var rest = text
        var found = false
        func strip(_ pattern: String, counts: Bool) {
            let shorter = rest.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
            if counts, shorter != rest { found = true }
            rest = shorter
        }
        for name in names(in: facts.author ?? "") {
            strip(NSRegularExpression.escapedPattern(for: name), counts: true)
        }
        if facts.hasDate {
            let month = "(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\.?"
            strip("\\b\(month) \\d{1,2}(st|nd|rd|th)?,? \\d{4}", counts: true)
            strip("\\b\\d{1,2}(st|nd|rd|th)? \(month),? \\d{4}", counts: true)
            strip("\\b\\d+ (second|minute|hour|day|week|month)s? ago\\b", counts: true)
            strip("\\d{1,2}:\\d{2}( ?[ap]\\.?m\\.?)?( ?[a-z]{2,4}\\b)?", counts: false)
        }
        strip("\\b\\d+ min(ute)?s? read\\b", counts: true)
        strip("\\b[\\d,]+ words\\b", counts: true)
        if let site = facts.siteName, !site.isEmpty {
            strip(NSRegularExpression.escapedPattern(for: site), counts: false)
        }
        guard found else { return false }
        strip(
            "\\b(by|written|words|story|posted|published|updated|last|on|at|in|and|senior|chief|staff|contributing|special"
                + "|science|technology|business|health|political|national|news|reporter|writer|editor|correspondent|author)\\b",
            counts: false
        )
        return !rest.contains { $0.isLetter || $0.isNumber }
    }

    private static func unlinkedLetters(_ element: Element) throws -> Int {
        guard let copy = element.copy() as? Element else { return 0 }
        try copy.select("a").remove()
        return try copy.text().count(where: \.isLetter)
    }

    /// Links to other stories, and the topics the article is filed under,
    /// after its last paragraph.
    static func trimTrailingLinks(_ article: Element, sourceURL: URL) throws {
        let all = try units(in: article)
        guard let last = all.lastIndex(where: \.isProse), last + 1 < all.count else { return }
        var trailing = [Unit]()
        var linkCount = 0
        for unit in all[(last + 1)...].reversed() {
            let links = unit.element.tagName() == "a" ? [unit.element] : try unit.element.select("a[href]").array()
            // A paragraph of nothing but short links is a row of topics.
            let isTopics = try unit.tag == "p" && links.count >= 3 && unlinkedLetters(unit.element) == 0
                && links.allSatisfy { try $0.text().count <= 40 }
            let isLinks = isTopics || unit.linkShare >= 0.9 && unit.tag != "p" && !unit.text.isEmpty
            if isLinks, try links.isEmpty || links.allSatisfy({ try leadsElsewhere($0, on: sourceURL) }) {
                // Topics are a word or two; a reading list is titles.
                if unit.isList, try unit.element.select("li").array().contains(where: { try $0.text().count > 40 }) { break }
                linkCount += unit.isList || isTopics ? links.count : 1
                trailing.append(unit)
            } else if !trailing.isEmpty, unit.text.count <= 40, unit.linkShare == 0, !unit.isPicture, !unit.isHeading,
                      unit.tag != "p", unit.text.last.map({ $0.isLetter }) == true {
                trailing.append(unit)
            } else {
                break
            }
        }
        guard linkCount >= 2, let first = trailing.last,
              let place = all.firstIndex(where: { $0.element === first.element }) else { return }
        // "Further reading", or "The data is here:", means the author chose
        // them.
        let before = all[place - 1]
        if first.isList, before.isHeading || before.text.hasSuffix(":") {
            return
        }
        for unit in trailing {
            try unit.element.remove()
        }
    }
}
