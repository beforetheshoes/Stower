import ComposableArchitecture
import CustomDump
import Foundation
@testable import StowerFeature
import Testing

@MainActor
@Suite
struct ReaderSpeechFeatureTests {
    private static let blocks = (0..<4).map {
        SpeechBlock(index: $0 / 2, kind: .paragraph, text: "Sentence \($0).", sequence: $0)
    }

    /// Notes what the voice is asked to do, and lets a test say what it does.
    private final class Voice: Sendable {
        let starts = LockIsolated<[[Int]]>([])
        let configs = LockIsolated<[ReaderSpeechClient.Config]>([])
        let calls = LockIsolated<[String]>([])
        private let events = LockIsolated<AsyncThrowingStream<ReaderSpeechClient.Event, Error>.Continuation?>(nil)

        var client: ReaderSpeechClient {
            ReaderSpeechClient(
                start: { [self] blocks, config in
                    starts.withValue { $0.append(blocks.map(\.sequence)) }
                    configs.withValue { $0.append(config) }
                    return AsyncThrowingStream { continuation in events.setValue(continuation) }
                },
                pause: { [self] in calls.withValue { $0.append("pause") } },
                resume: { [self] in calls.withValue { $0.append("resume") } },
                stop: { [self] in calls.withValue { $0.append("stop") } }
            )
        }

        func send(_ event: ReaderSpeechClient.Event) {
            _ = events.withValue { $0?.yield(event) }
        }
    }

    private func makeStore(_ voice: Voice, startingAt first: Int? = nil) -> TestStoreOf<ReaderSpeechFeature> {
        TestStore(initialState: ReaderSpeechFeature.State()) {
            ReaderSpeechFeature()
        } withDependencies: {
            $0.readerSpeechClient = voice.client
            $0.readerProgressClient.firstPassageOnScreen = { _ in first }
        }
    }

    private func listen(_ store: TestStoreOf<ReaderSpeechFeature>, startingAt first: Int? = nil) async {
        await store.send(.listenTapped(blocks: Self.blocks, title: "Floors")) {
            $0.isSpeaking = true
            $0.currentBlocks = Self.blocks
            $0.title = "Floors"
        }
        await store.receive(.startFound(sequence: first)) {
            $0.currentSequence = first ?? 0
            $0.followRequest = 1
        }
    }

    @Test
    func listeningReadsToTheEndAndLeavesNothingBehind() async {
        let voice = Voice()
        let store = makeStore(voice)
        await listen(store)
        expectNoDifference(voice.starts.value, [[0, 1, 2, 3]])
        #expect(voice.configs.value.first?.title == "Floors")

        voice.send(.didStart(sequence: 1))
        await store.receive(.speechEvent(.didStart(sequence: 1))) {
            $0.currentSequence = 1
        }

        voice.send(.didFinishAll)
        await store.receive(.speechEvent(.didFinishAll)) {
            $0.isSpeaking = false
            $0.currentSequence = nil
            $0.currentBlocks = []
        }
    }

    /// The page goes along with the reading, so starting at the top would
    /// take a reader who is halfway away from there.
    @Test
    func listeningStartsWhereTheReaderIs() async {
        let voice = Voice()
        let store = makeStore(voice, startingAt: 2)
        await listen(store, startingAt: 2)
        expectNoDifference(voice.starts.value, [[2, 3]])
        #expect(store.state.canSkipBackward)
        await stop(store)
    }

    @Test
    func skippingForwardDoesNotLoseTheWayBack() async {
        let voice = Voice()
        let store = makeStore(voice)
        await listen(store)
        #expect(!store.state.canSkipBackward)

        await store.send(.skipForwardTapped) {
            $0.currentSequence = 1
            $0.followRequest = 2
        }
        await store.send(.skipForwardTapped) {
            $0.currentSequence = 2
            $0.followRequest = 3
        }
        await store.send(.skipBackwardTapped) {
            $0.currentSequence = 1
            $0.followRequest = 4
        }
        expectNoDifference(voice.starts.value, [[0, 1, 2, 3], [1, 2, 3], [2, 3], [1, 2, 3]])
        await stop(store)
    }

    /// Scrolling away is a choice, and a new speed is no reason to undo it.
    @Test
    func aNewSpeedStartsTheSentenceAgainWithoutMovingThePage() async {
        let voice = Voice()
        let store = makeStore(voice)
        await listen(store)
        voice.send(.didStart(sequence: 2))
        await store.receive(.speechEvent(.didStart(sequence: 2))) {
            $0.currentSequence = 2
        }
        await store.send(.followingChanged(false)) {
            $0.isFollowing = false
        }

        await store.send(.rateChanged(1.5)) {
            $0.rate = 1.5
        }
        expectNoDifference(voice.starts.value.last, [2, 3])
        #expect(voice.configs.value.last?.rate == 1.5)

        await store.send(.followTapped) {
            $0.isFollowing = true
            $0.followRequest = 2
        }
        await stop(store)
    }

    @Test
    func theButtonsOnTheLockScreenDoWhatThoseInTheAppDo() async {
        let voice = Voice()
        let store = makeStore(voice)
        await listen(store)

        voice.send(.remoteCommand(.pause))
        await store.receive(.speechEvent(.remoteCommand(.pause)))
        await store.receive(.pauseTapped) {
            $0.isPaused = true
        }
        voice.send(.remoteCommand(.togglePlayPause))
        await store.receive(.speechEvent(.remoteCommand(.togglePlayPause)))
        await store.receive(.resumeTapped) {
            $0.isPaused = false
        }
        voice.send(.remoteCommand(.next))
        await store.receive(.speechEvent(.remoteCommand(.next)))
        await store.receive(.skipForwardTapped) {
            $0.currentSequence = 1
            $0.followRequest = 2
        }
        expectNoDifference(voice.calls.value, ["pause", "resume"])
        await stop(store)
    }

    /// After a phone call the voice has nothing left to go on with.
    @Test
    func resumingAfterAnInterruptionStartsTheSentenceAgain() async {
        let voice = Voice()
        let store = makeStore(voice)
        await listen(store)
        voice.send(.didStart(sequence: 1))
        await store.receive(.speechEvent(.didStart(sequence: 1))) {
            $0.currentSequence = 1
        }
        voice.send(.interrupted)
        await store.receive(.speechEvent(.interrupted)) {
            $0.isPaused = true
            $0.isInterrupted = true
        }

        voice.send(.remoteCommand(.play))
        await store.receive(.speechEvent(.remoteCommand(.play)))
        await store.receive(.resumeTapped) {
            $0.isPaused = false
            $0.isInterrupted = false
        }
        expectNoDifference(voice.starts.value, [[0, 1, 2, 3], [1, 2, 3]])
        await stop(store)
    }

    private func stop(_ store: TestStoreOf<ReaderSpeechFeature>) async {
        await store.send(.stopTapped) {
            $0.finish()
        }
    }
}
