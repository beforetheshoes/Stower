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
    /// Notes on a very long text may need shortening themselves.
    private static let noteRounds = 3

    let model: BriefModel

    func make(
        _ request: ArticleBriefRequest,
        progress: @Sendable (ArticleBriefProgress) async -> Void = { _ in }
    ) async throws -> ArticleBrief {
        let text = request.articleText
        guard !text.isEmpty else { throw BriefModelError.noUsableBrief }

        let whole = "\(request.header)\n\nArticle:\n\n\(text)"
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
        let numbers = BriefNumbers(request.checkedText)
        var usesGuided = true
        for _ in 0..<Self.attempts {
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
            if let draft, let brief = Self.checked(draft, against: numbers) {
                return brief
            }
        }
        throw BriefModelError.noUsableBrief
    }

    /// The brief without the takeaways whose numbers are not in the article,
    /// or nil if the point has one or nothing is left to take away.
    private static func checked(_ draft: ArticleBrief, against numbers: BriefNumbers) -> ArticleBrief? {
        guard numbers.supports(draft.point) else { return nil }
        var brief = draft
        brief.takeaways = draft.takeaways.filter(numbers.supports)
        return brief.takeaways.isEmpty ? nil : brief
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
            let prompt = "\(request.header)\n\nPoints from the article, in order:\n\n" + list.joined(separator: "\n")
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
