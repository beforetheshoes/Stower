import Dependencies
import FluidAudio
import Foundation

/// Mono PCM audio for one spoken unit.
public struct SpeechAudio: Equatable, Sendable {
    public var samples: [Float]
    public var sampleRate: Double

    public init(samples: [Float], sampleRate: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
    }
}

/// The on-device neural text-to-speech engine that powers Listen mode.
///
/// Apple does not give third-party apps Siri's voices on iOS, and the voices
/// it does provide sound synthetic, so narration runs through Kokoro on Core
/// ML instead. The model is downloaded once, on first use, and everything
/// after that works offline.
public struct NeuralSpeechEngineClient: Sendable {
    /// Whether the model is already loaded in memory.
    public var isReady: @Sendable () async -> Bool
    /// Downloads the model if needed and loads it. Safe to call repeatedly.
    public var prepare: @Sendable () async throws -> Void
    public var synthesize: @Sendable (
        _ text: String,
        _ voice: ReaderSpeechVoice,
        _ speed: Float
    ) async throws -> SpeechAudio

    public init(
        isReady: @escaping @Sendable () async -> Bool,
        prepare: @escaping @Sendable () async throws -> Void,
        synthesize: @escaping @Sendable (String, ReaderSpeechVoice, Float) async throws -> SpeechAudio
    ) {
        self.isReady = isReady
        self.prepare = prepare
        self.synthesize = synthesize
    }
}

extension NeuralSpeechEngineClient {
    /// Where each stage of the voice model runs. Shared between the Neural
    /// Engine and the processor, these two stages mishandle sentences of 48
    /// tokens, about one in twenty: after the first one, each throws and ends
    /// the narration, and on some chips the app crashes. They are small, and
    /// right on the processor alone.
    static var computeUnits: KokoroAneComputeUnits {
        var units = KokoroAneComputeUnits.default
        units.postAlbert = .cpuOnly
        units.alignment = .cpuOnly
        return units
    }

    public static var live: NeuralSpeechEngineClient {
        let manager = KokoroAneManager(
            defaultVoice: ReaderSpeechVoice.default.rawValue,
            directory: modelsDirectory(),
            computeUnits: computeUnits
        )
        let preparation = SharedPreparation { try await manager.initialize() }
        return NeuralSpeechEngineClient(
            isReady: { await manager.isAvailable() },
            prepare: { try await preparation.run() },
            synthesize: { text, voice, speed in
                let result = try await manager.synthesizeDetailed(
                    text: text,
                    voice: voice.rawValue,
                    speed: speed
                )
                return SpeechAudio(samples: result.samples, sampleRate: Double(result.sampleRate))
            }
        )
    }

    /// Silent, instant engine for tests and previews.
    public static var noop: NeuralSpeechEngineClient {
        NeuralSpeechEngineClient(
            isReady: { true },
            prepare: {},
            synthesize: { _, _, _ in SpeechAudio(samples: [], sampleRate: 24_000) }
        )
    }

    /// Models live in Application Support and are excluded from backups: they
    /// are large and can always be downloaded again.
    private static func modelsDirectory() -> URL? {
        guard let support = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        else { return nil }
        var directory = support.appendingPathComponent("SpeechModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        return directory
    }
}

/// Lets everyone who needs the voice wait for the same download.
///
/// Each skip starts the reading again. While the voice is still on its way,
/// that would start another download into the same folder, and the two remove
/// each other's files. Nor does stopping the reading throw away what has
/// arrived: the download goes on for the next time.
actor SharedPreparation {
    private let work: @Sendable () async throws -> Void
    private var current: Task<Void, any Error>?

    init(_ work: @escaping @Sendable () async throws -> Void) {
        self.work = work
    }

    func run() async throws {
        if let current {
            return try await current.value
        }
        let work = self.work
        let task = Task { try await work() }
        current = task
        defer { current = nil }
        try await task.value
    }
}

private enum NeuralSpeechEngineClientKey: DependencyKey {
    static let liveValue: NeuralSpeechEngineClient = .live
    static var testValue: NeuralSpeechEngineClient { .noop }
    static var previewValue: NeuralSpeechEngineClient { .noop }
}

extension DependencyValues {
    public var neuralSpeechEngine: NeuralSpeechEngineClient {
        get { self[NeuralSpeechEngineClientKey.self] }
        set { self[NeuralSpeechEngineClientKey.self] = newValue }
    }
}
