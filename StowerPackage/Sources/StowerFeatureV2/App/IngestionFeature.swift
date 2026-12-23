import ComposableArchitecture
import Foundation
import StowerData

/// The ingestion queue as the app sees it: when to drain it, what is still
/// being saved, and what failed.
///
/// `AppFeature` decides *when* (a save was queued, the scene became active);
/// this feature owns the drain itself and the two pieces of UI state it
/// produces. The job pipeline is in `IngestionJobProcessor.swift`.
@Reducer
public struct IngestionFeature {
    public init() {}

    @ObservableState
    public struct State: Equatable {
        public var failedImports = [FailedImport]()
        /// Saves queued from this app that are still being fetched. Drives
        /// the "Saving…" notice.
        public var pendingSaveCount = 0
        /// Drains started here that have not reported back. The notice
        /// clears when the last one finishes.
        var activeDrainCount = 0
        /// Queued saves whose text has already been asked for, so repeated
        /// drain requests do not fetch the same page again.
        var readableTextRequests = Set<UUID>()

        public init() {}
    }

    public enum Action: Equatable {
        /// A save from this app is in the queue: show progress and fetch it
        /// now rather than at the next launch.
        case saveQueued
        /// Something else may have queued work (the share extension, a sync).
        case drainRequested
        case retryFailedImportsTapped
        case dismissFailedImportsTapped
        case failedImportsLoaded([FailedImport])
        case drainFinished
        /// The saves still in the queue, loaded so their text can be fetched
        /// ahead of the queue.
        case pendingSavesLoaded([PendingSave])
        /// A queued save's text could not be fetched. It is asked for again
        /// the next time the queue is drained.
        case readableTextFailed(UUID)
        /// Cancels the drains: see `AppFeature`'s `sceneDidEnterBackground`.
        case sceneDidEnterBackground
    }

    enum CancelID {
        case drain
        case readableText
    }

    /// How many articles have their text fetched at the same time.
    static let readableTextConcurrency = 6

    @Dependency(\.stowerRepository)
    var repository
    @Dependency(\.urlIngestionClient)
    var ingestionClient
    @Dependency(\.pdfIngestionClient)
    var pdfIngestionClient
    @Dependency(\.textIngestionClient)
    var textIngestionClient
    @Dependency(\.date)
    var date
    @Dependency(\.ingestionCoordinator)
    var ingestionCoordinator
    @Dependency(\.articleSaveClient)
    var articleSaveClient

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .saveQueued:
                state.pendingSaveCount += 1
                return drain(state: &state)

            case .drainRequested:
                return drain(state: &state)

            case .retryFailedImportsTapped:
                state.failedImports = []
                // A retried save keeps its ID, and its text was not saved.
                state.readableTextRequests = []
                return drain(state: &state, retryingFailed: true)

            case .dismissFailedImportsTapped:
                let repository = self.repository
                let now = date.now
                state.failedImports = []
                return .run { _ in
                    await reportingErrors { try await repository.dismissFailedIngestionJobs(now) }
                }

            case .failedImportsLoaded(let imports):
                state.failedImports = imports
                return .none

            case .drainFinished:
                // Drains are serialized and each one empties the queue, so
                // once none is outstanding every queued save has been handled.
                state.activeDrainCount = max(0, state.activeDrainCount - 1)
                if state.activeDrainCount == 0 {
                    state.pendingSaveCount = 0
                }
                return .none

            case .pendingSavesLoaded(let pending):
                // The queue runs one job at a time, and a capture takes many
                // seconds, so a new article could wait on other work with
                // nothing to read. Its text is one request away: fetch it now,
                // outside the queue, and let the capture catch up.
                let stillQueued = Set(pending.map(\.id))
                state.readableTextRequests.formIntersection(stillQueued)
                var requests = [(id: UUID, url: URL)]()
                for save in pending where save.kind == .url && !save.needsVerification {
                    guard !state.readableTextRequests.contains(save.id),
                          let url = URL(string: save.payload.trimmingCharacters(in: .whitespacesAndNewlines)),
                          ["http", "https"].contains(url.scheme?.lowercased() ?? "")
                    else { continue }
                    state.readableTextRequests.insert(save.id)
                    requests.append((save.id, url))
                }
                guard !requests.isEmpty else { return .none }
                let articleSaveClient = self.articleSaveClient
                return .run { [requests] send in
                    // Every queued article gets its text, a few at a time so
                    // a long list of saves does not open a connection each.
                    await withTaskGroup(of: Void.self) { group in
                        var remaining = requests.makeIterator()
                        func addNext() {
                            guard let request = remaining.next() else { return }
                            group.addTask {
                                do {
                                    _ = try await QueuedSave.$jobID.withValue(request.id) {
                                        try await articleSaveClient.saveReadableText(request.url)
                                    }
                                } catch {
                                    // Costs nothing: the capture saves the
                                    // article either way.
                                    await send(.readableTextFailed(request.id))
                                }
                            }
                        }
                        for _ in 0..<Self.readableTextConcurrency { addNext() }
                        for await _ in group { addNext() }
                    }
                }
                .cancellable(id: CancelID.readableText)

            case .readableTextFailed(let id):
                state.readableTextRequests.remove(id)
                return .none

            case .sceneDidEnterBackground:
                // Cancelled drains never report back. `pendingSaveCount` is
                // left alone so the "Saving…" notice is still there on return;
                // the drain that every activation starts clears it.
                state.activeDrainCount = 0
                // A fetch cut short here is asked for again on return.
                state.readableTextRequests = []
                return .merge(
                    .cancel(id: CancelID.drain),
                    .cancel(id: CancelID.readableText)
                )
            }
        }
    }

    /// Drains the queue and refreshes the failed-import list. Every
    /// activation starts a fresh drain, so whatever a cancelled one did not
    /// finish runs again then.
    private func drain(state: inout State, retryingFailed: Bool = false) -> EffectOf<Self> {
        state.activeDrainCount += 1
        let repository = self.repository
        let ingestionClient = self.ingestionClient
        let pdfIngestionClient = self.pdfIngestionClient
        let textIngestionClient = self.textIngestionClient
        let date = self.date
        let ingestionCoordinator = self.ingestionCoordinator
        return .run { send in
            if retryingFailed {
                await reportingErrors { try await repository.retryFailedIngestionJobs() }
            }
            // Before the queue itself, which may be busy for a while.
            if let pending = await reportingErrors({ try await repository.fetchPendingSaves() }),
               pending.contains(where: { $0.kind == .url }) {
                await send(.pendingSavesLoaded(pending))
            }
            try? await ingestionCoordinator.run {
                try await processIngestionJobs(
                    repository: repository,
                    ingestionClient: ingestionClient,
                    pdfIngestionClient: pdfIngestionClient,
                    textIngestionClient: textIngestionClient,
                    ingestionCoordinator: ingestionCoordinator
                ) { date.now }
            }
            let jobs = await reportingErrors { try await repository.fetchFailedIngestionJobs() } ?? []
            await send(.failedImportsLoaded(FailedImport.list(from: jobs)))
            await send(.drainFinished)
        }
        .cancellable(id: CancelID.drain)
    }
}
