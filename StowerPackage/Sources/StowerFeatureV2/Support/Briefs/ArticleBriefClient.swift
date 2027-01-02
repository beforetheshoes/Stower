import Dependencies
import Foundation
import FoundationModels
import StowerData

/// Makes briefs with the on-device model.
///
/// All use of the model goes through this client, so that reducers and their
/// tests never touch Foundation Models. Whether it can run at all is
/// `ArticleAIClient`'s to say.
public struct ArticleBriefClient: Sendable {
    public var make: @Sendable (
        _ request: ArticleBriefRequest,
        _ progress: @escaping @Sendable (ArticleBriefProgress) async -> Void
    ) async throws -> ArticleBrief
    /// Raise this when the prompts change enough to make old briefs worth
    /// replacing.
    public var promptVersion: @Sendable () -> Int = { 1 }
}

private enum ArticleBriefClientKey: DependencyKey {
    static var liveValue: ArticleBriefClient { .live }
    static var testValue: ArticleBriefClient { .test }
}

extension DependencyValues {
    public var articleBriefClient: ArticleBriefClient {
        get { self[ArticleBriefClientKey.self] }
        set { self[ArticleBriefClientKey.self] = newValue }
    }
}

extension ArticleBriefClient {
    public static var live: Self {
        Self { request, progress in
            try await ArticleBriefMaker(model: .live).make(request, progress: progress)
        }
    }

    public static var test: Self {
        Self { _, _ in
            ArticleBrief(point: "Test point.", takeaways: ["Test takeaway."], kind: .news)
        }
    }
}

// MARK: - On-device model

@Generable
private struct GuidedBrief {
    @Guide(
        description: "What the article is",
        .anyOf(["news", "argument", "explainer", "how-to", "reference", "story"])
    )
    var kind: String
    @Guide(
        description: """
            One sentence of at most 30 words with the most important thing the article says. For a how-to: \
            only what the reader can make or do, not the steps or times
            """
    )
    var point: String
    @Guide(description: "Specific sentences, each with a name, number, step or finding from the article", .count(3...5))
    var takeaways: [String]
}

extension BriefModel {
    static let systemModel = SystemLanguageModel(
        useCase: .general,
        guardrails: .permissiveContentTransformations
    )
    private static let responseTokens = 768

    /// Short, with one job per line: long instructions cost room and are
    /// followed less well.
    private static let instructions = """
        Summarize an article for someone deciding whether to read it and what to take from it. \
        Be specific: use names, numbers, and findings from the text. Use only what the text says.

        The point depends on the kind of article:
        - news: what happened.
        - argument, where the author gives an opinion or judgment of their own: what the author argues, \
        naming the author.
        - how-to, such as a recipe: what the reader can make or do. Give a time only if the article states \
        the total time. No steps or amounts.
        - story or explainer: what was found or explained.

        The author wrote the article. Do not credit the author with what other people in it did, \
        found or said: name those people instead. Say whose view each view is.
        """
    private static let layout = """


        Answer in exactly this layout and add nothing else:
        Kind: one of news, argument, explainer, how-to, reference, story
        Point: one sentence of at most 30 words
        Takeaways:
        - 3 to 5 specific sentences, one on each line
        """
    private static let pointsInstructions = """
        List the 3 to 5 most important specific points made in this part of an article, one sentence \
        on each line, starting with "- ". Keep names, numbers, and who makes each claim. Keep the \
        author's own view apart from the views of people the author describes. Use only what the text says.
        """

    static let live = Self(
        guided: { prompt in
            try await mappingErrors {
                let session = LanguageModelSession(model: systemModel, instructions: instructions)
                let reply = try await session.respond(
                    to: prompt,
                    generating: GuidedBrief.self,
                    options: GenerationOptions(maximumResponseTokens: responseTokens)
                )
                .content
                return ArticleBrief(
                    point: reply.point,
                    takeaways: reply.takeaways,
                    kind: ArticleBrief.Kind(rawValue: reply.kind)
                )
            }
        },
        plain: { prompt in try await text(instructions: instructions + layout, prompt: prompt) },
        points: { prompt in try await text(instructions: pointsInstructions, prompt: prompt) },
        fits: { prompt in
            try await mappingErrors {
                try await systemModel.tokenCount(for: Prompt(prompt)) <= inputBudget()
            }
        },
        partBudget: {
            // The header goes in front of every part.
            try await mappingErrors { try await inputBudget() - 200 }
        }
    )

    private static func text(instructions: String, prompt: String) async throws -> String {
        try await mappingErrors {
            try await LanguageModelSession(model: systemModel, instructions: instructions)
                .respond(to: prompt, options: GenerationOptions(maximumResponseTokens: responseTokens))
                .content
        }
    }

    private static func inputBudget() async throws -> Int {
        let instructions = try await systemModel.tokenCount(for: Instructions(instructions + layout))
        let schema = try await systemModel.tokenCount(for: GuidedBrief.generationSchema)
        return max(512, systemModel.contextSize - instructions - schema - responseTokens)
    }

    /// Turns the framework's errors into the few that matter here.
    static func mappingErrors<Value>(
        _ work: () async throws -> sending Value
    ) async throws -> sending Value {
        do {
            return try await work()
        } catch let error as LanguageModelError {
            switch error {
            case .refusal, .guardrailViolation:
                throw BriefModelError.refused
            case .contextSizeExceeded:
                throw BriefModelError.tooLong
            case .rateLimited(let limit):
                throw BriefModelError.rateLimited(until: limit.resetDate)
            case .unsupportedLanguageOrLocale:
                throw BriefModelError.unsupportedLanguage
            default:
                throw error
            }
        } catch is GeneratedContent.ParsingError {
            throw BriefModelError.refused
        } catch is SystemLanguageModel.Error {
            throw BriefModelError.unavailable
        }
    }
}
