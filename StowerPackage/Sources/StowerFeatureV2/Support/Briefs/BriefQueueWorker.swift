import Foundation
import StowerData

/// Works through the unread articles that have no brief, one at a time and
/// newest first. The database says what is left, so stopping anywhere is safe
/// and the next run carries on from there.
public struct BriefQueueWorker: Sendable {
    public enum Stop: Equatable, Sendable {
        /// Nothing is left to try for now.
        case finished
        /// Something was in the way that goes away by itself.
        case waiting(Duration)
    }

    /// Below this, the article is its own summary.
    static let minimumWords = 80
    /// Longer than this is a book in all but name, which is only done when
    /// asked for in the reader.
    static let maximumCharacters = 150_000
    static let recheck = Duration.seconds(15 * 60)
    static let shortestPause = Duration.seconds(60)

    let work: BriefWork
    let conditions: BriefConditions
    let now: @Sendable () -> Date

    func run() async -> Stop {
        // One try each per run: an article that failed waits for a later one.
        var tried = [UUID]()
        let promptVersion = work.client.promptVersion()
        do {
            while true {
                try Task.checkCancellation()
                guard conditions.hasPowerToSpare() else { return .waiting(Self.recheck) }
                guard let itemID = try await work.repository.nextBriefCandidate(promptVersion, tried) else {
                    return .finished
                }
                tried.append(itemID)
                // A refresh or a sync often writes the same text again.
                if try await work.repository.keepUnchangedBrief(itemID, promptVersion) { continue }
                guard let source = try await work.repository.loadBriefSource(itemID) else { continue }
                try await makeBrief(from: source, promptVersion: promptVersion)
            }
        } catch BriefModelError.rateLimited(let until) {
            let pause = until.map { Duration.seconds($0.timeIntervalSince(now())) } ?? Self.recheck
            return .waiting(max(pause, Self.shortestPause))
        } catch BriefModelError.unavailable {
            return .waiting(Self.recheck)
        } catch {
            // Cancelled, or the database was suspended. Coming back to the
            // app starts another run.
            return .finished
        }
    }

    private func makeBrief(from source: BriefSource, promptVersion: Int) async throws {
        let text = ArticleBriefRequest(source).articleText
        guard text.count <= Self.maximumCharacters,
              text.split(whereSeparator: \.isWhitespace).count >= Self.minimumWords
        else {
            try await work.repository.saveBriefFailure(source, promptVersion, true)
            return
        }
        do {
            _ = try await work.make(from: source)
        } catch let error as BriefModelError {
            switch error {
            case .rateLimited, .unavailable:
                // Says nothing about the article, so it is not counted.
                throw error
            case .unsupportedLanguage:
                try await work.repository.saveBriefFailure(source, promptVersion, true)
            case .refused, .tooLong, .noUsableBrief:
                try await work.repository.saveBriefFailure(source, promptVersion, false)
            }
        } catch {
            try Task.checkCancellation()
            guard !(error is CancellationError), !error.isDatabaseSuspension else { throw error }
            try await work.repository.saveBriefFailure(source, promptVersion, false)
        }
    }
}
