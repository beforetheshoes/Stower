import ComposableArchitecture
import Foundation
import StowerData

/// The Summary tab of the reader's Article Tools: the article's brief, made on
/// this device, with a way to each takeaway's passage.
@Reducer
public struct ReaderBriefFeature {
    public init() {}

    @ObservableState
    public struct State: Equatable {
        public struct Shown: Equatable, Sendable {
            public var brief: ArticleBrief
            /// The passage for each takeaway, or nil where none matches well.
            public var blockIndexes: [Int?]
            public var generatedAt: Date
        }

        public let itemID: UUID
        public var shown: Shown?
        public var isMaking = false
        public var progress: ArticleBriefProgress?
        public var errorMessage: String?

        public init(itemID: UUID) {
            self.itemID = itemID
        }
    }

    public enum Action: Equatable {
        case appeared
        case loaded(State.Shown?)
        case makeButtonTapped
        case progressed(ArticleBriefProgress)
        case made(State.Shown)
        case failed(String)
        /// Handled by the reader, which scrolls there.
        case takeawayTapped(blockIndex: Int)
        case panelClosed
    }

    private enum CancelID {
        case load
        case make
    }

    @Dependency(\.articleBriefClient)
    var client
    @Dependency(\.date.now)
    var now
    @Dependency(\.stowerRepository)
    var repository

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .appeared:
                guard !state.isMaking else { return .none }
                let promptVersion = client.promptVersion()
                return .run { [itemID = state.itemID, repository] send in
                    guard let saved = try? await repository.loadBrief(itemID, promptVersion) else {
                        return await send(.loaded(nil))
                    }
                    let source = try? await repository.loadBriefSource(itemID)
                    await send(
                        .loaded(
                            State.Shown(
                                brief: saved.brief,
                                blockIndexes: BriefWork.blockIndexes(for: saved.brief, in: source?.document),
                                generatedAt: saved.generatedAt
                            )
                        )
                    )
                }
                .cancellable(id: CancelID.load, cancelInFlight: true)

            case .loaded(let shown):
                state.shown = shown
                return .none

            case .makeButtonTapped:
                guard !state.isMaking else { return .none }
                state.isMaking = true
                state.progress = nil
                state.errorMessage = nil
                let work = BriefWork(client: client, repository: repository)
                return .merge(
                    .cancel(id: CancelID.load),
                    .run { [itemID = state.itemID, now] send in
                        guard let source = try await work.repository.loadBriefSource(itemID),
                              !ArticleBriefRequest(source).articleText.isEmpty
                        else {
                            return await send(.failed("This article doesn't have any text to summarize."))
                        }
                        let brief = try await work.make(from: source) { await send(.progressed($0)) }
                        await send(
                            .made(
                                State.Shown(
                                    brief: brief,
                                    blockIndexes: BriefWork.blockIndexes(for: brief, in: source.document),
                                    generatedAt: now
                                )
                            )
                        )
                    } catch: { error, send in
                        await send(.failed(Self.message(for: error)))
                    }
                    .cancellable(id: CancelID.make, cancelInFlight: true)
                )

            case .progressed(let progress):
                state.progress = progress
                return .none

            case .made(let shown):
                state.isMaking = false
                state.progress = nil
                state.shown = shown
                return .none

            case .failed(let message):
                state.isMaking = false
                state.progress = nil
                state.errorMessage = message
                return .none

            case .takeawayTapped:
                return .none

            case .panelClosed:
                state.isMaking = false
                state.progress = nil
                state.errorMessage = nil
                return .merge(.cancel(id: CancelID.load), .cancel(id: CancelID.make))
            }
        }
    }

    private static func message(for error: any Error) -> String {
        switch error as? BriefModelError {
        case .refused, .tooLong, .noUsableBrief:
            "A summary could not be made for this article."
        case .unsupportedLanguage:
            "Apple Intelligence doesn't support this article's language."
        case .rateLimited:
            "Apple Intelligence is busy. Try again in a few minutes."
        case .unavailable:
            "Apple Intelligence isn't ready. Try again in a few minutes."
        case nil:
            error.localizedDescription
        }
    }
}

extension ReaderFeature.State {
    /// Asks the page to bring a passage to the top.
    mutating func scroll(to blockIndex: Int) {
        scrollRequest = ReaderScrollRequest(
            sequence: (scrollRequest?.sequence ?? 0) + 1,
            blockIndex: blockIndex
        )
    }
}
