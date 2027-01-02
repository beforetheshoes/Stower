import Foundation
import StowerData

/// What the model is given to work from.
public struct ArticleBriefRequest: Equatable, Sendable {
    public var title: String
    public var author: String?
    public var siteName: String?
    public var document: ReaderDocument?
    public var plainText: String

    public init(
        title: String,
        author: String? = nil,
        siteName: String? = nil,
        document: ReaderDocument? = nil,
        plainText: String = ""
    ) {
        self.title = title
        self.author = author
        self.siteName = siteName
        self.document = document
        self.plainText = plainText
    }

    public init(_ source: BriefSource) {
        self.init(
            title: source.title,
            author: source.author,
            siteName: source.siteName,
            document: source.document,
            plainText: source.plainText
        )
    }

    /// The running text, as the reader shows and speaks it.
    var articleText: String {
        let blocks = document.map { ReaderSpeechTextBuilder.speechBlocks(document: $0).map(\.text) } ?? []
        let text = blocks.isEmpty ? plainText : blocks.joined(separator: "\n\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Everything a number may have been taken from, tables and captions too.
    var checkedText: String {
        [title, author ?? "", siteName ?? "", plainText, document.map { plainTextFromBlocks($0.blocks) } ?? ""]
            .joined(separator: "\n")
    }

    var header: String {
        [("Title", title), ("Author", author ?? ""), ("Site", siteName ?? "")]
            .filter { !$0.1.isEmpty }
            .map { "\($0.0): \($0.1)" }
            .joined(separator: "\n")
    }
}

// MARK: - What code can tell the model

extension ArticleBriefRequest {
    /// In opinion pieces and essays about 2 words in 100 are the writer's "I"
    /// or "my", and in news and recipes none are.
    private static let firstPersonShare = 0.008

    /// Tells the model who is speaking when the article is in the first
    /// person. Left to itself it gives a writer's opinion as plain fact.
    var voiceNote: String? {
        // Without what other people are quoted as saying.
        let text = articleText.replacingOccurrences(
            of: #"[“"][^”"]{0,600}[”"]"#,
            with: " ",
            options: .regularExpression
        )
        let words = text.split { !$0.isLetter && !$0.isNumber && !"'’".contains($0) }
        let sure: Set<Substring> = ["my", "me", "myself", "I'm", "I’m", "I've", "I’ve", "I'd", "I’d", "I'll", "I’ll"]
        // A lone "I" can be a king's number too.
        let isSure = words.contains { sure.contains($0) }
        let count = words.count { sure.contains($0) || $0 == "I" || $0 == "My" }
        guard isSure, count >= 3, Double(count) >= Self.firstPersonShare * Double(words.count) else { return nil }
        let name = author.flatMap { $0.isEmpty ? nil : $0 } ?? "The author"
        return """
            \(name) wrote this in the first person: "I" is \(name). Begin the point with "\(name)" and say what \
            \(name) argues, found or did.
            """
    }

    /// The model often takes a recipe for an explainer and lists the
    /// ingredients as its point.
    static let recipeNote = """
        This is a recipe, so its kind is how-to. Say in the point what it makes and what is special about it. \
        Leave steps, amounts and times out of the point.
        """

    private var isRecipe: Bool {
        let words = articleText.lowercased().split { !$0.isLetter }
        let measures: Set<Substring> = [
            "cup", "cups", "tablespoon", "tablespoons", "tbsp", "teaspoon", "teaspoons", "tsp", "ounces", "grams",
        ]
        let count = words.count { measures.contains($0) }
        let isCooking = words.contains { ["tablespoon", "tablespoons", "tbsp", "teaspoon", "teaspoons", "tsp"].contains($0) }
        return isCooking && count >= 4 && Double(count) >= 0.004 * Double(words.count)
    }

    func prompt(_ body: String) -> String {
        // Last, where the model follows it best.
        [header, body, isRecipe ? Self.recipeNote : voiceNote].compactMap { $0 }.joined(separator: "\n\n")
    }
}

public enum ArticleBriefProgress: Equatable, Sendable {
    case readingPart(Int, of: Int)
    case writing
}

enum BriefModelError: Error, Equatable {
    /// The model declined, or its reply could not be read.
    case refused
    case tooLong
    /// The system asked for a pause. Says nothing about the article.
    case rateLimited(until: Date?)
    /// The model is off, missing or still loading. Nor does this.
    case unavailable
    case unsupportedLanguage
    case noUsableBrief
}

/// The model calls a brief needs, apart from how they are put together.
struct BriefModel: Sendable {
    var guided: @Sendable (_ prompt: String) async throws -> ArticleBrief
    var plain: @Sendable (_ prompt: String) async throws -> String
    /// Specific points from one part of a long article, as a bulleted list.
    var points: @Sendable (_ prompt: String) async throws -> String
    var fits: @Sendable (_ prompt: String) async throws -> Bool
    var partBudget: @Sendable () async throws -> Int
}

/// Makes one brief.
///
/// Guided generation comes first. Apple applies its default guardrails to it
/// even when the model was asked for the permissive ones, and it turns down
/// ordinary news, so a refusal is followed by plain text and a parser. What
/// comes back is checked in code before it counts.
struct ArticleBriefMaker: Sendable {
    private static let attempts = 2
    /// When no point held up, but the rest of the brief did.
    private static let attemptsForPoint = 3
    /// With fewer, another attempt may do better.
    private static let enoughTakeaways = 3
    /// Notes on a very long text may need shortening themselves.
    private static let noteRounds = 3
    /// Asked for once a number in the point has been used wrongly.
    static let withoutNumbers = "Leave numbers and lengths of time out of the point."

    let model: BriefModel

    func make(
        _ request: ArticleBriefRequest,
        progress: @Sendable (ArticleBriefProgress) async -> Void = { _ in }
    ) async throws -> ArticleBrief {
        let text = request.articleText
        guard !text.isEmpty else { throw BriefModelError.noUsableBrief }

        let whole = request.prompt("Article:\n\n\(text)")
        if try await model.fits(whole) {
            await progress(.writing)
            do {
                return try await write(from: whole, about: request)
            } catch BriefModelError.tooLong {
                // The count is made before the reply, which needs room too.
            }
        }
        let notes = try await notes(for: request, progress: progress)
        await progress(.writing)
        return try await write(from: notes, about: request)
    }

    // MARK: - Writing

    private func write(from prompt: String, about request: ArticleBriefRequest) async throws -> ArticleBrief {
        let facts = BriefFacts(article: request.checkedText, title: request.title, author: request.author)
        var prompt = prompt
        var usesGuided = true
        var usesNumbers = true
        var best: ArticleBrief?
        var withoutNumber: ArticleBrief?
        for attempt in 0..<Self.attemptsForPoint {
            guard attempt < Self.attempts || (!usesNumbers && best == nil && withoutNumber == nil) else { break }
            try Task.checkCancellation()
            var draft: ArticleBrief?
            if usesGuided {
                do {
                    draft = BriefTextParser.tidied(try await model.guided(prompt))
                } catch BriefModelError.refused {
                    // It declines the same article every time.
                    usesGuided = false
                }
            }
            if !usesGuided {
                do {
                    draft = BriefTextParser.brief(from: try await model.plain(prompt))
                } catch BriefModelError.refused {
                    draft = nil
                }
            }
            guard var brief = draft else { continue }
            brief.takeaways = brief.takeaways.filter(facts.supports)
            guard !brief.takeaways.isEmpty else { continue }
            guard Self.isSound(brief.point, of: brief.kind, facts) else {
                if usesNumbers { prompt += "\n\n" + Self.withoutNumbers }
                usesNumbers = false
                if let point = BriefFacts.withoutClosingNumber(brief.point), Self.isSound(point, of: brief.kind, facts) {
                    brief.point = point
                    withoutNumber = brief
                }
                continue
            }
            guard brief.takeaways.count < Self.enoughTakeaways else { return brief }
            if brief.takeaways.count > best?.takeaways.count ?? 0 { best = brief }
        }
        guard let brief = best ?? withoutNumber else { throw BriefModelError.noUsableBrief }
        return brief
    }

    /// The point is what an article is chosen by, so a number in it has to be
    /// used as the article uses it, and a how-to must not pass off the time
    /// of one step as the time of the whole.
    private static func isSound(_ point: String, of kind: ArticleBrief.Kind?, _ facts: BriefFacts) -> Bool {
        facts.supports(point) && !(kind == .howTo && facts.givesPartialTime(point))
    }

    // MARK: - Long articles

    private func notes(
        for request: ArticleBriefRequest,
        progress: @Sendable (ArticleBriefProgress) async -> Void
    ) async throws -> String {
        let budget = try await model.partBudget()
        var parts = ArticleChunker.chunks(
            from: request.document,
            plainText: request.plainText,
            budgetTokens: budget
        )
        for _ in 0..<Self.noteRounds {
            var points = [String]()
            for (offset, part) in parts.enumerated() {
                try Task.checkCancellation()
                await progress(.readingPart(offset + 1, of: parts.count))
                do {
                    points += BriefTextParser.points(
                        from: try await model.points("\(request.header)\n\nPart of the article:\n\n\(part.text)")
                    )
                } catch BriefModelError.refused {
                    continue
                }
            }
            guard !points.isEmpty else { throw BriefModelError.noUsableBrief }
            let list = points.map { "- \($0)" }
            let prompt = request.prompt("Points from the article, in order:\n\n" + list.joined(separator: "\n"))
            if try await model.fits(prompt) {
                return prompt
            }
            parts = ArticleChunker.chunks(
                from: nil,
                plainText: list.joined(separator: "\n\n"),
                budgetTokens: budget
            )
        }
        throw BriefModelError.noUsableBrief
    }
}
