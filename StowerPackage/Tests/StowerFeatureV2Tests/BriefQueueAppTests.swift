import ComposableArchitecture
import DependenciesTestSupport
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// When the app lets the brief queue work, and when it stops it.
@MainActor
@Suite
struct BriefQueueAppTests {
    private func store(
        _ change: (inout AppFeature.State) -> Void = { _ in }
    ) -> TestStoreOf<AppFeature> {
        var state = AppFeature.State()
        state.startupFinished = true
        change(&state)
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.briefConditions = BriefConditions(isModelAvailable: { true }, hasPowerToSpare: { true })
            $0.date.now = Date(timeIntervalSince1970: 0)
            $0.stowerRepository.nextBriefCandidate = { _, _ in try await Task.never() }
        }
        store.exhaustivity = .off
        return store
    }

    @Test
    func aFinishedSaveStartsTheQueue() async {
        let store = store()
        await store.send(.ingestion(.drainFinished)) { $0.briefQueue.isWorking = true }
        await store.send(.sceneDidEnterBackground) { $0.briefQueue.isWorking = false }
        await store.finish()
    }

    @Test
    func startupsOwnSavesComeFirst() async {
        let store = store { $0.startupFinished = false }
        await store.send(.ingestion(.drainFinished))
        #expect(!store.state.briefQueue.isWorking)
        await store.send(.startupFinished) { $0.briefQueue.isWorking = true }
        await store.send(.sceneDidEnterBackground) { $0.briefQueue.isWorking = false }
        await store.finish()
    }

    @Test
    func articleToolsHaveTheModelToThemselves() async {
        let store = store { $0.reader = ReaderFeature.State(itemID: UUID(1)) }
        await store.send(.ingestion(.drainFinished)) { $0.briefQueue.isWorking = true }
        await store.send(.reader(.presented(.ai(.panelOpened)))) { $0.briefQueue.isWorking = false }
        await store.send(.reader(.presented(.ai(.cancelAll)))) { $0.briefQueue.isWorking = true }

        // Closing the article with the tools open gives the model back too.
        await store.send(.reader(.presented(.ai(.panelOpened)))) { $0.briefQueue.isWorking = false }
        await store.send(.reader(.dismiss)) { $0.briefQueue.isWorking = true }
        await store.send(.sceneDidEnterBackground) { $0.briefQueue.isWorking = false }
        await store.finish()
    }

    @Test
    func theSettingStopsAndStartsTheQueue() async {
        let store = store()
        await store.send(.ingestion(.drainFinished)) { $0.briefQueue.isWorking = true }
        await store.send(.settings(.makesBriefsChanged(false))) { $0.briefQueue.isWorking = false }
        #expect(!store.state.settings.makesBriefs)
        await store.send(.settings(.makesBriefsChanged(true))) { $0.briefQueue.isWorking = true }
        await store.send(.sceneDidEnterBackground) { $0.briefQueue.isWorking = false }
        await store.finish()
    }
}
