import Foundation

struct RenderedArticleExtraction: Equatable, Sendable {
    var title: String
    var canonicalURL: String?
    var author: String?
    var publishedAt: Date?
    var siteName: String?
    var heroImageURL: String?
    /// The publisher's line under the headline, unless the article opens
    /// with the same words.
    var standfirst: String?
    var readerHTML: String
    var plainText: String
    var isInteractive: Bool
    var warnings: [String]

    /// Whether the image at `source` is part of the article.
    func shows(image source: String) -> Bool {
        !source.isEmpty && readerHTML.contains(source.replacingOccurrences(of: "&", with: "&amp;"))
    }
}
