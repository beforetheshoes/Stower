import ComposableArchitecture
import DependenciesTestSupport
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

@MainActor
@Suite
struct ReaderBriefFeatureTests {
    private let itemID = UUID(1)
    private let now = Date(timeIntervalSince1970: 2000)
    private let brief = ArticleBrief(
        point: "Mara Voss repaired the harbor light's lens.",
        takeaways: ["Mara Voss spent four winters repairing the lens by hand.", "Nobody else wanted the job at all."],
        kind: .story
    )

    private var source: BriefSource {
        BriefSource(
            itemID: itemID,
            title: "Lens repair",
            author: "Jo Lind",
            siteName: nil,
            document: ReaderDocument(
                title: "Lens repair",
                blocks: [
                    .paragraph([.text("The harbor light went dark after a storm.")]),
                    .paragraph([.text("Mara Voss repaired the lens by hand over four winters.")]),
                ]
            ),
            plainText: "The harbor light went dark after a storm.",
            contentHash: "hash",
            contentUpdatedAt: Date(timeIntervalSince1970: 1)
        )
    }

    private func store(
        state: ReaderBriefFeature.State? = nil,
        _ prepare: (inout DependencyValues) -> Void = { _ in }
    ) -> TestStoreOf<ReaderBriefFeature> {
        let source = self.source
        return TestStore(initialState: state ?? ReaderBriefFeature.State(itemID: itemID)) {
            ReaderBriefFeature()
        } withDependencies: {
            $0.date.now = now
            $0.stowerRepository.loadBriefSource = { _ in source }
            $0.stowerRepository.loadBrief = { _, _ in nil }
            prepare(&$0)
        }
    }

    @Test
    func showsTheSavedBriefWithItsLinks() async {
        let saved = SavedBrief(brief: brief, generatedAt: Date(timeIntervalSince1970: 100))
        let store = store { $0.stowerRepository.loadBrief = { _, _ in saved } }
        await store.send(.appeared)
        await store.receive(\.loaded) {
            $0.shown = .init(brief: saved.brief, blockIndexes: [1, nil], generatedAt: saved.generatedAt)
        }
    }

    @Test
    func makesSavesAndShowsABrief() async {
        let kept = LockIsolated([ArticleBrief]())
        let store = store { [brief] in
            $0.articleBriefClient.make = { request, progress in
                #expect(request.author == "Jo Lind")
                await progress(.writing)
                return brief
            }
            $0.stowerRepository.saveBrief = { source, _, brief in
                #expect(source.contentHash == "hash")
                kept.withValue { $0.append(brief) }
            }
        }
        await store.send(.makeButtonTapped) { $0.isMaking = true }
        await store.receive(\.progressed) { $0.progress = .writing }
        await store.receive(\.made) {
            $0.isMaking = false
            $0.progress = nil
            $0.shown = .init(brief: brief, blockIndexes: [1, nil], generatedAt: now)
        }
        #expect(kept.value == [brief])
    }

    @Test
    func aFailureIsExplainedAndKeepsTheBriefOnScreen() async {
        var state = ReaderBriefFeature.State(itemID: itemID)
        let shown = ReaderBriefFeature.State.Shown(brief: brief, blockIndexes: [nil, nil], generatedAt: now)
        state.shown = shown
        let store = store(state: state) {
            $0.articleBriefClient.make = { _, _ in throw BriefModelError.noUsableBrief }
        }
        await store.send(.makeButtonTapped) { $0.isMaking = true }
        await store.receive(\.failed) {
            $0.isMaking = false
            $0.errorMessage = "A summary could not be made for this article."
        }
        #expect(store.state.shown == shown)
    }

    @Test
    func anArticleWithoutTextSaysSo() async {
        let store = store { $0.stowerRepository.loadBriefSource = { _ in nil } }
        await store.send(.makeButtonTapped) { $0.isMaking = true }
        await store.receive(\.failed) {
            $0.isMaking = false
            $0.errorMessage = "This article doesn't have any text to summarize."
        }
    }

    @Test
    func closingThePanelStopsTheWork() async {
        let store = store {
            $0.articleBriefClient.make = { _, _ in try await Task.never() }
        }
        await store.send(.makeButtonTapped) { $0.isMaking = true }
        await store.send(.panelClosed) { $0.isMaking = false }
    }

    @Test
    func aSecondTapWhileMakingDoesNothing() async {
        let store = store {
            $0.articleBriefClient.make = { _, _ in try await Task.never() }
        }
        await store.send(.makeButtonTapped) { $0.isMaking = true }
        await store.send(.makeButtonTapped)
        await store.send(.panelClosed) { $0.isMaking = false }
    }

    @Test
    func copyingGivesThePointAndThenTheTakeaways() {
        #expect(brief.copyText == """
            Mara Voss repaired the harbor light's lens.

            • Mara Voss spent four winters repairing the lens by hand.
            • Nobody else wanted the job at all.
            """)
    }

    @Test
    func tappingATakeawayScrollsTheReaderToItsPassage() async {
        let store = TestStore(initialState: ReaderFeature.State(itemID: itemID)) {
            ReaderFeature()
        }
        await store.send(.brief(.takeawayTapped(blockIndex: 7))) {
            $0.scrollRequest = ReaderScrollRequest(sequence: 1, blockIndex: 7)
        }
        await store.send(.brief(.takeawayTapped(blockIndex: 7))) {
            $0.scrollRequest = ReaderScrollRequest(sequence: 2, blockIndex: 7)
        }
    }
}
