import AVFoundation
import Foundation

@MainActor
enum NeuralReaderSpeechDriverHolder {
    static let shared = NeuralReaderSpeechDriver()
}

/// Plays a queue of speech units through `AVAudioEngine`, synthesizing each
/// with the neural engine a little ahead of playback so narration starts
/// after one sentence's worth of work and never stalls between sentences.
@MainActor
final class NeuralReaderSpeechDriver {
    /// How many upcoming units are synthesized while the current one plays.
    private static let lookAhead = 2

    private let audioEngine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var connectedSampleRate: Double?

    private var continuation: AsyncThrowingStream<ReaderSpeechClient.Event, Error>.Continuation?
    /// Identifies the current playback run. Anything that outlives its run
    /// (a late callback, a stream termination) checks this before acting.
    private var session: UUID?
    /// The run whose events are still being received. It outlasts the run
    /// itself when the sound is interrupted.
    private var listener: UUID?
    private var playbackTask: Task<Void, Never>?
    private var prefetch = [Int: Task<SpeechAudio, Error>]()
    private var isPaused = false
    private let nowPlaying = ReaderNowPlaying()
    private var release: Task<Void, Never>?
    private var soundChanges: Task<Void, Never>?

    init() {
        audioEngine.attach(player)
        #if canImport(UIKit)
        soundChanges = Task { await followSoundChanges() }
        #endif
    }

    func start(
        blocks: [SpeechBlock],
        config: ReaderSpeechClient.Config,
        engine: NeuralSpeechEngineClient,
        continuation: AsyncThrowingStream<ReaderSpeechClient.Event, Error>.Continuation
    ) {
        stop()
        release?.cancel()

        let runID = UUID()
        session = runID
        listener = runID
        isPaused = false
        self.continuation = continuation
        nowPlaying.start(title: config.title) { continuation.yield(.remoteCommand($0)) }
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.listener == runID else { return }
                self.stop()
            }
        }

        playbackTask = Task { [weak self] in
            await self?.run(blocks: blocks, config: config, engine: engine, runID: runID)
        }
    }

    func pause() {
        isPaused = true
        player.pause()
        nowPlaying.setPlaying(false)
    }

    func resume() {
        isPaused = false
        if audioEngine.isRunning {
            player.play()
        }
        nowPlaying.setPlaying(true)
    }

    func stop() {
        let hadSession = session != nil
        endRun()
        if hadSession {
            continuation?.yield(.didCancel)
        }
        finish()
    }

    /// Stops the sound and everything that was being prepared for it.
    private func endRun() {
        session = nil
        playbackTask?.cancel()
        playbackTask = nil
        for task in prefetch.values {
            task.cancel()
        }
        prefetch.removeAll()
        player.stop()
        audioEngine.stop()
    }

    private func finish(throwing error: (any Error)? = nil) {
        listener = nil
        continuation?.finish(throwing: error)
        continuation = nil
        // A skip ends one run and starts the next. Other apps get the sound
        // back, and the lock screen lets go, only when no run follows.
        release?.cancel()
        release = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, self.listener == nil else { return }
            self.nowPlaying.end()
            #if canImport(UIKit)
            _ = try? await AVAudioSession.sharedInstance().deactivate(options: .notifyOthersOnDeactivation)
            #endif
        }
    }

    private func run(
        blocks: [SpeechBlock],
        config: ReaderSpeechClient.Config,
        engine: NeuralSpeechEngineClient,
        runID: UUID
    ) async {
        let speed = max(0.5, min(config.rate, 2.0))
        do {
            if await !engine.isReady() {
                continuation?.yield(.preparingVoice)
            }
            try await engine.prepare()
            guard session == runID else { return }

            #if canImport(UIKit)
            // Letting go of the sound takes a moment, and must not end after
            // this has asked for it again.
            await release?.value
            await configureAudioSessionForPlayback()
            guard session == runID else { return }
            #endif

            for index in blocks.indices {
                guard session == runID else { return }

                // Keep the next few units in flight while this one plays.
                let upperBound = min(index + Self.lookAhead, blocks.count - 1)
                for upcoming in index...upperBound where prefetch[upcoming] == nil {
                    let text = blocks[upcoming].text
                    prefetch[upcoming] = Task {
                        try await engine.synthesize(text, config.voice, speed)
                    }
                }

                guard let pending = prefetch[index] else { continue }
                let audio = try await pending.value
                prefetch[index] = nil
                guard session == runID else { return }
                guard let buffer = Self.makeBuffer(from: audio) else { continue }

                try startEngineIfNeeded(sampleRate: audio.sampleRate)
                continuation?.yield(.didStart(sequence: blocks[index].sequence))
                await play(buffer)
            }

            guard session == runID else { return }
            endRun()
            continuation?.yield(.didFinishAll)
            finish()
        } catch is CancellationError {
            return
        } catch {
            guard session == runID else { return }
            endRun()
            finish(throwing: error)
        }
    }

    /// Schedules one buffer and returns once it has been heard (or playback
    /// was stopped). While paused the player holds the buffer, so this simply
    /// keeps waiting.
    private func play(_ buffer: AVAudioPCMBuffer) async {
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                finished.resume()
            }
            if !isPaused {
                player.play()
            }
        }
    }

    private func startEngineIfNeeded(sampleRate: Double) throws {
        if connectedSampleRate != sampleRate {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
                return
            }
            audioEngine.stop()
            audioEngine.disconnectNodeOutput(player)
            audioEngine.connect(player, to: audioEngine.mainMixerNode, format: format)
            connectedSampleRate = sampleRate
        }
        if !audioEngine.isRunning {
            audioEngine.prepare()
            try audioEngine.start()
        }
    }

    private static func makeBuffer(from audio: SpeechAudio) -> AVAudioPCMBuffer? {
        guard !audio.samples.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: audio.sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(audio.samples.count)
              ),
              let channel = buffer.floatChannelData?[0]
        else { return nil }
        buffer.frameLength = buffer.frameCapacity
        audio.samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                channel.update(from: base, count: source.count)
            }
        }
        return buffer
    }

    #if canImport(UIKit)
    private func configureAudioSessionForPlayback() async {
        // Speak even with the silent switch on. Other audio stops, as it does
        // for a podcast: the lock screen has controls only for an app that
        // does not share the sound.
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio)
            _ = try await session.activate()
        } catch {
            // Non-fatal: playback still works with the default session.
        }
    }

    private enum SoundChange: Sendable {
        case lost
        case returned
    }

    private func followSoundChanges() async {
        let center = NotificationCenter.default
        async let interruptions: Void = {
            for await change in center.notifications(named: AVAudioSession.interruptionNotification)
                .compactMap({ Self.interruption($0) }) {
                await self.soundChanged(change)
            }
        }()
        async let routes: Void = {
            for await change in center.notifications(named: AVAudioSession.routeChangeNotification)
                .compactMap({ Self.routeChange($0) }) {
                await self.soundChanged(change)
            }
        }()
        _ = await (interruptions, routes)
    }

    private func soundChanged(_ change: SoundChange) {
        switch change {
        case .lost:
            guard session != nil else { return }
            endRun()
            nowPlaying.setPlaying(false)
            continuation?.yield(.interrupted)
        case .returned:
            guard session == nil, !isPaused else { return }
            continuation?.yield(.remoteCommand(.play))
        }
    }

    nonisolated private static func interruption(_ notification: Notification) -> SoundChange? {
        guard let info = notification.userInfo,
              let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt)
                  .flatMap(AVAudioSession.InterruptionType.init)
        else { return nil }
        if type == .began {
            return .lost
        }
        let options = (info[AVAudioSessionInterruptionOptionKey] as? UInt)
            .map(AVAudioSession.InterruptionOptions.init) ?? []
        return options.contains(.shouldResume) ? .returned : nil
    }

    nonisolated private static func routeChange(_ notification: Notification) -> SoundChange? {
        let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
            .flatMap(AVAudioSession.RouteChangeReason.init)
        return reason == .oldDeviceUnavailable ? .lost : nil
    }
    #endif
}
