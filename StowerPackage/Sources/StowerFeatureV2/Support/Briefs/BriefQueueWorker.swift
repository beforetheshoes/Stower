import Foundation
import StowerData

/// Works through the unread articles that have no brief, one at a time and
/// newest first, and then files articles by topic. The database says what is
/// left, so stopping anywhere is safe and the next run carries on from there.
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
    /// A large library is filed a part at a time, over several runs.
    static let maximumFiledPerRun = 60
    /// Filing changes rows the library is watching, so it is saved in steps.
    static let filedPerSave = 10

    let work: BriefWork
    let topicsClient: ArticleTopicsClient
    let conditions: BriefConditions
    let now: @Sendable () -> Date

    func run() async -> Stop {
        do {
            guard try await makeBriefs(), try await fileArticles() else { return .waiting(Self.recheck) }
            return .finished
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

    /// Returns false when it stopped to spare the battery.
    private func makeBriefs() async throws -> Bool {
        // One try each per run: an article that failed waits for a later one.
        var tried = [UUID]()
        let promptVersion = work.client.promptVersion()
        while true {
            try Task.checkCancellation()
            guard conditions.hasPowerToSpare() else { return false }
            guard let itemID = try await work.repository.nextBriefCandidate(promptVersion, tried) else {
                return true
            }
            tried.append(itemID)
            // A refresh or a sync often writes the same text again.
            if try await work.repository.keepUnchangedBrief(itemID, promptVersion) { continue }
            guard let source = try await work.repository.loadBriefSource(itemID) else { continue }
            try await makeBrief(from: source, promptVersion: promptVersion)
        }
    }

    /// Returns false when it stopped to spare the battery.
    private func fileArticles() async throws -> Bool {
        let related = work.repository.related
        let version = topicsClient.version()
        var tried = [UUID]()
        var filed = [UUID: ArticleTopics]()
        var hasPowerToSpare = true
        do {
            while tried.count < Self.maximumFiledPerRun {
                try Task.checkCancellation()
                hasPowerToSpare = conditions.hasPowerToSpare()
                guard hasPowerToSpare, let source = try await related.nextUnfiled(version, tried) else { break }
                tried.append(source.itemID)
                filed[source.itemID] = try await topicsClient.topics(source)
                if filed.count == Self.filedPerSave {
                    try await related.file(filed, version)
                    filed = [:]
                }
            }
        } catch let error as BriefModelError {
            // A busy model takes nothing away from what is already filed.
            if !filed.isEmpty { try await related.file(filed, version) }
            throw error
        }
        if !filed.isEmpty { try await related.file(filed, version) }
        return hasPowerToSpare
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
