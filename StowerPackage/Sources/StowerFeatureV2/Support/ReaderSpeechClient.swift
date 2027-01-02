import Dependencies
import Foundation

public struct ReaderSpeechClient: Sendable {
    public struct Config: Equatable, Sendable {
        var voice: ReaderSpeechVoice
        /// Playback speed multiplier, where 1.0 is the voice's natural pace.
        var rate: Float
        /// What the lock screen and Control Center say is playing.
        var title: String

        public init(voice: ReaderSpeechVoice = .default, rate: Float = 1.0, title: String = "") {
            self.voice = voice
            self.rate = rate
            self.title = title
        }
    }

    public enum Event: Equatable, Sendable {
        /// The voice model is being downloaded or loaded; nothing is audible yet.
        case preparingVoice
        case didStart(sequence: Int)
        case didFinishAll
        case didCancel
        /// Something else took over the sound, such as a phone call, or the
        /// headphones were taken out. Reading goes on only when asked to, and
        /// then has to be started again.
        case interrupted
        /// A button on the lock screen, in Control Center or on headphones.
        case remoteCommand(RemoteCommand)
    }

    public enum RemoteCommand: Equatable, Sendable {
        case play
        case pause
        case togglePlayPause
        case next
        case previous
    }

    public var start: @Sendable (_ blocks: [SpeechBlock], _ config: Config) -> AsyncThrowingStream<Event, Error>
    public var pause: @Sendable () async -> Void
    public var resume: @Sendable () async -> Void
    public var stop: @Sendable () async -> Void
}

extension ReaderSpeechClient {
    public static let live: ReaderSpeechClient = {
        ReaderSpeechClient(
            start: { blocks, config in
                AsyncThrowingStream { continuation in
                    @Dependency(\.neuralSpeechEngine)
                    var engine
                    Task { @MainActor in
                        NeuralReaderSpeechDriverHolder.shared.start(
                            blocks: blocks,
                            config: config,
                            engine: engine,
                            continuation: continuation
                        )
                    }
                }
            },
            pause: {
                await MainActor.run {
                    NeuralReaderSpeechDriverHolder.shared.pause()
                }
            },
            resume: {
                await MainActor.run {
                    NeuralReaderSpeechDriverHolder.shared.resume()
                }
            },
            stop: {
                await MainActor.run {
                    NeuralReaderSpeechDriverHolder.shared.stop()
                }
            }
        )
    }()

    public static let test = ReaderSpeechClient(
        start: { _, _ in
            AsyncThrowingStream { continuation in
                continuation.finish()
            }
        },
        pause: {},
        resume: {},
        stop: {}
    )
}

private enum ReaderSpeechClientKey: DependencyKey {
    static let liveValue: ReaderSpeechClient = .live
    static let testValue: ReaderSpeechClient = .test
}

extension DependencyValues {
    var readerSpeechClient: ReaderSpeechClient {
        get { self[ReaderSpeechClientKey.self] }
        set { self[ReaderSpeechClientKey.self] = newValue }
    }
}
