import Foundation
import StowerData
import SwiftSoup

struct RenderedArticleExtraction: Equatable, Sendable {
    var title: String
    var canonicalURL: String?
    var author: String?
    var publishedAt: Date?
    var siteName: String?
    var heroImageURL: String?
    var readerHTML: String
    var plainText: String
    var isInteractive: Bool
    var warnings: [String]

    /// Whether the image at `source` is part of the article.
    func shows(image source: String) -> Bool {
        !source.isEmpty && readerHTML.contains(source.replacingOccurrences(of: "&", with: "&amp;"))
    }
}

extension MozillaReadabilityResult {
    /// The bundled Mozilla Readability library, to run inside a page.
    static func scriptSource() -> String? {
        guard let url = Bundle.module.url(forResource: "Readability", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

struct MozillaReadabilityResult: Codable, Equatable, Sendable {
    var title: String?
    var byline: String?
    var language: String?
    var content: String?
    var textContent: String?
    var excerpt: String?
    var siteName: String?
    var publishedTime: String?

    enum CodingKeys: String, CodingKey {
        case title = "title"
        case byline = "byline"
        case content = "content"
        case textContent = "textContent"
        case excerpt = "excerpt"
        case siteName = "siteName"
        case publishedTime = "publishedTime"
        case language = "lang"
    }
}

/// Readability-style extraction over the JavaScript-rendered DOM. Candidate
/// scoring follows Readability's core signals (text length, paragraph density,
/// commas and link density), then reconciles the result with the original
/// semantic article root so source order and nesting are not flattened.
enum RenderedArticleExtractor {
    private static func embedLabel(_ address: String) -> String {
        let host = URL(string: address)?.host() ?? ""
        if host.contains("youtube") || host == "youtu.be" {
            return "Watch on YouTube"
        }
        if host.hasSuffix("vimeo.com") {
            return "Watch on Vimeo"
        }
        if host.hasSuffix("spotify.com") {
            return "Listen on Spotify"
        }
        return "Open embedded content"
    }

    private static let removalSelector = [
        "nav", "footer", "aside[role=navigation]", "form", "button", "input", "select", "textarea",
        "[hidden]", "[aria-hidden=true]", "[inert]", "[role=navigation]", "[role=dialog]",
        ".ad", ".ads", ".advert", ".advertisement", "[class*=advert]", "[id*=advert]",
        "[class^=teads-]",
        "[class*=newsletter]", "[id*=newsletter]", "[class*=subscribe]", "[id*=subscribe]",
        "[class*=recommend]", "[id*=recommend]", "[class*=related]", "[id*=related]",
        "[class*=comment]", "[id*=comment]", "[class*=share]", "[id*=share]",
        "[class*=social]", "[id*=social]", "[class*=cookie]", "[id*=cookie]",

        // The article's own title/subtitle/byline/date block. The reader
        // renders its own header from the extracted metadata, so leaving this
        // in printed the title twice, followed by a stray byline and date.
        //
        // Substrings are used, but only of *header/meta container* names,
        // which read unambiguously as furniture. Publishers split the block
        // across several wrappers (`article-header-bg`, `article-header-data`,
        // `article-meta`), so exact class matching missed most of them and
        // left "Published" and the site name stranded above the first
        // paragraph. Broader words are still avoided here: `[class*=headline]`
        // and `[class*=paywall]` would also hit body wrappers such as
        // `story-headline-and-body` and `paywall-content`, deleting the
        // article itself.
        "[class*=post-header]", "[class*=entry-header]", "[class*=article-header]",
        "[class*=article-meta]", "[aria-label='Post header']",

        // Engagement / call-to-action furniture that sits inside the article
        // element on newsletter platforms: like + restack bars with their
        // reader-avatar facepiles, "Listen to this post" players, and
        // standalone CTA buttons. These produced the trailing run of tiny
        // avatar images and orphan links ("Share", "965 Likes", "64
        // Restacks") at the end of every Substack article.
        // NB: `[class*=restack]` is deliberately NOT used here. Substack marks
        // every body image `<a class="image-link image2 is-viewable-img
        // can-restack">`, so that pattern silently deleted all of an
        // article's images. Match the control, not the affordance.
        "[class*=post-ufi]", "[class*=facepile]", "[class*=like-button]",
        "[class*=restack-button]", "[class*=button-wrapper]",
        "[class*=audio-player]", "[class*=support-widget]",

        // Elements the page renders but does not show. `annotateHiddenContent`
        // resolves this in the capture WebView, where computed styles exist.
        "[data-stower-hidden]",

        // The same thing said in markup: a menu or panel that Alpine keeps
        // hidden until it is opened. It is all the text-first copy has to go
        // by, since nothing renders the page there.
        "[x-cloak][x-show]",

        // Publishers mark non-article furniture with `data-nosnippet` so search
        // engines skip it — the same signal works here. It reliably covers
        // author bios, subscription pitches and "related" rails.
        "[data-nosnippet]",

        // Author bio blocks. The reader already shows the byline in its own
        // header, so a paragraph-length biography ahead of the first sentence
        // is pure obstruction.
        "[class*=author-bio]", "[class*=author-box]", "[class*=author-card]",
        "[class*=contributor-bio]", "[class*=about-the-author]",
        "[class*=story-contributor]", "[class*=narration-contributor]",

        // Carousel thumbnail rails, which restate every image in the gallery at
        // postage-stamp size directly below the gallery itself.
        "[class*=thumbnail]", "[class*=thumbs-]", "[class*=-thumbs]",
        "[class*=splide__pagination]", "[class*=splide__arrows]",

        // Sidebars and end-of-article rails. On CMSs that wrap the whole page
        // in a single `<article>` these sit inside the extraction root, so a
        // How-To Geek piece ended with a tabbed "more reading" panel and six
        // thumbnails of unrelated posts.
        "[class*=sidebar]", "[class*=pinned-listing]", "[class*=display-card]",
        "[class*=article-tags]", "[class*=article-footer]", "[class*=article-credit]",

        // Interactive UI landmarks: menus, tab bars, toolbars and search.
        // `label` belongs with the already-removed form controls — CSS-only
        // widgets drive themselves with labels rather than buttons.
        "label", "[role=menu]", "[role=menuitem]", "[role=menubar]",
        "[role=tablist]", "[role=tab]", "[role=toolbar]", "[role=search]",
        "[role=alert]", "[role=status]", "[role=progressbar]",
    ].joined(separator: ",")

    static func extract(
        renderedHTML: String,
        sourceURL: URL,
        readability: MozillaReadabilityResult? = nil
    ) throws -> RenderedArticleExtraction {
        let document = try SwiftSoup.parse(renderedHTML, sourceURL.absoluteString)
        var metadata = try extractMetadata(document: document, sourceURL: sourceURL, readability: readability)
        let root = try selectRoot(document, readability: readability, sourceURL: sourceURL)
        let article = root.copy() as! Element
        if root.ownerDocument() !== document {
            try restoreHeadings(in: article, from: document)
            try restoreFigures(in: article, from: document)
        }
        try markCaptions(in: article, from: document)
        try removeScreenReaderText(article)
        try removeSiteParts(article)
        let isTextFirst = readability?.content == nil
        if isTextFirst {
            try removeWhatPrecedesTitle(article, title: metadata.title)
        }
        try removePageControls(article, sourceURL: sourceURL)
        try removeMarkedFurniture(article)
        try sanitize(article, sourceURL: sourceURL)
        try settleVideos(article)
        try settleHeaders(article)
        metadata.title = try removeLeadingTitleHeading(article, title: metadata.title, siteName: metadata.siteName)
        try removeFurniture(
            article,
            facts: HeaderFacts(
                title: metadata.title,
                author: metadata.author,
                siteName: metadata.siteName,
                hasDate: metadata.publishedRaw != nil,
                deck: metadata.deck,
                isTextFirst: isTextFirst
            ),
            sourceURL: sourceURL
        )
        try settleShapes(article)
        try settleInternalLinks(article, sourceURL: sourceURL)
        try addBlockIndices(article)

        let articleText = try article.text().trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSemanticMedia = !(try article.select("img,svg,video,audio,math,table").isEmpty())
        guard articleText.count >= 40 || hasSemanticMedia else {
            throw URLIngestionError.noExtractableContent
        }
        let isInteractive = try detectMeaningfulInteractivity(document, article: article)
        let firstImage = try article.select("img[src]").array().first(where: couldBeHero)?.attr("abs:src")

        let title = metadata.title
        let header = makeHeader(
            title: title,
            deck: metadata.deck.flatMap { repeatsOpening($0, of: articleText) ? nil : $0 },
            author: metadata.author,
            published: metadata.publishedRaw,
            siteName: metadata.siteName
        )
        let content = try article.outerHtml()
        let readerHTML = """
            <!doctype html>
            <html lang="\(escapeAttribute(metadata.language ?? "en"))">
            <head>
              <meta charset="utf-8">
              <meta name="viewport" content="width=device-width, initial-scale=1">
              <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: http: data: blob:; media-src https: http: data: blob:; font-src https: http: data:; style-src 'unsafe-inline'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'">
              <title>\(escapeHTML(title))</title>
              <style id="stower-reader-css">\(baseReaderCSS)</style>
            </head>
            <body><main id="stower-reader-document">\(header)<article id="stower-reader-article">\(content)</article></main></body>
            </html>
            """
        return RenderedArticleExtraction(
            title: title,
            canonicalURL: metadata.canonicalURL,
            author: metadata.author,
            publishedAt: metadata.publishedRaw.flatMap(parseDate),
            siteName: metadata.siteName,
            heroImageURL: metadata.heroImageURL ?? firstImage,
            readerHTML: readerHTML,
            plainText: articleText,
            isInteractive: isInteractive,
            warnings: []
        )
    }

    /// Whether an image in the article could stand as its lead image when
    /// the page names none. The first image is often not a picture at all:
    /// a title set as a graphic, a navigation image map, a spacer. Those say
    /// so in their markup, and blown up to the width of the page they are
    /// worse than no image.
    static func couldBeHero(_ image: Element) -> Bool {
        guard !image.hasAttr("usemap"), !image.hasAttr("ismap") else { return false }
        for (attribute, minimum) in [("width", 200), ("height", 100)] {
            let declared = (try? image.attr(attribute))?.trimmingCharacters(in: .whitespaces) ?? ""
            if let size = Int(declared), size < minimum {
                return false
            }
        }
        return true
    }

    /// Whether `deck` is just the start of the article. Pages without a
    /// standfirst get their first paragraph offered as one, and the reader
    /// then opened with the same paragraph twice.
    static func repeatsOpening(_ deck: String, of articleText: String) -> Bool {
        // Compared without punctuation: metadata has straight quotes where
        // the article has curly ones.
        let opening = comparableHeadingText(deck).prefix(64)
        guard opening.count >= 16 else { return false }
        return comparableHeadingText(String(articleText.prefix(1200))).contains(opening)
    }

    private struct Metadata {
        var title: String
        var deck: String?
        var canonicalURL: String?
        var author: String?
        var publishedRaw: String?
        var siteName: String?
        var heroImageURL: String?
        var language: String?
    }

    private static func extractMetadata(
        document: Document,
        sourceURL: URL,
        readability: MozillaReadabilityResult?
    ) throws -> Metadata {
        let jsonLD = try jsonLDMetadata(document)
        let articleHeading = nonEmpty(try? document.select("article h1,[itemprop~=articleBody] h1,main h1,h1").first()?.text())
        let host = sourceURL.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
        // A publisher in the page's data can be a company nobody has heard
        // of: Wikipedia's is "Wikimedia Foundation, Inc."
        let pageTitle = try document.title()
        let siteName = meta(document, "meta[property=og:site_name]")
            ?? ArticleMetadataCleanup.siteName(inTitle: pageTitle, host: host)
            ?? nonEmpty(readability?.siteName)
            ?? jsonLD.siteName
            ?? host
        let rawTitle = nonEmpty(readability?.title)
            ?? jsonLD.title
            ?? meta(document, "meta[property=og:title]")
            ?? meta(document, "meta[name=twitter:title]")
            ?? articleHeading
            ?? nonEmpty(try? document.title())
            ?? sourceURL.host
            ?? sourceURL.absoluteString
        let title = ArticleMetadataCleanup.title(
            rawTitle,
            siteName: siteName,
            host: sourceURL.host,
            headings: try document.select("h1").array().map { try $0.text() }
        )
        // The page's own spelling has the curly quotes its data leaves out.
        let pageHeadings = try document.select("h1, h2").array().map { cleanText(try $0.text()) }
        let printed = pageHeadings.first { $0.filter(\.isLetter) == title.filter(\.isLetter) && $0.count == title.count }
        return Metadata(
            title: try printed ?? headline(of: document, title: title, siteName: siteName) ?? title,
            deck: ArticleMetadataCleanup.deck(readability?.excerpt)
                ?? ArticleMetadataCleanup.deck(jsonLD.deck)
                ?? ArticleMetadataCleanup.deck(
                    try? document.select("[class*=dek],[class*=deck],[class*=standfirst],[itemprop=description]").first()?.text()
                )
                ?? ArticleMetadataCleanup.deck(meta(document, "meta[property=og:description]")),
            canonicalURL: nonEmpty(try? document.select("link[rel=canonical]").first()?.attr("abs:href"))
                ?? meta(document, "meta[property=og:url]"),
            author: try ArticleMetadataCleanup.byline(readability?.byline)
                ?? ArticleMetadataCleanup.byline(jsonLD.author)
                ?? ArticleMetadataCleanup.byline(meta(document, "meta[name=author]"))
                ?? ArticleMetadataCleanup.byline(meta(document, "meta[property=article:author]"))
                ?? ArticleMetadataCleanup.byline(
                    try? document.select("[rel=author],[itemprop=author],[class*=byline]").first()?.text()
                )
                ?? ArticleMetadataCleanup.byline(firstOutsideComments(".author", in: document)?.text()),
            publishedRaw: try (isWiki(document) ? jsonLD.modified : nil)
                ?? nonEmpty(readability?.publishedTime)
                ?? jsonLD.published
                ?? meta(document, "meta[property=article:published_time]")
                ?? meta(document, "meta[name=date]")
                ?? nonEmpty(try? document.select("time[datetime]").first()?.attr("datetime"))
                ?? visibleDate(document),
            siteName: siteName,
            heroImageURL: jsonLD.image
                ?? metaAbsolute(document, "meta[property=og:image]", sourceURL: sourceURL)
                ?? metaAbsolute(document, "meta[name=twitter:image]", sourceURL: sourceURL),
            language: nonEmpty(readability?.language)
                ?? nonEmpty(try? document.select("html[lang]").first()?.attr("lang"))
        )
    }

    private static func firstOutsideComments(_ selector: String, in document: Document) throws -> Element? {
        try document.select(selector).array().first { element in
            var current: Element? = element
            while let node = current {
                if "\(try node.className()) \(node.id())".lowercased().contains("comment") {
                    return false
                }
                current = node.parent()
            }
            return true
        }
    }

    /// The date printed on the page, when its data has none.
    private static func visibleDate(_ document: Document) throws -> String? {
        guard let element = try firstOutsideComments(".published, .entry-date, .post-date, .posted-on, .date", in: document)
        else { return nil }
        return try [element.attr("title"), element.attr("content"), element.text()].first { parseDate($0) != nil }
    }

    private struct JSONLDMetadata {
        var title: String?
        var deck: String?
        var author: String?
        var published: String?
        var modified: String?
        var siteName: String?
        var image: String?
    }

    /// A wiki gives the day a page was created, which can be decades before
    /// any of what it says now was written.
    private static func isWiki(_ document: Document) -> Bool {
        meta(document, "meta[name=generator]")?.hasPrefix("MediaWiki") == true
    }

    private static func jsonLDMetadata(_ document: Document) throws -> JSONLDMetadata {
        for script in try document.select("script[type=application/ld+json]") {
            guard let data = try script.html().data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data)
            else { continue }
            let candidates: [[String: Any]]
            if let object = json as? [String: Any] {
                candidates = (object["@graph"] as? [[String: Any]] ?? []) + [object]
            } else if let array = json as? [[String: Any]] {
                candidates = array
            } else { continue }
            for object in candidates where isArticleType(object["@type"]) {
                let author: String?
                if let value = object["author"] as? String {
                    author = value
                } else if let value = object["author"] as? [String: Any] {
                    author = value["name"] as? String
                } else if let values = object["author"] as? [[String: Any]] {
                    author = values.compactMap { $0["name"] as? String }.joined(separator: ", ")
                } else {
                    author = nil
                }
                let image: String?
                if let value = object["image"] as? String {
                    image = value
                } else if let value = object["image"] as? [String: Any] {
                    image = value["url"] as? String
                } else {
                    image = (object["image"] as? [String])?.first
                }
                return JSONLDMetadata(
                    title: nonEmpty(object["headline"] as? String) ?? nonEmpty(object["name"] as? String),
                    deck: nonEmpty(object["description"] as? String),
                    author: nonEmpty(author),
                    published: nonEmpty(object["datePublished"] as? String),
                    modified: nonEmpty(object["dateModified"] as? String),
                    siteName: (object["publisher"] as? [String: Any])?["name"] as? String,
                    image: image
                )
            }
        }
        return JSONLDMetadata()
    }

    private static func isArticleType(_ value: Any?) -> Bool {
        let types = (value as? [String]) ?? (value as? String).map { [$0] } ?? []
        return types.contains { $0.localizedCaseInsensitiveContains("article") || $0 == "NewsArticle" }
    }

    private static func selectRoot(
        _ document: Document,
        readability: MozillaReadabilityResult?,
        sourceURL: URL
    ) throws -> Element {
        let semantic = try document.select("article,[itemprop~=articleBody]").array()
        let fallback = try document.select("main,[role=main],body").array()
        let readableNeedle = readability?.textContent
            .map(normalizedText)
            .map { String($0.prefix(180)) }
        if let readableNeedle, readableNeedle.count >= 40,
           let reconciled = semantic.max(by: {
               semanticOverlap($0, readableNeedle) < semanticOverlap($1, readableNeedle)
           }),
           semanticOverlap(reconciled, readableNeedle) >= 0.7 {
            return reconciled
        }
        if let content = readability?.content,
           let readabilityDocument = try? SwiftSoup.parseBodyFragment(content, sourceURL.absoluteString),
           let readabilityBody = readabilityDocument.body(),
           ((try? readabilityBody.text().count) ?? 0) >= 40 {
            return try described(in: document, unlike: readabilityBody) ?? readabilityBody
        }
        let candidates = semantic.isEmpty ? fallback : semantic
        return candidates.max { ((try? score($0)) ?? -.infinity) < ((try? score($1)) ?? -.infinity) }
            ?? document.body()
            ?? document
    }

    /// The passage that opens with the page's description of itself, when
    /// `readable` lacks those words and has less to read.
    ///
    /// Beside a post of a paragraph or two, Readability can take the box in
    /// the margin for the article. A description that is the start of the
    /// post says otherwise; one that is a summary above an article does not,
    /// because the article has more to read.
    private static func described(in document: Document, unlike readable: Element) throws -> Element? {
        let description = meta(document, "meta[property=og:description]") ?? meta(document, "meta[name=description]") ?? ""
        let opening = String(comparableHeadingText(description).prefix(64))
        guard opening.count >= 40, try !comparableHeadingText(readable.text()).contains(opening) else { return nil }
        let passage = try document.select("body p").array().first { try comparableHeadingText($0.text()).contains(opening) }?.parent()
        guard let passage, passage.tagName() != "body", try proseLength(passage) > proseLength(readable) else { return nil }
        return passage
    }

    /// Removes the article's own headline when it only repeats the title.
    ///
    /// The reader page opens with a header of its own, so an `<h1>` at the
    /// top of the article saying the same thing showed the title twice. The
    /// reader document drops that heading (`removeLeadingTitleRepeat`); doing
    /// the same here also keeps the page's block numbers in step with the
    /// document's, which reading position and listening both rely on.
    ///
    /// Returns the title to print. A publisher often writes one headline for
    /// search results and another for the page; the one on the page is the
    /// one that was read, so it wins and is shown once.
    private static func removeLeadingTitleHeading(_ article: Element, title: String, siteName: String?) throws -> String {
        guard let heading = try article.select("h1").first() else { return title }
        let text = cleanText(try heading.text())
        let isTitle = comparableHeadingText(text) == comparableHeadingText(title)
        let isHeadline = text.count <= 200
            && text.split(separator: " ").count >= 4
            && comparableHeadingText(text) != comparableHeadingText(siteName ?? "")
        guard !text.isEmpty, isTitle || isHeadline else { return title }
        // Only at the top: a later heading that echoes the title is prose.
        // A paper can have a notice above its title, but not a first section.
        let paragraphs = try article.select("p, h1").array().prefix { $0 !== heading }.count
        let articleText = cleanText(try article.text())
        guard let range = articleText.range(of: text),
              articleText.distance(from: articleText.startIndex, to: range.lowerBound) <= (isTitle && paragraphs <= 1 ? 600 : 120)
        else { return title }
        try heading.remove()
        return isTitle || comparableHeadingText(title).hasPrefix(comparableHeadingText(text)) ? title : text
    }

    /// Keeps the lead image and standfirst of the article's own `<header>`
    /// and drops the rest of it.
    ///
    /// The reader draws the title, byline and date itself, and its styles
    /// hide any other `<header>`. Publishers put the lead photo in there
    /// too, so it was saved and then never shown.
    private static func settleHeaders(_ article: Element) throws {
        let articleLength = try article.text().count
        for header in try article.select("header").array() {
            let length = try header.text().count
            // The heading of a section, or a page that is one big header.
            guard try !header.select("h1, time").isEmpty(), length <= 1000, length * 2 <= articleLength else {
                try header.tagName("div")
                continue
            }
            let captions = try header.select("[class*=caption]").array()
            var caption = try captions.first { !$0.hasAncestor(matching: ["figure"]) }?.text() ?? ""
            for element in try header.select("figure, picture, img, video, p, h2").array()
            where !element.hasAncestor(matching: ["figure", "picture"]) {
                switch element.tagName().lowercased() {
                case "p", "h2":
                    let isByline = try !element.select("time, [rel=author], [class*=byline], [class*=author], [class*=date]").isEmpty()
                    if !isByline, try element.text().count >= 40 {
                        try header.before(element)
                    }
                case "picture", "img":
                    guard let image = try element.select("img").first(), couldBeHero(image),
                          !isLikelyAvatarImage(combined: try image.className().lowercased(), width: nil, height: nil)
                    else { continue }
                    let figure = Element(try Tag.valueOf("figure"), header.getBaseUri())
                    try header.before(figure)
                    try figure.appendChild(element)
                    if !caption.isEmpty, caption.count <= 300 {
                        try figure.appendElement("figcaption").text(caption)
                        caption = ""
                    }
                default:
                    try header.before(element)
                }
            }
            try header.remove()
        }
    }

    private static func semanticOverlap(_ element: Element, _ needle: String) -> Double {
        let haystack = normalizedText((try? element.text()) ?? "")
        if haystack.contains(needle) {
            return 1
        }
        let words = Set<String>(needle.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.count > 3 })
        guard !words.isEmpty else { return 0 }
        let haystackWords = Set<String>(haystack.split(whereSeparator: \.isWhitespace).map(String.init))
        return Double(words.intersection(haystackWords).count) / Double(words.count)
    }

    static func normalizedText(_ value: String) -> String {
        value.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func score(_ element: Element) throws -> Double {
        let text = try element.text()
        guard text.count > 0 else { return -.infinity }
        let paragraphCount = try element.select("p").count
        let commaCount = text.filter { $0 == "," }.count
        let linkText = try element.select("a").array().reduce(0) { $0 + ((try? $1.text().count) ?? 0) }
        let linkDensity = Double(linkText) / Double(max(text.count, 1))
        return (Double(text.count) + Double(paragraphCount * 120 + commaCount * 8)) * (1 - min(linkDensity, 0.95))
    }

    private static func sanitize(_ root: Element, sourceURL: URL) throws {
        try removeFormDrivenWidgets(root)
        // `name` is how older pages mark the place a link leads to.
        for anchor in try root.select("a[name]:not([id])").array() {
            try anchor.attr("id", anchor.attr("name"))
        }
        for block in try root.select("[class*=post-header], [class*=entry-header], [class*=article-header]").array()
        where try block.parent() != nil && !(block.select("h1").isEmpty()) {
            try keepLeadPhoto(of: block)
        }
        try keepLargeThumbnails(root, sourceURL: sourceURL)
        for element in try root.select(removalSelector).array() {
            if try holdsArticle(element, in: root) {
                try element.tagName("div")
            } else {
                try element.remove()
            }
        }
        try settleGraphicSizes(root)
        try root.select("script,style,link,meta,base,object,embed,canvas,noscript,template").remove()
        try root.select("svg script,svg foreignObject,svg animate,svg set").remove()

        // A player its script never filled in is an empty box.
        try root.select("iframe:not([src])").remove()
        for iframe in try root.select("iframe[src]").array() {
            let url = try iframe.attr("abs:src")
            let launcher = Element(try Tag.valueOf("p"), sourceURL.absoluteString)
            try launcher.addClass("stower-embed-launcher")
            if isSafeURL(url, allowDataImage: false) {
                let link = Element(try Tag.valueOf("a"), sourceURL.absoluteString)
                try link.attr("href", url)
                try link.text(embedLabel(url))
                try launcher.appendChild(link)
            }
            try iframe.replaceWith(launcher)
        }

        for element in try root.getAllElements().array() {
            for attribute in element.getAttributes()?.asList() ?? [] {
                let name = attribute.getKey().lowercased()
                if name.hasPrefix("on") || name == "style" || name == "srcdoc" || name == "nonce"
                    || name.hasPrefix("data-") && name != "data-block-index" {
                    try element.removeAttr(attribute.getKey())
                    continue
                }
                if ["href", "src", "poster", "cite", "xlink:href"].contains(name) {
                    let absolute = try element.attr("abs:\(attribute.getKey())")
                    let value = absolute.isEmpty ? attribute.getValue() : absolute
                    if isSafeURL(value, allowDataImage: name == "src") {
                        try element.attr(attribute.getKey(), value)
                    } else {
                        try element.removeAttr(attribute.getKey())
                    }
                }
            }
            if element.tagName() == "a" {
                try element.attr("rel", "noopener noreferrer")
                try element.attr("target", "_blank")
            }
        }
        try root.select("img[width=1],img[height=1]").remove()
        try unwrapMediaOnlyLists(root)
        try removeDuplicateImages(root)
    }

    /// Replaces `<ul>`/`<ol>` galleries with their media, in place.
    ///
    /// This mirrors `mediaGalleryBlocks` in the block parser, and has to exist
    /// separately because the two feed different things: the parser builds the
    /// `ReaderDocument` used for listening, search and AI, while *this* HTML is
    /// what the reader actually renders for a captured article. Fixing only the
    /// parser left galleries still displaying as bulleted lists of photo
    /// credits, which is what the reader shows on screen.
    private static func unwrapMediaOnlyLists(_ root: Element) throws {
        for list in try root.select("ul, ol").array() {
            let items = try list.select("> li").array()
            guard !items.isEmpty else { continue }

            var mediaNodes = [Element]()
            var isGallery = true
            for item in items {
                let media = try item.select("figure, picture, img, video").array()
                let prose = item.copy() as! Element
                try prose.select("figure, picture, img, video, figcaption, small, cite").remove()
                let proseText = cleanText((try? prose.text()) ?? "")

                if media.isEmpty {
                    if !proseText.isEmpty {
                        isGallery = false
                        break
                    }
                    continue
                }
                if proseText.count > 40 {
                    isGallery = false
                    break
                }
                for node in media where !node.hasAncestor(matching: ["figure", "picture"]) {
                    mediaNodes.append(node)
                }
            }

            guard isGallery, !mediaNodes.isEmpty else { continue }
            for node in mediaNodes {
                try list.before(try node.outerHtml())
            }
            try list.remove()
        }
    }

    /// Where the capture records the size, in points, that the page showed a
    /// graphic at: `20x20`, or `0x0` for one it was not showing.
    static let renderedSizeAttribute = "data-stower-size"

    /// The largest side of something that is an icon and not an illustration.
    static let largestIconSide = 64.0

    /// Gives each graphic the size the page showed it at, and drops the
    /// page's own icons.
    ///
    /// Sites size their icons with their style sheet, which the reader page
    /// does not have. An inline SVG without a size of its own then fills the
    /// width of the page: an Ars Technica article opened with a 20-point
    /// section icon as wide as the text, followed by its settings buttons.
    private static func settleGraphicSizes(_ root: Element) throws {
        for graphic in try root.select("svg, img[\(renderedSizeAttribute)]").array() {
            let isDrawing = graphic.tagName().lowercased() == "svg"
            // Part of a larger drawing, or of an equation, which is sized in
            // the text's own units.
            let declaredWidth = try graphic.attr("width")
            if isDrawing, graphic.hasAncestor(matching: ["svg", "mjx-container"]) || declaredWidth.hasSuffix("ex") {
                continue
            }
            let shown = size(try graphic.attr(renderedSizeAttribute), separator: "x")
            if let shown, shown.width > 0, shown.height > 0 {
                if max(shown.width, shown.height) <= largestIconSide,
                   !graphic.hasAncestor(matching: ["p", "li", "td", "th", "dd", "figure"]) {
                    try graphic.remove()
                    continue
                }
                try graphic.attr("width", String(Int(shown.width.rounded(.up))))
                try graphic.attr("height", String(Int(shown.height.rounded(.up))))
            } else if isDrawing {
                // Charts are labelled; an icon is only shapes.
                if shown != nil, try graphic.select("text, image").isEmpty() {
                    try graphic.remove()
                } else if !graphic.hasAttr("width"),
                          let drawn = size(try graphic.attr("viewBox"), separator: " ") {
                    try graphic.attr("width", String(Int(drawn.width.rounded(.up))))
                }
            }
        }
    }

    /// The last two numbers of `text`: a `20x20`, or a `viewBox`.
    private static func size(_ text: String, separator: Character) -> CGSize? {
        let numbers = text
            .split { $0 == separator || $0 == "," || $0.isWhitespace }
            .compactMap { Double($0) }
        guard numbers.count >= 2, numbers.allSatisfy({ $0.isFinite && abs($0) < 100_000 }) else { return nil }
        return CGSize(width: numbers[numbers.count - 2], height: numbers[numbers.count - 1])
    }

    /// Drops repeats of an image already present earlier in the article.
    /// The first one keeps its place and takes the largest copy.
    ///
    /// Galleries emit each photo twice — once in the carousel and once in the
    /// thumbnail rail — differing only by the resize parameters in the query
    /// string, so the reader showed every gallery twice: full size, then
    /// postage-stamp size.
    private static func removeDuplicateImages(_ root: Element) throws {
        var seen = [String: Element]()
        for image in try root.select("img").array() {
            let absolute = (try? image.attr("abs:src")) ?? ""
            let source = absolute.isEmpty ? ((try? image.attr("src")) ?? "") : absolute
            guard !source.isEmpty else { continue }

            let key = mediaIdentity(source)
            if let first = seen[key] {
                if declaredArea(image) > declaredArea(first) {
                    for name in ["src", "width", "height"] {
                        try first.attr(name, try image.attr(name))
                    }
                }
                // Take the enclosing figure/picture with it so no empty
                // wrapper (or orphaned caption) is left on the page.
                var target: Element = image
                var ancestor = image.parent()
                while let current = ancestor, ["figure", "picture"].contains(current.tagName().lowercased()) {
                    target = current
                    ancestor = current.parent()
                }
                try target.remove()
            } else {
                seen[key] = image
            }
        }
    }

    private static func declaredArea(_ image: Element) -> Int {
        let sides = ["width", "height"].map { (try? image.attr($0)).flatMap(Int.init) ?? 0 }
        return sides.allSatisfy { (1...100_000).contains($0) } ? sides[0] * sides[1] : 0
    }

    /// Removes quiz / poll / survey widgets whole, rather than leaving their
    /// contents stranded once the form controls are stripped.
    ///
    /// These are commonly built as pure CSS: a bank of `<input type="radio">`
    /// plus one `display:none` panel per state, revealed with `:checked`
    /// sibling selectors. Removing just the inputs (as the generic form
    /// cleanup does) stranded every panel — on one How-To Geek article that
    /// meant all eight questions, each followed by *both* its "Correct!" and
    /// its "Not quite" explanation, dumped into the middle of the piece.
    ///
    /// A radio/checkbox group is a reliable marker because article prose does
    /// not contain one. The widget root is the lowest ancestor holding the
    /// whole group, and it is only removed when it is a minority of the
    /// article — so a page that legitimately *is* a form is left intact rather
    /// than emptied.
    private static func removeFormDrivenWidgets(_ root: Element) throws {
        let controls = try root.select("input[type=radio], input[type=checkbox]").array()
        guard controls.count >= 4 else { return }

        let rootTextLength = ((try? root.text().count) ?? 0)
        var removed = Set<String>()

        for control in controls {
            var node = control.parent()
            var widget: Element?
            while let current = node, current !== root {
                let count = ((try? current.select("input[type=radio], input[type=checkbox]").count) ?? 0)
                if count >= 4 {
                    widget = current
                    break
                }
                node = current.parent()
            }
            guard let widget else { continue }

            let identifier = ObjectIdentifier(widget).debugDescription
            guard !removed.contains(identifier) else { continue }

            // Never let this eat the article itself.
            let widgetTextLength = ((try? widget.text().count) ?? 0)
            guard rootTextLength == 0 || Double(widgetTextLength) < Double(rootTextLength) * 0.6 else {
                continue
            }
            removed.insert(identifier)
            try widget.remove()
        }
    }

    /// Block-level elements that correspond one-to-one with `ReaderBlock`
    /// cases produced by the block parser.
    ///
    /// `li` is deliberately absent and `ul`/`ol` present: the parser emits a
    /// single `.list` block per list, so indexing each item made every index
    /// after a list disagree with the document by the item count. `svg`,
    /// `details` and `math` are absent because the parser emits nothing for
    /// them, which shifted things the other way.
    private static let blockIndexSelector = [
        "h1", "h2", "h3", "h4", "h5", "h6", "p", "ul", "ol", "dl",
        "blockquote", "pre", "figure", "table", "video", "audio",
        ".stower-embed-launcher",
    ].joined(separator: ",")

    /// Numbers the article's blocks so the reader can highlight and scroll to
    /// them by index.
    ///
    /// This index space has to agree with the order of `ReaderDocument.blocks`,
    /// because listening highlights by document block position while the page
    /// on screen is this HTML. Two rules keep them in step:
    ///
    ///   * Only the outermost element of a nested run is numbered. A
    ///     `<blockquote>` containing `<p>` is one block, not two, and a `<ul>`
    ///     is one block, not one per `<li>`.
    ///   * Elements with neither text nor media are skipped, matching the
    ///     parser dropping empty blocks.
    private static func addBlockIndices(_ root: Element) throws {
        let candidates = try root.select(blockIndexSelector).array()
        let candidateIDs = Set(candidates.map(ObjectIdentifier.init))

        var index = 0
        for element in candidates {
            var ancestor = element.parent()
            var isNested = false
            while let current = ancestor, current !== root {
                if candidateIDs.contains(ObjectIdentifier(current)) {
                    isNested = true
                    break
                }
                ancestor = current.parent()
            }
            if isNested { continue }

            let hasText = !(((try? element.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let hasMedia = !((try? element.select("img,picture,video,audio,iframe").isEmpty()) ?? true)
            guard hasText || hasMedia else { continue }

            try element.attr("data-block-index", String(index))
            index += 1
        }
    }

    /// Whether the page contains content the structured reader genuinely
    /// cannot represent, in which case the article is stored as `.webView` and
    /// opens as the raw archived page.
    ///
    /// This is a heavy call: `.webView` articles get no reader typography, no
    /// theme, and are laid out at the width they were captured at — so on a
    /// phone they arrive as a shrunken desktop page with all the site's own
    /// chrome. It must therefore be reserved for pages that would be
    /// *destroyed* by structured rendering, not merely pages that contain some
    /// embedded media.
    ///
    /// `iframe`, `video` and `audio` used to force `.webView`, which was much
    /// too broad — an ordinary essay with two embedded videos is still an
    /// ordinary essay, and practically every modern article carries an iframe
    /// somewhere. The structured reader already renders `.video` and `.embed`
    /// blocks natively, so those are representable and no longer count.
    ///
    /// Nor does a long article with a chart in it: its words are what was
    /// saved, and the page as it was is still one tap away.
    private static func detectMeaningfulInteractivity(_ document: Document, article: Element) throws -> Bool {
        let prose = try units(in: article).filter(\.isProse)
        if prose.count >= 12, prose.reduce(0, { $0 + $1.text.count }) >= 3000 {
            return false
        }
        // Canvas and model-viewer have no structured equivalent at all.
        if !(try document.select("canvas,model-viewer").isEmpty()) {
            return true
        }
        // Scripted or animated SVG — an interactive chart or simulation, as
        // opposed to the icon SVGs every site ships.
        if !(try document.select(animatedSVGSelector).isEmpty()) {
            return true
        }
        // Data-visualisation toolkits. Restricted to charting libraries;
        // `addEventListener('pointer` used to be a trigger here and matched
        // the bundled JS of essentially every site with a carousel.
        let scripts = try document.select("script").array()
        return scripts.contains { script in
            let source = ((try? script.attr("src")) ?? "") + script.data()
            return visualizationLibraryHints.contains { source.localizedCaseInsensitiveContains($0) }
        }
    }

    private static let animatedSVGSelector = [
        "svg [onclick]", "svg script", "svg animate", "svg animateTransform",
        "svg animateMotion", "svg set", "svg[role=application]",
    ].joined(separator: ",")

    private static let visualizationLibraryHints = [
        "d3.js", "d3.min.js", "/d3/", "three.js", "three.min.js", "chart.js",
        "chartjs", "highcharts", "plotly", "vega", "observablehq", "webgl",
    ]

    private static func makeHeader(title: String, deck: String?, author: String?, published: String?, siteName: String?) -> String {
        let site = siteName.map { "<p class=\"stower-site\">\(escapeHTML($0))</p>" } ?? ""
        let deckHTML = deck.map { "<p class=\"stower-deck\">\(escapeHTML($0))</p>" } ?? ""
        let byline = author.map { "<span class=\"stower-byline\">\(escapeHTML($0))</span>" } ?? ""

        // `published` is the raw metadata string, which is normally an ISO
        // timestamp. Printing it verbatim put "2026-07-23T14:05:24-04:00" under
        // the headline of every captured article. Keep the machine-readable
        // value in the `datetime` attribute and show a human date.
        let date: String = published.map { raw in
            let display = parseDate(raw).map {
                $0.formatted(date: .abbreviated, time: .omitted)
            } ?? raw
            return "<time datetime=\"\(escapeAttribute(raw))\">\(escapeHTML(display))</time>"
        } ?? ""

        // Separate byline and date so they don't run together as one string.
        let meta = [byline, date].filter { !$0.isEmpty }.joined(separator: " &middot; ")
        let metaHTML = meta.isEmpty ? "" : "<p class=\"stower-meta\">\(meta)</p>"

        // `-1`, not `0`: the body's first block is also index 0, and
        // `querySelector` returns the first match in document order — so
        // highlighting or restoring to block 0 landed on the title instead of
        // the opening paragraph. The reader runtime already treats negative
        // indices as "not a body block", and the structured builder uses the
        // same convention for its header.
        return "<header class=\"stower-header\">\(site)<h1 data-block-index=\"-1\">\(escapeHTML(title))</h1>\(deckHTML)\(metaHTML)</header>"
    }

    private static func meta(_ document: Document, _ selector: String) -> String? {
        nonEmpty(try? document.select(selector).first()?.attr("content"))
    }

    private static func metaAbsolute(_ document: Document, _ selector: String, sourceURL: URL) -> String? {
        guard let raw = meta(document, selector) else { return nil }
        return URL(string: raw, relativeTo: sourceURL)?.absoluteURL.absoluteString
    }

    private static func isSafeURL(_ value: String, allowDataImage: Bool) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased() else { return false }
        if ["http", "https", "mailto"].contains(scheme) {
            return true
        }
        return allowDataImage && scheme == "data" && value.lowercased().hasPrefix("data:image/")
    }

    private static func escapeHTML(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func escapeAttribute(_ value: String) -> String { escapeHTML(value) }

    private static let baseReaderCSS = """
        :root { color-scheme: light dark; }
        * { box-sizing: border-box; }
        body { margin: 0; background: transparent; color: inherit; }
        #stower-reader-document { width: min(100% - 32px, 820px); margin: 0 auto; padding: 48px 0 96px; }
        img, picture, video, svg { max-width: 100%; height: auto; }
        figure { margin-inline: 0; } figcaption { opacity: .72; }
        table { display: block; max-width: 100%; overflow-x: auto; border-collapse: collapse; }
        th, td { padding: .45em .6em; border: 1px solid currentColor; }
        pre { overflow-x: auto; white-space: pre; } code, pre { font-family: ui-monospace, monospace; }
        blockquote { margin-inline: 0; padding-inline-start: 1em; border-inline-start: 3px solid currentColor; }
        .stower-header { margin-bottom: 2.5em; } .stower-site { opacity: .65; }
        .stower-deck { font-size: 1.15em; opacity: .8; } .stower-meta { opacity: .7; }
        .stower-embed-launcher { padding: 1em; border: 1px solid currentColor; border-radius: .5em; }
        """
}
