import ComposableArchitecture
import Foundation

@Reducer
public struct ReaderSpeechFeature {
    public init() {}

    static let speeds: [Float] = [0.8, 1.0, 1.2, 1.5]

    @ObservableState
    public struct State: Equatable {
        var isSpeaking = false
        var isPaused = false
        /// True while the voice model downloads or loads, before any audio.
        var isPreparingVoice = false
        /// True when something else took the sound. Nothing is left to
        /// resume then, and the sentence has to be started again.
        var isInterrupted = false
        /// Raw value of the chosen `ReaderSpeechVoice`; nil means the default.
        var selectedVoiceID: String?
        /// Playback speed multiplier, where 1.0 is the voice's natural pace.
        var rate: Float = 1.0
        var title = ""

        var voice: ReaderSpeechVoice { ReaderSpeechVoice.resolve(selectedVoiceID) }

        /// The chosen voice, for a menu of all of them.
        var voiceID: String? { voice.rawValue }

        /// The `sequence` of the sentence being read. Several sentences can
        /// share a block of the document, and its `index`.
        var currentSequence: Int?

        /// Every sentence of the article, in order, while it is being read.
        var currentBlocks = [SpeechBlock]()

        /// Whether the page is keeping up with the reading. It lets go when
        /// the reader scrolls away.
        var isFollowing = true
        /// Goes up each time the page has to go to the sentence being read,
        /// wherever it is.
        var followRequest = 0

        var errorMessage: String?

        var canSkipBackward: Bool {
            guard let currentSequence, let first = currentBlocks.first else { return false }
            return currentSequence > first.sequence
        }

        var canSkipForward: Bool {
            guard let currentSequence, let last = currentBlocks.last else { return false }
            return currentSequence < last.sequence
        }

        mutating func finish() {
            isSpeaking = false
            isPaused = false
            isPreparingVoice = false
            isInterrupted = false
            isFollowing = true
            currentSequence = nil
            currentBlocks = []
        }
    }

    public enum Action: Equatable {
        case loadPreferences
        case preferencesLoaded(ReaderSpeechPreferences)

        case listenTapped(blocks: [SpeechBlock], title: String)
        case startFound(sequence: Int?)
        case pauseTapped
        case resumeTapped
        case stopTapped
        case skipBackwardTapped
        case skipForwardTapped
        case followTapped
        case followingChanged(Bool)
        case errorDismissed

        case speechEvent(ReaderSpeechClient.Event)
        case speechFailed(String)

        case rateChanged(Float)
        case voiceChanged(String?)
    }

    private enum CancelID {
        case speech
    }

    @Dependency(\.readerProgressClient)
    var progressClient
    @Dependency(\.readerSpeechClient)
    var speechClient
    @Dependency(\.readerSpeechPreferencesClient)
    var preferencesClient

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .loadPreferences:
                let preferencesClient = self.preferencesClient
                return .run { send in
                    let prefs = preferencesClient.load()
                    await send(.preferencesLoaded(prefs))
                }

            case .preferencesLoaded(let prefs):
                state.selectedVoiceID = prefs.voiceID
                state.rate = max(0.2, min(prefs.rate, 2.0))
                return .none

            case let .listenTapped(blocks, title):
                guard !blocks.isEmpty else {
                    state.errorMessage = "Nothing to read."
                    return .none
                }
                state.errorMessage = nil
                state.isSpeaking = true
                state.currentBlocks = blocks
                state.title = title
                // The page goes along with the reading, so starting at the
                // top would take the reader away from where they are.
                return .run { [progressClient] send in
                    await send(.startFound(sequence: progressClient.firstPassageOnScreen(blocks)))
                }
                .cancellable(id: CancelID.speech, cancelInFlight: true)

            case .startFound(let sequence):
                guard state.isSpeaking else { return .none }
                return speak(from: sequence, state: &state)

            case .pauseTapped:
                state.isPaused = true
                let speechClient = self.speechClient
                return .run { _ in
                    await speechClient.pause()
                }

            case .resumeTapped:
                if state.isInterrupted {
                    return speak(from: state.currentSequence, state: &state, goesToPassage: false)
                }
                state.isPaused = false
                let speechClient = self.speechClient
                return .run { _ in
                    await speechClient.resume()
                }

            case .stopTapped:
                state.finish()
                let speechClient = self.speechClient
                return .run { _ in
                    await speechClient.stop()
                }
                .concatenate(with: .cancel(id: CancelID.speech))

            case .skipBackwardTapped:
                guard let current = state.currentSequence,
                      let previous = state.currentBlocks.last(where: { $0.sequence < current })
                else { return .none }
                return speak(from: previous.sequence, state: &state)

            case .skipForwardTapped:
                guard let current = state.currentSequence,
                      let next = state.currentBlocks.first(where: { $0.sequence > current })
                else { return .none }
                return speak(from: next.sequence, state: &state)

            case .followTapped:
                state.isFollowing = true
                state.followRequest += 1
                return .none

            case .followingChanged(let isFollowing):
                guard state.isSpeaking else { return .none }
                state.isFollowing = isFollowing
                return .none

            case .errorDismissed:
                state.errorMessage = nil
                return .none

            case .rateChanged(let value):
                state.rate = max(0.2, min(value, 2.0))
                return savePreferencesAndRestart(state: &state)

            case .voiceChanged(let id):
                state.selectedVoiceID = id
                return savePreferencesAndRestart(state: &state)

            case .speechEvent(let event):
                return speechEvent(event, state: &state)

            case .speechFailed(let message):
                state.finish()
                state.errorMessage = message
                return .cancel(id: CancelID.speech)
            }
        }
    }

    private func speechEvent(_ event: ReaderSpeechClient.Event, state: inout State) -> EffectOf<Self> {
        switch event {
        case .preparingVoice:
            state.isPreparingVoice = true
            return .none

        case .didStart(let sequence):
            state.isPreparingVoice = false
            state.currentSequence = sequence
            return .none

        case .didFinishAll, .didCancel:
            state.finish()
            return .cancel(id: CancelID.speech)

        case .interrupted:
            state.isPaused = true
            state.isPreparingVoice = false
            state.isInterrupted = true
            return .none

        case .remoteCommand(let command):
            switch command {
            case .play:
                return state.isPaused ? .send(.resumeTapped) : .none
            case .pause:
                return state.isPaused ? .none : .send(.pauseTapped)
            case .togglePlayPause:
                return .send(state.isPaused ? .resumeTapped : .pauseTapped)
            case .next:
                return .send(.skipForwardTapped)
            case .previous:
                return .send(.skipBackwardTapped)
            }
        }
    }

    /// Reads from the sentence `sequence` to the end, or everything. The
    /// voice cannot jump within what it was given, so a skip starts it again.
    private func speak(
        from sequence: Int?,
        state: inout State,
        goesToPassage: Bool = true
    ) -> EffectOf<Self> {
        let blocks = sequence.map { first in state.currentBlocks.filter { $0.sequence >= first } }
            ?? state.currentBlocks
        guard let first = blocks.first else { return .none }
        state.isPaused = false
        state.isInterrupted = false
        if goesToPassage {
            state.isFollowing = true
            state.followRequest += 1
        }
        state.currentSequence = first.sequence

        let config = ReaderSpeechClient.Config(voice: state.voice, rate: state.rate, title: state.title)
        let speechClient = self.speechClient
        return .run { send in
            do {
                for try await event in speechClient.start(blocks, config) {
                    await send(.speechEvent(event))
                }
            } catch {
                await send(.speechFailed(error.localizedDescription))
            }
        }
        .cancellable(id: CancelID.speech, cancelInFlight: true)
    }

    /// Sentences are made ahead with the speed and voice of the time, so the
    /// one being read starts again to let a change be heard.
    private func savePreferencesAndRestart(state: inout State) -> EffectOf<Self> {
        let preferencesClient = self.preferencesClient
        let snapshot = ReaderSpeechPreferences(voiceID: state.selectedVoiceID, rate: state.rate)
        let save: EffectOf<Self> = .run { _ in
            preferencesClient.save(snapshot)
        }
        // Before the first sentence is found, the new choice is used anyway.
        guard state.isSpeaking, let current = state.currentSequence else { return save }
        return .merge(save, speak(from: current, state: &state, goesToPassage: false))
    }
}
