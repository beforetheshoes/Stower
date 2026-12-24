import Foundation

/// Tidies what a page says about itself before the reader prints it above
/// the article. Page metadata is written for search results and browser
/// tabs, so a title carries the site's name, and a byline is often the text
/// of the whole strip it sits in.
enum ArticleMetadataCleanup {
    /// The title without the site's name, or its section, on the end.
    static func title(_ raw: String, siteName: String?, host: String?, headings: [String]) -> String {
        let pageHeadings: Set<String> = Set(headings.map { comparableHeadingText($0) }).subtracting([""])
        let site: String = comparableHeadingText(siteName ?? "")
        let hostLabels: [String] = (host ?? "").split(separator: ".").dropLast().map { comparableHeadingText(String($0)) }
        var title = raw
        // "Grid layout - CSS | MDN" has two to take off.
        for _ in 0..<2 {
            if pageHeadings.contains(comparableHeadingText(title)) { break }
            guard let separator = title.range(of: "\\s+[|\\-–—·»•]\\s+(?!.*\\s[|\\-–—·»•]\\s)", options: .regularExpression)
            else { break }
            let head = String(title[..<separator.lowerBound])
            let comparableHead: String = comparableHeadingText(head)
            let tail: String = comparableHeadingText(String(title[separator.upperBound...]))
            if tail.isEmpty || comparableHead.isEmpty { break }
            let namesSite: Bool = tail == site || hostLabels.contains(tail)
            // A heading on the page saying the same thing settles it.
            let isHeading: Bool = pageHeadings.contains { (heading: String) -> Bool in
                heading == comparableHead || (heading.count >= 12 && comparableHead.hasPrefix(heading))
            }
            guard namesSite || isHeading else { break }
            title = head
        }
        return title
    }

    /// The site's name as its own page titles end, when that is also what
    /// its address says: "Denim - Wikipedia" at en.wikipedia.org.
    static func siteName(inTitle title: String, host: String?) -> String? {
        guard let host, let separator = title.range(of: "\\s[|\\-–—·»•]\\s(?!.*\\s[|\\-–—·»•]\\s)", options: .regularExpression)
        else { return nil }
        let name = title[separator.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = host.split(separator: ".").dropLast().map { comparableHeadingText(String($0)) }
        let comparable = comparableHeadingText(name).replacingOccurrences(of: " ", with: "")
        return labels.contains { $0.replacingOccurrences(of: " ", with: "") == comparable } ? name : nil
    }

    /// The names in a byline, or nil when it holds something else.
    static func byline(_ raw: String?) -> String? {
        guard var text = nonEmpty(raw) else { return nil }
        let months = "jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec"
        for noise in [
            "^(written\\s+)?by\\b[:\\s]+",
            // "Erica Klarreich December 21, 2026"
            "[\\s,|·•–—-]*\\b(\(months))[a-z]*\\.?\\s+\\d{1,2},?\\s+\\d{4}.*$",
        ] {
            text = text.replacingOccurrences(of: noise, with: "", options: [.regularExpression, .caseInsensitive])
        }
        let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",|·•"))
        text = text.trimmingCharacters(in: edges)
        let isPlaceholder: Bool = ["author", "authors", "admin", "staff", "contributors"].contains(text.lowercased())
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
