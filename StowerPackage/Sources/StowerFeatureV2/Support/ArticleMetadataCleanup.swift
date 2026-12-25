import Foundation

/// Tidies what a page says about itself before the reader prints it above
/// the article. Page metadata is written for search results and browser
/// tabs, so a title carries the site's name, and a byline is often the text
/// of the whole strip it sits in.
enum ArticleMetadataCleanup {
    /// What stands between a headline and the name of the site. A bar needs
    /// no space around it; the others are punctuation without one.
    private static let separator = "(?:\\s+(?:[\\-–—·»›«‹•:~/⋆★]|//|::)\\s+|\\s*\\|\\s*)"

    /// The title without the site's name, or its section, on either end.
    static func title(_ raw: String, siteName: String?, host: String?, headings: [String]) -> String {
        let pageHeadings: Set<String> = Set(headings.map { comparableHeadingText($0) }).subtracting([""])
        let site: String = comparableHeadingText(siteName ?? "")
        let names: Set<String> = Set(([siteName ?? ""] + hostLabels(host)).map(nameKey)).subtracting([""])
        var title = raw
        // "Grid layout - CSS | MDN" has two to take off.
        for _ in 0..<2 {
            guard let separator = title.range(of: "\(separator)(?!.*\(separator))", options: .regularExpression) else { break }
            let head = String(title[..<separator.lowerBound])
            let comparableHead: String = comparableHeadingText(head)
            let last = String(title[separator.upperBound...])
            let tail: String = comparableHeadingText(last)
            if tail.isEmpty || comparableHead.isEmpty { break }
            // "Aeon Essays" is a section of Aeon.
            let isSection: Bool = !site.isEmpty && title[separator].contains("|") && tail.hasPrefix(site) && tail.count <= site.count + 12
            let namesSite: Bool = tail == site || names.contains(nameKey(last)) || isSection
            if !namesSite, pageHeadings.contains(comparableHeadingText(title)) { break }
            // A heading on the page saying the same thing settles it.
            let isHeading: Bool = pageHeadings.contains { (heading: String) -> Bool in
                heading == comparableHead || (heading.count >= 12 && comparableHead.hasPrefix(heading))
            }
            guard namesSite || isHeading else { break }
            title = head
        }
        // "Literary Hub » Lit Hub Daily", unless the page's own heading has both.
        if !pageHeadings.contains(comparableHeadingText(title)), let separator = title.range(of: separator, options: .regularExpression),
           names.contains(nameKey(String(title[..<separator.lowerBound]))),
           !comparableHeadingText(String(title[separator.upperBound...])).isEmpty {
            title = String(title[separator.upperBound...])
        }
        return title
    }

    private static func hostLabels(_ host: String?) -> [String] {
        (host ?? "").split(separator: ".").dropLast().map(String.init)
    }

    /// A site's name without what it is sometimes written with: "The
    /// Hodinkee Blog" is Hodinkee, and smithsonianmag.com is Smithsonian.
    private static func nameKey(_ name: String) -> String {
        let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let bare = words.filter { !["the", "magazine", "mag", "blog", "com", "org", "net"].contains($0) }
        return (bare.isEmpty ? words : bare).joined()
    }

    /// The site's name as its own page titles end, when that is also what
    /// its address says: "Denim - Wikipedia" at en.wikipedia.org.
    static func siteName(inTitle title: String, host: String?) -> String? {
        guard let separator = title.range(of: "\(separator)(?!.*\(separator))", options: .regularExpression) else { return nil }
        let name = title[separator.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let comparable = comparableHeadingText(name).replacingOccurrences(of: " ", with: "")
        return hostLabels(host).contains { comparableHeadingText($0).replacingOccurrences(of: " ", with: "") == comparable } ? name : nil
    }

    /// Who wrote the article, from the bylines a page gives in several
    /// places, best first. A site that signs everything with its own name in
    /// its data often has the names of the people on the page.
    static func author(_ candidates: [String?], siteName: String?) -> String? {
        let bylines = candidates.compactMap(byline)
        let site = nameKey(siteName ?? "")
        return bylines.first { nameKey($0) != site } ?? bylines.first
    }

    /// The names in a byline, or nil when it holds something else.
    static func byline(_ raw: String?) -> String? {
        guard var text = nonEmpty(raw) else { return nil }
        let months = "jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec"
        for noise in [
            "^((written|added|posted|published)\\s+)?by\\b[:\\s]+",
            // "Erica Klarreich December 21, 2026"
            "[\\s,|·•–—-]*\\b(\(months))[a-z]*\\.?\\s+\\d{1,2},?\\s+\\d{4}.*$",
            "\\s+(on|in|at)$",
            "\\s+(?=,)",
        ] {
            text = text.replacingOccurrences(of: noise, with: "", options: [.regularExpression, .caseInsensitive])
        }
        let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",|·•"))
        text = text.trimmingCharacters(in: edges)
        let isPlaceholder: Bool = ["author", "authors", "about the author", "admin", "staff", "contributors"].contains(text.lowercased())
            || text.lowercased().hasPrefix("contributors to ")
        // "divert-brew-diagonal" is what someone signs in with.
        let isLogin: Bool = !text.contains(" ") && text == text.lowercased()
            && text.contains { $0 == "-" || $0 == "_" }
        guard text.count <= 120, !isPlaceholder, !isLogin,
              text.rangeOfCharacter(from: .letters) != nil,
              text.rangeOfCharacter(from: CharacterSet(charactersIn: "@:/0123456789")) == nil
        else { return nil }
        return text
    }

    /// The standfirst, unless it is only an ellipsis or other punctuation.
    static func deck(_ raw: String?) -> String? {
        guard let text = nonEmpty(raw), text.filter(\.isLetter).count >= 3 else { return nil }
        return text
    }
}
