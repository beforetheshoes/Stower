import ComposableArchitecture
import Foundation
@testable import StowerFeature
import Testing

@Suite
struct ReaderNeuralSpeechTests {
    @Test
    func storedSystemVoiceIdentifiersFallBackToTheDefaultVoice() {
        #expect(ReaderSpeechVoice.resolve(nil) == .heart)
        #expect(ReaderSpeechVoice.resolve("com.apple.voice.premium.en-US.Zoe") == .heart)
        #expect(ReaderSpeechVoice.resolve("bm_george") == .george)
    }

    /// The tests that run the real voice are opt-in, so this one holds the
    /// setting they depend on in every run.
    @Test
    func stagesThatMishandleSomeSentencesRunOnTheProcessor() {
        let units = NeuralSpeechEngineClient.computeUnits
        #expect(units.postAlbert == .cpuOnly)
        #expect(units.alignment == .cpuOnly)
    }

    @MainActor
    @Test
    func listeningUsesTheChosenVoiceAndShowsPreparationUntilAudioStarts() async {
        let configs = LockIsolated<[ReaderSpeechClient.Config]>([])
        let (events, continuation) = AsyncThrowingStream<ReaderSpeechClient.Event, Error>.makeStream()
        let block = SpeechBlock(index: 3, kind: .paragraph, text: "Hello there.", sequence: 0)

        var state = ReaderSpeechFeature.State()
        state.selectedVoiceID = ReaderSpeechVoice.bella.rawValue
        state.rate = 1.2
        let store = TestStore(initialState: state) {
            ReaderSpeechFeature()
        } withDependencies: {
            $0.readerSpeechClient.start = { _, config in
                configs.withValue { $0.append(config) }
                return events
            }
        }

        await store.send(.listenTapped(blocks: [block], title: "")) {
            $0.isSpeaking = true
            $0.currentBlocks = [block]
        }
        await store.receive(.startFound(sequence: nil)) {
            $0.currentSequence = 0
            $0.followRequest = 1
        }
        #expect(configs.value == [ReaderSpeechClient.Config(voice: .bella, rate: 1.2)])

        continuation.yield(.preparingVoice)
        await store.receive(.speechEvent(.preparingVoice)) {
            $0.isPreparingVoice = true
        }

        continuation.yield(.didStart(sequence: 0))
        await store.receive(.speechEvent(.didStart(sequence: 0))) {
            $0.isPreparingVoice = false
        }

        continuation.yield(.didFinishAll)
        await store.receive(.speechEvent(.didFinishAll)) {
            $0.isSpeaking = false
            $0.currentSequence = nil
            $0.currentBlocks = []
        }
        continuation.finish()
    }

    /// Two downloads at once removed each other's files, so skipping before
    /// the voice had arrived ended the reading with an error.
    @Test
    func skippingWhileTheVoiceArrivesDoesNotStartAnotherDownload() async throws {
        struct Offline: Error {}
        let downloads = LockIsolated(0)
        let (arrived, arrives) = AsyncStream<Void>.makeStream()
        let preparation = SharedPreparation {
            downloads.withValue { $0 += 1 }
            for await _ in arrived { break }
            if downloads.value == 2 {
                throw Offline()
            }
        }

        let readings = (0..<5).map { _ in Task { try await preparation.run() } }
        readings[0].cancel()
        while downloads.value == 0 { await Task.yield() }
        for _ in 0..<100 { await Task.yield() }
        arrives.yield()
        for reading in readings { try await reading.value }
        #expect(downloads.value == 1)

        // One that failed is tried again by the next reading.
        arrives.finish()
        await #expect(throws: Offline.self) { try await preparation.run() }
        try await preparation.run()
        #expect(downloads.value == 3)
    }

    @MainActor
    @Test
    func aFailedVoiceDownloadClearsThePreparingState() async {
        struct Offline: Error, LocalizedError {
            var errorDescription: String? { "The voice could not be downloaded." }
        }
        let block = SpeechBlock(index: 0, kind: .paragraph, text: "Hello.")
        let store = TestStore(initialState: ReaderSpeechFeature.State()) {
            ReaderSpeechFeature()
        } withDependencies: {
            $0.readerSpeechClient.start = { _, _ in
                AsyncThrowingStream { continuation in
                    continuation.yield(.preparingVoice)
                    continuation.finish(throwing: Offline())
                }
            }
        }

        await store.send(.listenTapped(blocks: [block], title: "")) {
            $0.isSpeaking = true
            $0.currentBlocks = [block]
        }
        await store.receive(.startFound(sequence: nil)) {
            $0.currentSequence = 0
            $0.followRequest = 1
        }
        await store.receive(.speechEvent(.preparingVoice)) {
            $0.isPreparingVoice = true
        }
        await store.receive(.speechFailed("The voice could not be downloaded.")) {
            $0.isSpeaking = false
            $0.isPreparingVoice = false
            $0.currentSequence = nil
            $0.currentBlocks = []
            $0.errorMessage = "The voice could not be downloaded."
        }
    }
}

/// Exercises the real Kokoro engine. Opt-in because the first run downloads
/// the model (about 100 MB): `STOWER_RUN_NEURAL_SPEECH_TESTS=1 swift test`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["STOWER_RUN_NEURAL_SPEECH_TESTS"] == "1"))
struct NeuralSpeechEngineIntegrationTests {
    @Test
    func liveEngineSynthesizesAudibleSpeech() async throws {
        let engine = NeuralSpeechEngineClient.live
        try await engine.prepare()
        #expect(await engine.isReady())

        let normal = try await engine.synthesize("Stower reads this sentence aloud.", .heart, 1.0)
        #expect(normal.sampleRate == 24_000)
        #expect(normal.samples.count > 12_000)
        #expect(normal.samples.contains { abs($0) > 0.01 })

        // A higher speed yields a shorter clip for the same text.
        let fast = try await engine.synthesize("Stower reads this sentence aloud.", .heart, 1.5)
        #expect(fast.samples.count < normal.samples.count)
    }

    /// Each of these comes to 48 tokens, a length Core ML got wrong from the
    /// second time on, which ended the narration with an error.
    @Test
    func liveEngineReadsSeveralSentencesOfTheSameLength() async throws {
        let engine = NeuralSpeechEngineClient.live
        try await engine.prepare()

        for sentence in [
            "Your next meeting is the design review at four.",
            "Lunch with Sam moves to three, so plan ahead.",
            "Opponent plays a one space jump at D ten.",
            "Your next meeting is the design review at four.",
        ] {
            let audio = try await engine.synthesize(sentence, .heart, 1.0)
            #expect(audio.samples.count > 12_000)
            #expect(!audio.samples.contains { !$0.isFinite })
            #expect(audio.samples.contains { abs($0) > 0.01 })
        }
    }
}
