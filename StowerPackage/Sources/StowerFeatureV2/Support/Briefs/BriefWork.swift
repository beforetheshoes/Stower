import Foundation
import StowerData

/// Reads an article, makes its brief and keeps it. Shared by the reader and
/// the queue that works through new saves.
struct BriefWork: Sendable {
    let client: ArticleBriefClient
    let repository: StowerRepository

    func make(
        from source: BriefSource,
        progress: @escaping @Sendable (ArticleBriefProgress) async -> Void = { _ in }
    ) async throws -> ArticleBrief {
        let brief = try await client.make(ArticleBriefRequest(source), progress)
        // Nothing may be written once the app is on its way to the background.
        try Task.checkCancellation()
        try await repository.saveBrief(source, client.promptVersion(), brief)
        return brief
    }

    /// The passage each takeaway came from, where one matches well.
    static func blockIndexes(for brief: ArticleBrief, in document: ReaderDocument?) -> [Int?] {
        guard let document else { return brief.takeaways.map { _ in nil } }
        return BriefLinker.blockIndexes(
            for: brief.takeaways,
            in: ReaderSpeechTextBuilder.speechBlocks(document: document)
        )
    }
}

extension ArticleBrief {
    /// The brief as text to paste elsewhere.
    var copyText: String {
        ([point, ""] + takeaways.map { "• \($0)" }).joined(separator: "\n")
    }
}
