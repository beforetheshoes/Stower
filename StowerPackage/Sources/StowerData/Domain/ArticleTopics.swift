import Foundation

/// What an article is about, in a form that can be compared with another's.
/// Made on this device and never shown.
public struct ArticleTopics: Equatable, Sendable {
    /// The one broad subject it was filed under, such as "space".
    public var subject: String?
    /// A few short names for what it is about, most specific first.
    public var topics: [String]
    /// What its title, point and takeaways mean, as a unit vector.
    public var meaning: [Float]
    /// What its topics mean, as a unit vector.
    public var topicMeaning: [Float]

    public init(
        subject: String?,
        topics: [String],
        meaning: [Float],
        topicMeaning: [Float]
    ) {
        self.subject = subject
        self.topics = topics
        self.meaning = meaning
        self.topicMeaning = topicMeaning
    }

    /// For an article that cannot be compared: nothing is related to it.
    public static let none = Self(subject: nil, topics: [], meaning: [], topicMeaning: [])

    /// Two articles have to be this alike to be called related. Chosen on
    /// sample articles: see `RelatedArticlesModelTests`.
    static let relatedLikeness: Float = 1.2

    /// How alike two articles are. Zero when either cannot be compared, as
    /// sharing a subject alone says too little.
    public func likeness(to other: Self) -> Float {
        let meaning = Self.cosine(meaning, other.meaning)
        let topics = Self.cosine(topicMeaning, other.topicMeaning)
        guard meaning > 0, topics > 0 else { return 0 }
        let sharesSubject = subject != nil && subject == other.subject
        return meaning + 0.5 * topics + (sharesSubject ? 0.3 : 0)
    }

    public func isRelated(to other: Self) -> Bool {
        likeness(to: other) >= Self.relatedLikeness
    }

    /// Both are unit vectors already.
    private static func cosine(_ first: [Float], _ second: [Float]) -> Float {
        guard !first.isEmpty, first.count == second.count else { return 0 }
        return zip(first, second).reduce(0) { $0 + $1.0 * $1.1 }
    }
}

/// An article as it is read to find out what it is about.
public struct TopicSource: Equatable, Sendable {
    public var itemID: UUID
    public var title: String
    /// Its point and takeaways, or its opening when it has no brief.
    public var text: String

    public init(itemID: UUID, title: String, text: String) {
        self.itemID = itemID
        self.title = title
        self.text = text
    }
}

/// An article of the library's that is offered beside or after another.
public struct RelatedArticle: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var siteName: String?
    public var point: String?

    public init(id: UUID, title: String, siteName: String? = nil, point: String? = nil) {
        self.id = id
        self.title = title
        self.siteName = siteName
        self.point = point
    }
}
