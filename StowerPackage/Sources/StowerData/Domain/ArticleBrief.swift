import Foundation

/// What an article is and what to take from it, made on this device.
public struct ArticleBrief: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Equatable, Sendable {
        case news = "news"
        case argument = "argument"
        case explainer = "explainer"
        case howTo = "how-to"
        case reference = "reference"
        case story = "story"
    }

    /// One sentence: what happened, what is argued, or what can be done.
    public var point: String
    public var takeaways: [String]
    /// Nil when the model gave something outside the list.
    public var kind: Kind?

    public init(point: String, takeaways: [String], kind: Kind? = nil) {
        self.point = point
        self.takeaways = takeaways
        self.kind = kind
    }
}

/// A stored brief, still matching the article's text and the current prompt.
public struct SavedBrief: Equatable, Sendable {
    public let brief: ArticleBrief
    public let generatedAt: Date

    public init(brief: ArticleBrief, generatedAt: Date) {
        self.brief = brief
        self.generatedAt = generatedAt
    }
}

/// What a brief is made from, read in one go so that the text and its hash
/// belong together.
public struct BriefSource: Equatable, Sendable {
    public let itemID: UUID
    public let title: String
    public let author: String?
    public let siteName: String?
    public let document: ReaderDocument?
    public let plainText: String
    public let contentHash: String
    public let contentUpdatedAt: Date

    public init(
        itemID: UUID,
        title: String,
        author: String?,
        siteName: String?,
        document: ReaderDocument?,
        plainText: String,
        contentHash: String,
        contentUpdatedAt: Date
    ) {
        self.itemID = itemID
        self.title = title
        self.author = author
        self.siteName = siteName
        self.document = document
        self.plainText = plainText
        self.contentHash = contentHash
        self.contentUpdatedAt = contentUpdatedAt
    }
}
