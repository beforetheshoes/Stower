import Foundation
import MediaPlayer

/// Puts what is being read aloud, and the buttons for it, on the lock screen
/// and in Control Center, and answers the buttons on headphones.
@MainActor
final class ReaderNowPlaying {
    typealias Handler = @Sendable (ReaderSpeechClient.RemoteCommand) -> Void

    private var targets = [(command: MPRemoteCommand, target: Any)]()

    func start(title: String, handler: @escaping Handler) {
        removeTargets()
        let center = MPRemoteCommandCenter.shared()
        targets = [
            (center.playCommand, .play),
            (center.pauseCommand, .pause),
            (center.togglePlayPauseCommand, .togglePlayPause),
            (center.nextTrackCommand, .next),
            (center.previousTrackCommand, .previous),
        ].map { command, meaning in
            command.isEnabled = true
            return (command, Self.addTarget(to: command, meaning: meaning, handler: handler))
        }
        let type = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title, MPNowPlayingInfoPropertyMediaType: type
        ]
        setPlaying(true)
    }

    func setPlaying(_ isPlaying: Bool) {
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        #if os(macOS)
        center.playbackState = isPlaying ? .playing : .paused
        #endif
    }

    func end() {
        removeTargets()
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        #if os(macOS)
        center.playbackState = .stopped
        #endif
    }

    private func removeTargets() {
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets = []
    }

    /// Outside the main actor, because the system does not say where it calls
    /// a command from.
    nonisolated private static func addTarget(
        to command: MPRemoteCommand,
        meaning: ReaderSpeechClient.RemoteCommand,
        handler: @escaping Handler
    ) -> Any {
        command.addTarget { _ in
            handler(meaning)
            return .success
        }
    }
}
