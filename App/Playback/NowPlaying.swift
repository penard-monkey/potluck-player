// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if !os(tvOS)
import MediaPlayer

/// What is playing, for the system: the controls of AirPods and other
/// headphones, the Lock Screen, Control Center and, on the Mac, the media
/// keys and the menu bar's Now Playing. They come as remote commands,
/// which go to `PlaybackModel`; the title and time go to Now Playing.
/// When what plays is part of an ordered list, next and previous track
/// (an AirPods double or triple press, the Lock Screen's buttons) are its
/// Next and Previous.
///
/// One playback at a time owns them: the next episode's takes them over
/// before the last one has finished, so only the owner can let them go.
/// With nothing playing every command is off. The title is shown by the
/// system only, never logged.
@MainActor
final class NowPlaying {
    static let shared = NowPlaying()

    private weak var owner: PlaybackModel?
    private var targets: [(MPRemoteCommand, Any)] = []

    private var center: MPRemoteCommandCenter { .shared() }

    /// `model` is what plays now: the commands go to it.
    func take(for model: PlaybackModel) {
        release()
        owner = model
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipBackwardCommand.preferredIntervals = [10]
        add(center.playCommand) { $0.play() }
        add(center.pauseCommand) { $0.pause() }
        add(center.togglePlayPauseCommand) { $0.togglePause() }
        add(center.skipForwardCommand) { $0.skip(by: .seconds(30)) }
        add(center.skipBackwardCommand) { $0.skip(by: .seconds(-10)) }
        if model.offersNextAndPrevious {
            add(center.nextTrackCommand) { $0.skipToNext() }
            add(center.previousTrackCommand) { $0.skipToPrevious() }
        }
        let position = center.changePlaybackPositionCommand
        position.isEnabled = true
        targets.append((position, position.addTarget { [weak self] event in
            MainActor.assumeIsolated {
                guard let model = self?.owner, model.canBeControlled,
                      let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
                model.seek(to: .milliseconds(Int(event.positionTime * 1000)))
                return .success
            }
        }))
        update(model)
    }

    /// What the system shows, from the model as it is now: called when it
    /// starts, pauses, seeks or changes speed, and as it plays.
    func update(_ model: PlaybackModel) {
        guard model === owner else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: model.detail ?? model.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: model.position.inSeconds,
            MPNowPlayingInfoPropertyPlaybackRate: model.phase == .playing ? model.rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if model.detail != nil { info[MPMediaItemPropertyAlbumTitle] = model.title }
        if let duration = model.duration { info[MPMediaItemPropertyPlaybackDuration] = duration.inSeconds }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if model.sitting != nil {
            center.nextTrackCommand.isEnabled = model.canGoNext
            center.previousTrackCommand.isEnabled = model.canGoPrevious
        }
        #if os(macOS)
        // The Mac shows the state it is told, not the one the rate implies.
        MPNowPlayingInfoCenter.default().playbackState = switch model.phase {
        case .playing: .playing
        case .paused, .loading, .waiting: .paused
        case .failed, .ended: .stopped
        }
        #endif
    }

    /// `model` has finished: if it still owns them, the commands go off
    /// and Now Playing is emptied.
    func release(from model: PlaybackModel) {
        guard model === owner else { return }
        release()
    }

    private func release() {
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets = []
        owner = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
    }

    private func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlaybackModel) -> Void) {
        command.isEnabled = true
        targets.append((command, command.addTarget { [weak self] _ in
            // The system calls on the main thread.
            MainActor.assumeIsolated {
                guard let model = self?.owner, model.canBeControlled else { return .commandFailed }
                action(model)
                return .success
            }
        }))
    }
}
#endif
