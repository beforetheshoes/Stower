import Foundation

/// Finds the pictures of a page that have a line to themselves, for the
/// reader's stylesheet to center.
///
/// A stylesheet can tell that a picture is in a `figure`, but not whether
/// one in a plain `div` or paragraph has words beside it. An icon in a
/// sentence has to stay there.
struct ReaderLonePicture {
    /// What a picture with a line to itself is marked with.
    static let attribute = "data-stower-alone"

    /// Where the mark goes in the page being written, if the line so far is
    /// one picture.
    private var place: Int?
    private var hasCompany = false
    /// Cells line up with the others in their column.
    private var tableDepth = 0

    /// An opening or closing tag. Returns where to put the mark when the tag
    /// ends the line of a picture that was alone on it.
    mutating func passed(tag name: String, isClosing: Bool = false) -> Int? {
        if Self.company.contains(name) {
            hasCompany = true
        }
        guard Self.lineBreaking.contains(name) else { return nil }
        defer {
            place = nil
            hasCompany = false
            if name == "table" {
                tableDepth = max(0, tableDepth + (isClosing ? -1 : 1))
            }
        }
        return hasCompany || tableDepth > 0 ? nil : place
    }

    mutating func passed(pictureMarkedAt position: Int) {
        if place == nil {
            place = position
        } else {
            hasCompany = true
        }
    }

    mutating func passed(text: String) {
        guard !hasCompany else { return }
        hasCompany = !text.replacingOccurrences(of: "&nbsp;", with: " ").allSatisfy(\.isWhitespace)
    }

    /// What is set beside a picture, other than words and other pictures.
    private static let company: Set = [
        "audio", "button", "canvas", "embed", "iframe", "input", "math", "object", "select", "svg", "textarea", "video",
    ]

    private static let lineBreaking: Set = [
        "address", "article", "aside", "blockquote", "body", "br", "caption", "center", "dd", "details", "div", "dl", "dt",
        "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li",
        "main", "nav", "ol", "p", "pre", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul",
    ]
}
