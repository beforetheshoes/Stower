import Dependencies
import Foundation
import FoundationModels
import NaturalLanguage
import StowerData

/// Works out what an article is about, so that the library can be compared
/// with itself. The on-device model names the topics; which articles go
/// together is then plain arithmetic.
///
/// Comparing the words of the articles alone put bread beside wool sweaters:
/// see `RelatedArticlesModelTests`.
struct ArticleTopicsClient: Sendable {
    /// Returns `.none` for an article that cannot be compared. Throws only
    /// what says nothing about the article, such as a busy model.
    var topics: @Sendable (_ source: TopicSource) async throws -> ArticleTopics
    /// Raise this to file every article again.
    var version: @Sendable () -> Int = { 1 }
}

extension ArticleTopicsClient {
    static let live = Self { source in
        // Most other languages have no word vectors on the device, and a
        // guess across languages would be a poor one.
        guard ArticleMeaning.isEnglish("\(source.title)\n\(source.text)"),
              let named = try await TopicNamer.live.name(source)
        else { return .none }
        return ArticleMeaning.topics(named, of: source)
    }
}

private enum ArticleTopicsClientKey: DependencyKey {
    static var liveValue: ArticleTopicsClient { .live }
    static var testValue: ArticleTopicsClient {
        ArticleTopicsClient { _ in .none }
    }
}

extension DependencyValues {
    var articleTopicsClient: ArticleTopicsClient {
        get { self[ArticleTopicsClientKey.self] }
        set { self[ArticleTopicsClientKey.self] = newValue }
    }
}

/// What the model called an article.
struct NamedTopics: Equatable, Sendable {
    var subject: String?
    var topics: [String]
}

/// Asks for an article's topics: in a fixed form first, and in plain text
/// for the articles that form is refused for.
struct TopicNamer: Sendable {
    var guided: @Sendable (_ prompt: String) async throws -> NamedTopics
    var plain: @Sendable (_ prompt: String) async throws -> String

    /// Nil when the model names nothing usable.
    func name(_ source: TopicSource) async throws -> NamedTopics? {
        let prompt = "Title: \(source.title)\n\n\(source.text)"
        do {
            let named = Self.tidied(try await guided(prompt))
            if !named.topics.isEmpty {
                return named
            }
        } catch let error as BriefModelError where !error.isAboutTheArticle {
            throw error
        } catch {
            try Task.checkCancellation()
        }
        do {
            return Self.parse(try await plain(prompt))
        } catch let error as BriefModelError where !error.isAboutTheArticle {
            throw error
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    /// Reads "Subject: space" and "Topics: comets, dust", or a bare list.
    static func parse(_ reply: String) -> NamedTopics? {
        guard !BriefTextParser.isRefusal(reply) else { return nil }
        var named = NamedTopics(subject: nil, topics: [])
        for line in reply.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
            let label = parts.count == 2 ? parts[0].lowercased().filter(\.isLetter) : ""
            let value = parts.last ?? ""
            if label == "subject" {
                named.subject = value
            } else if named.topics.isEmpty {
                named.topics = value.split(separator: ",").map(String.init)
            }
        }
        named = tidied(named)
        return named.topics.isEmpty ? nil : named
    }

    private static let maximumTopics = 3
    private static let longestTopic = 4

    private static func tidied(_ named: NamedTopics) -> NamedTopics {
        let subject = named.subject.map(tidied)
        let topics = named.topics.map(tidied)
            .filter { !$0.isEmpty && $0.split(separator: " ").count <= longestTopic }
        return NamedTopics(
            subject: subject.flatMap { subjects.contains($0) ? $0 : nil },
            topics: Array(topics.prefix(maximumTopics))
        )
    }

    private static func tidied(_ name: String) -> String {
        name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "*.-•\"")))
    }

    /// Broad on purpose. An article that fits none is filed without one.
    static let subjects = [
        "food", "gardening", "space", "artificial intelligence", "software", "transport", "health", "history",
        "cities and housing", "money", "politics and law", "animals and nature", "climate and energy", "books",
        "music", "film and television", "games", "crafts and repair", "privacy and security", "travel", "sports",
        "education", "science",
    ]
}

/// Turns names and sentences into vectors with the system's own embeddings.
enum ArticleMeaning {
    static func isEnglish(_ text: String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(1000)))
        return recognizer.dominantLanguage == .english
    }

    static func topics(_ named: NamedTopics, of source: TopicSource) -> ArticleTopics {
        guard let sentences = NLEmbedding.sentenceEmbedding(for: .english),
              let words = NLEmbedding.wordEmbedding(for: .english)
        else { return .none }
        let passages = [source.title] + source.text.split(whereSeparator: \.isNewline).map(String.init)
        return ArticleTopics(
            subject: named.subject,
            topics: named.topics,
            meaning: mean(passages.compactMap { sentences.vector(for: $0) }),
            topicMeaning: mean(named.topics.map { vector(for: $0, in: words) })
        )
    }

    /// A name of several words is the mean of the ones the system knows.
    private static func vector(for topic: String, in words: NLEmbedding) -> [Double] {
        let vectors = topic.split(separator: " ").map(String.init).compactMap { word in
            words.vector(for: singular(word)) ?? words.vector(for: word)
        }
        return mean(vectors).map(Double.init)
    }

    private static func singular(_ word: String) -> String {
        word.count > 3 && word.hasSuffix("s") ? String(word.dropLast()) : word
    }

    /// The direction the vectors share, each counting the same.
    static func mean(_ vectors: [[Double]]) -> [Float] {
        let units = vectors.map(unit).filter { !$0.isEmpty }
        guard var sum = units.first else { return [] }
        for vector in units.dropFirst() where vector.count == sum.count {
            for index in vector.indices { sum[index] += vector[index] }
        }
        return unit(sum).map(Float.init)
    }

    private static func unit(_ vector: [Double]) -> [Double] {
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? vector.map { $0 / length } : []
    }
}

extension BriefModelError {
    /// Whether another article might fare better.
    var isAboutTheArticle: Bool {
        switch self {
        case .rateLimited, .unavailable:
            false
        case .refused, .tooLong, .noUsableBrief, .unsupportedLanguage:
            true
        }
    }
}

// MARK: - On-device model

@Generable
private struct GuidedTopics {
    @Guide(
        description: "The one subject that fits the article best",
        .anyOf(TopicNamer.subjects + ["other"])
    )
    var subject: String
    @Guide(
        description: """
            Topics a library would file the article under, one to three words each, most specific first
            """,
        .count(3)
    )
    var topics: [String]
}

extension TopicNamer {
    private static let instructions = "You file articles in a library."
    private static let layout = """
         Answer in exactly this layout and add nothing else:
        Subject: the one that fits best of \(subjects.joined(separator: ", "))
        Topics: three topics of one to three words each, most specific first, separated by commas
        """

    /// Greedy, so that an article filed twice gets the same topics.
    private static let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 120)

    static let live = Self(
        guided: { prompt in
            try await BriefModel.mappingErrors {
                let reply = try await LanguageModelSession(model: BriefModel.systemModel, instructions: instructions)
                    .respond(to: prompt, generating: GuidedTopics.self, options: options)
                    .content
                return NamedTopics(subject: reply.subject, topics: reply.topics)
            }
        },
        plain: { prompt in
            try await BriefModel.mappingErrors {
                try await LanguageModelSession(
                    model: BriefModel.systemModel,
                    instructions: instructions + layout
                )
                .respond(to: prompt, options: options)
                .content
            }
        }
    )
}
