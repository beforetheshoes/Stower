import Foundation
import SwiftSoup

/// The title Mozilla Readability gives a page, worked out without running it.
///
/// A capture runs Readability inside the rendered page and titles the
/// article with its answer. An article's text can be saved before that, from
/// HTML that was never rendered, and it should carry the same title: one
/// that changes a few seconds after the article is listed reads as a
/// different article arriving. This follows Readability's own rules
/// (`_getJSONLD`, `_getArticleMetadata` and `_getArticleTitle` in the bundled
/// `Readability.js`) so the two agree.
enum ReadabilityTitle {
    static func title(in document: Document) -> String? {
        let pageTitle = articleTitle(in: document)
        let title = structuredTitle(in: document, pageTitle: pageTitle)
            ?? metaTitle(in: document)
            ?? pageTitle
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Structured data

    private static func isArticle(_ object: [String: Any]) -> Bool {
        guard let type = object["@type"] as? String else { return false }
        return type.contains(
            /^Article|AdvertiserContentArticle|NewsArticle|AnalysisNewsArticle|AskPublicNewsArticle|BackgroundNewsArticle|OpinionNewsArticle|ReportageNewsArticle|ReviewNewsArticle|Report|SatiricalArticle|ScholarlyArticle|MedicalScholarlyArticle|SocialMediaPosting|BlogPosting|LiveBlogPosting|DiscussionForumPosting|TechArticle|APIReference$/
        )
    }

    /// The title from the first block of schema.org article data. Only the
    /// first such block counts, even when it names no title.
    private static func structuredTitle(in document: Document, pageTitle: String) -> String? {
        let scripts = (try? document.select("script[type=application/ld+json]").array()) ?? []
        for script in scripts {
            guard let data = try? script.html().data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data)
            else { continue }
            var parsed: [String: Any]
            if let array = json as? [[String: Any]] {
                guard let article = array.first(where: isArticle) else { continue }
                parsed = article
            } else if let object = json as? [String: Any] {
                parsed = object
            } else {
                continue
            }
            guard isSchemaDotOrg(parsed["@context"]) else { continue }
            if parsed["@type"] == nil, let graph = parsed["@graph"] as? [[String: Any]] {
                guard let article = graph.first(where: isArticle) else { continue }
                parsed = article
            }
            guard isArticle(parsed) else { continue }

            let name = parsed["name"] as? String
            let headline = parsed["headline"] as? String
            if let name, let headline, name != headline {
                // Some sites put their own name in `name` and the article's
                // in `headline`; whichever resembles the page title wins.
                let nameMatches = similarity(name, pageTitle) > 0.75
                let headlineMatches = similarity(headline, pageTitle) > 0.75
                return headlineMatches && !nameMatches ? headline : name
            }
            return name ?? headline
        }
        return nil
    }

    private static func isSchemaDotOrg(_ context: Any?) -> Bool {
        let pattern = /^https?:\/\/schema\.org\/?$/
        if let context = context as? String {
            return context.contains(pattern)
        }
        if let context = context as? [String: Any], let vocabulary = context["@vocab"] as? String {
            return vocabulary.contains(pattern)
        }
        return false
    }

    /// How much of `second`'s wording `first` shares, from 0 to 1.
    static func similarity(_ first: String, _ second: String) -> Double {
        func tokens(_ text: String) -> [String] {
            text.lowercased().split(separator: /\W+/).map(String.init)
        }
        let firstTokens = tokens(first)
        let secondTokens = tokens(second)
        guard !firstTokens.isEmpty, !secondTokens.isEmpty else { return 0 }
        let unshared = secondTokens.filter { !firstTokens.contains($0) }
        let unsharedLength = unshared.joined(separator: " ").count
        return 1 - Double(unsharedLength) / Double(secondTokens.joined(separator: " ").count)
    }

    // MARK: - Meta tags

    private static func metaTitle(in document: Document) -> String? {
        var values = [String: String]()
        let propertyPattern = /\s*(article|dc|dcterm|og|twitter)\s*:\s*(author|creator|description|published_time|title|site_name)\s*/
            .ignoresCase()
        let namePattern = /^\s*(?:(dc|dcterm|og|twitter|parsely|weibo:(article|webpage))\s*[-\.:]\s*)?(author|creator|pub-date|description|title|site_name)\s*$/
            .ignoresCase()
        for element in (try? document.select("meta").array()) ?? [] {
            guard let content = try? element.attr("content"), !content.isEmpty else { continue }
            let property = (try? element.attr("property")) ?? ""
            let name = (try? element.attr("name")) ?? ""
            if let match = property.firstMatch(of: propertyPattern) {
                let key = String(match.0).lowercased().filter { !$0.isWhitespace }
                values[key] = content.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if name.contains(namePattern) {
                let key = name.lowercased().filter { !$0.isWhitespace }.replacingOccurrences(of: ".", with: ":")
                values[key] = content.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let order = [
            "dc:title", "dcterm:title", "og:title", "weibo:article:title", "weibo:webpage:title",
            "title", "twitter:title", "parsely-title",
        ]
        return order.lazy.compactMap { values[$0] }.first { !$0.isEmpty }
    }

    // MARK: - The page's own title

    private static let separators = #"\|\-–—\\\/>»"#

    private static func wordCount(_ text: String) -> Int {
        // As JavaScript's `split(/\s+/)` counts: an empty string is one word.
        text.split(separator: /\s+/, omittingEmptySubsequences: false).count
    }

    /// The `<title>`, with the site's name taken off it where it has one.
    static func articleTitle(in document: Document) -> String {
        let original = ((try? document.title()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var current = original
        var hadHierarchicalSeparators = false
        // swiftlint:disable:next force_try
        let separator = try! Regex("\\s[\(separators)]\\s")

        if current.contains(separator) {
            hadHierarchicalSeparators = current.contains(/\s[\\\/>»]\s/)
            if let last = original.matches(of: separator).last {
                current = String(original[..<last.range.lowerBound])
            }
            // Too short: the site's name came first, so drop that instead.
            if wordCount(current) < 3 {
                // swiftlint:disable:next force_try
                let leading = try! Regex("^[^\(separators)]*[\(separators)]")
                current = original.replacing(leading, with: "", maxReplacements: 1)
            }
        } else if current.contains(": ") {
            let headings = (try? document.select("h1,h2").array()) ?? []
            let matchesHeading = headings.contains {
                (try? $0.text(trimAndNormaliseWhitespace: false))?
                    .trimmingCharacters(in: .whitespacesAndNewlines) == current
            }
            if !matchesHeading, let lastColon = original.lastIndex(of: ":"),
               let firstColon = original.firstIndex(of: ":") {
                current = String(original[original.index(after: lastColon)...])
                if wordCount(current) < 3 {
                    current = String(original[original.index(after: firstColon)...])
                } else if wordCount(String(original[..<firstColon])) > 5 {
                    current = original
                }
            }
        } else if current.count > 150 || current.count < 15 {
            let headings = (try? document.select("h1").array()) ?? []
            if headings.count == 1, let text = try? headings[0].text() {
                current = text
            }
        }

        current = current
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(/\s{2,}/, with: " ")
        let words = wordCount(current)
        if words <= 4,
           !hadHierarchicalSeparators
            || words != wordCount(original.replacing(separator, with: "")) - 1 {
            current = original
        }
        return current
    }
}
