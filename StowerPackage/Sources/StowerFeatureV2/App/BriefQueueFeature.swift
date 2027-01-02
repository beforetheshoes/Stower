import ComposableArchitecture
import Foundation
import StowerData

/// Makes briefs for unread articles in the background of the app, when asked
/// to in Settings. `AppFeature` decides when there may be something to do.
@Reducer
public struct BriefQueueFeature {
    public init() {}

    @ObservableState
    public struct State: Equatable {
        @Shared(.makesBriefsAutomatically)
        var isEnabled
        var isWorking = false
        /// Something arrived during a run that may already have looked past it.
        var needsAnotherRun = false
        /// The reader's Article Tools are open, and the model is theirs.
        var isOnHold = false
        var isSceneInBackground = false

        public init() {}
    }

    public enum Action: Equatable {
        /// A save finished, or the app came back.
        case workMayBeWaiting
        case stopped(BriefQueueWorker.Stop)
        case holdChanged(Bool)
        case settingChanged
        /// Cancels the run: see `AppFeature`'s `sceneDidEnterBackground`.
        case sceneDidEnterBackground
        case sceneDidBecomeActive
    }

    private enum CancelID {
        case run
        case retry
    }

    @Dependency(\.articleBriefClient)
    var client
    @Dependency(\.articleTopicsClient)
    var topicsClient
    @Dependency(\.briefConditions)
    var conditions
    @Dependency(\.continuousClock)
    var clock
    @Dependency(\.date)
    var date
    @Dependency(\.stowerRepository)
    var repository

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .workMayBeWaiting:
                return startRun(&state)

            case .stopped(let stop):
                state.isWorking = false
                if state.needsAnotherRun, stop == .finished {
                    return startRun(&state)
                }
                state.needsAnotherRun = false
                guard case .waiting(let pause) = stop else { return .none }
                return .run { [clock] send in
                    try await clock.sleep(for: pause)
                    await send(.workMayBeWaiting)
                }
                .cancellable(id: CancelID.retry, cancelInFlight: true)

            case .holdChanged(let isOnHold):
                guard isOnHold != state.isOnHold else { return .none }
                state.isOnHold = isOnHold
                return isOnHold ? stopRun(&state) : startRun(&state)

            case .settingChanged:
                return state.isEnabled ? startRun(&state) : stopRun(&state)

            case .sceneDidEnterBackground:
                state.isSceneInBackground = true
                return stopRun(&state)

            case .sceneDidBecomeActive:
                state.isSceneInBackground = false
                return .none
            }
        }
    }

    private func startRun(_ state: inout State) -> EffectOf<Self> {
        guard state.isEnabled, !state.isOnHold, !state.isSceneInBackground, conditions.isModelAvailable()
        else { return .none }
        guard !state.isWorking else {
            state.needsAnotherRun = true
            return .none
        }
        state.isWorking = true
        state.needsAnotherRun = false
        let worker = BriefQueueWorker(
            work: BriefWork(client: client, repository: repository),
            topicsClient: topicsClient,
            conditions: conditions
        ) { [date] in date.now }
        return .merge(
            .cancel(id: CancelID.retry),
            .run(priority: .background) { send in
                await send(.stopped(worker.run()))
            }
            .cancellable(id: CancelID.run, cancelInFlight: true)
        )
    }

    private func stopRun(_ state: inout State) -> EffectOf<Self> {
        state.isWorking = false
        state.needsAnotherRun = false
        return .merge(.cancel(id: CancelID.run), .cancel(id: CancelID.retry))
    }
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
    /// Kept on this device, like the other view options.
    static var makesBriefsAutomatically: Self {
        Self[.appStorage("makesBriefsAutomatically"), default: true]
    }
}
