// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if POTLUCK_VLC
import Foundation
import PlayerKit
import VLCKitSPM

/// Plays through VLC (VLCKit 3).
@MainActor
final class VLCPlayer: DiagnosablePlayer, VideoSurfaceProviding {
    let events: AsyncStream<PlayerEvent>
    private let continuation: AsyncStream<PlayerEvent>.Continuation

    private(set) var position: Duration = .zero

    /// VLC puts its own picture view inside this one.
    let surface = PlatformView(frame: CGRect(x: 0, y: 0, width: 640, height: 360))

    // Only touched on the main thread, apart from the last `stop` in deinit.
    private nonisolated(unsafe) let player = VLCMediaPlayer()
    private let relay = VLCRelay()
    private var isLoaded = false
    // Whether VLC has started on the stream given to `play`, and whether it
    // has shown any of it.
    private var hasOpened = false
    private var hasPlayed = false
    /// Set by a load or a seek; the next time report goes out at once.
    private var isWaitingForFrame = false
    /// VLC answers a seek at once with a time report that just repeats the
    /// target. It is not playback, so it is not passed on.
    private var seekEcho: Int32?
    private var lastReport = ContinuousClock.now
    private var decoder: String?
    private var recentErrors: [String] = []

    init() {
        (events, continuation) = AsyncStream.makeStream()
        relay.owner = self
        player.delegate = relay
        player.drawable = surface
        player.libraryInstance.loggers = [relay]
    }

    deinit {
        continuation.finish()
        // Stopping VLC can wait on its threads, so it never happens on the
        // main thread. The closure keeps the player alive until it is done.
        player.delegate = nil
        nonisolated(unsafe) let stopping = player
        DispatchQueue.global(qos: .utility).async { stopping.stop() }
    }

    // MARK: Player

    func play(_ url: URL, from position: Duration) {
        self.position = position
        isLoaded = true
        isWaitingForFrame = true
        hasOpened = false
        hasPlayed = false
        seekEcho = nil
        decoder = nil
        recentErrors = []

        let media = VLCMedia(url: url)
        if position > .zero {
            let seconds = Double(position.components.seconds) + Double(position.components.attoseconds) / 1e18
            media.addOption(":start-time=\(seconds)")
        }
        player.media = media
        player.play()
    }

    func resume() {
        guard isLoaded else { return }
        player.play()
    }

    func pause() {
        guard isLoaded, player.isPlaying else { return }
        player.pause()
    }

    func seek(to position: Duration) async {
        guard isLoaded else { return }
        isWaitingForFrame = true
        let milliseconds = position.components.seconds * 1000 + position.components.attoseconds / 1_000_000_000_000_000
        seekEcho = Int32(clamping: milliseconds)
        player.time = VLCTime(int: Int32(clamping: milliseconds))
    }

    func stop() {
        guard isLoaded else { return }
        isLoaded = false
        isWaitingForFrame = false
        nonisolated(unsafe) let stopping = player
        DispatchQueue.global(qos: .userInitiated).async { stopping.stop() }
    }

    var subtitleTracks: [PlayerTrack] {
        guard isLoaded,
              let ids = player.videoSubTitlesIndexes as? [NSNumber],
              let names = player.videoSubTitlesNames as? [String]
        else { return [] }
        let current = Int(player.currentVideoSubTitleIndex)
        return zip(ids, names).compactMap { id, name in
            // VLC lists "Disable" as a track of its own, with the id -1.
            id.intValue < 0 ? nil : PlayerTrack(id: id.intValue, name: name, isSelected: id.intValue == current)
        }
    }

    func selectSubtitleTrack(_ id: PlayerTrack.ID?) {
        player.currentVideoSubTitleIndex = Int32(id ?? -1)
    }

    // MARK: DiagnosablePlayer

    var diagnostics: PlayerDiagnostics {
        var result = PlayerDiagnostics()
        guard isLoaded, let media = player.media else { return result }
        let length = Int(media.length.intValue)
        result.duration = length > 0 ? .milliseconds(length) : nil
        for case let track as [String: Any] in media.tracksInformation {
            guard let type = track[VLCMediaTracksInformationType] as? String,
                  let code = track[VLCMediaTracksInformationCodec] as? NSNumber
            else { continue }
            let name = VLCMedia.codecName(forFourCC: code.uint32Value, trackType: type)
            if type == VLCMediaTracksInformationTypeVideo, result.videoCodec == nil {
                result.videoCodec = name
            } else if type == VLCMediaTracksInformationTypeAudio, result.audioCodec == nil {
                result.audioCodec = name
            }
        }
        let size = player.videoSize
        if size.width > 0 {
            result.videoWidth = Int(size.width)
            result.videoHeight = Int(size.height)
        }
        let statistics = media.statistics
        result.decodedFrames = Int(statistics.decodedVideo)
        result.droppedFrames = Int(statistics.lostPictures)
        result.videoDecoder = decoder
        result.videoOutput = player.hasVideoOut ? "VLC video output" : nil
        if statistics.playedAudioBuffers > 0 {
            result.audioOutput = "\(statistics.playedAudioBuffers) buffers played, \(statistics.lostAudioBuffers) lost"
        }
        return result
    }

    // MARK: VLC events

    fileprivate func timeChanged() {
        guard isLoaded else { return }
        let time = player.time.intValue
        if time == seekEcho { return }
        seekEcho = nil
        position = .milliseconds(Int(time))
        hasPlayed = true
        if isWaitingForFrame || ContinuousClock.now - lastReport >= .seconds(1) {
            isWaitingForFrame = false
            lastReport = .now
            continuation.yield(.position(position))
        }
    }

    fileprivate func stateChanged(to state: VLCMediaPlayerState) {
        guard isLoaded else { return }
        switch state {
        case .opening, .buffering, .playing:
            hasOpened = true
        case .ended, .stopped:
            // A "stopped" before VLC opened this stream belongs to the one
            // that was playing before it.
            guard hasOpened else { return }
            isLoaded = false
            // Given something that is not a film, VLC reports no error: it
            // just finishes without ever having shown a frame.
            if !hasPlayed {
                continuation.yield(.failed(.unsupportedMedia, position: .zero))
                return
            }
            // A stream that stops well short of its length was cut off.
            let length = Int(player.media?.length.intValue ?? 0)
            if length > 0, position < .milliseconds(length - 10000) {
                continuation.yield(.failed(.connectionLost, position: position))
            } else {
                continuation.yield(.ended)
            }
        case .error:
            isLoaded = false
            continuation.yield(.failed(failure(), position: position))
        default:
            break
        }
    }

    fileprivate func logged(_ message: String, isError: Bool) {
        if isError {
            recentErrors = Array((recentErrors + [message]).suffix(5))
        } else if message.contains("Using Video Toolbox") {
            decoder = "videotoolbox"
        } else if decoder == nil, message.lowercased().contains("using") && message.contains("for decoding") {
            decoder = "software"
        }
    }

    /// VLC only says that it failed. Its error log says a little more.
    private func failure() -> PlayerFailure {
        let log = recentErrors.joined(separator: "; ")
        let lowered = log.lowercased()
        let network = ["connect", "timed out", "network", "resolve", "http", "unreachable", "tls"]
        if position > .zero || network.contains(where: lowered.contains) {
            return .connectionLost
        }
        if lowered.contains("no suitable") || lowered.contains("could not identify") || lowered.contains("codec not supported") {
            return .unsupportedMedia
        }
        return .engine(log.isEmpty ? "VLC could not play the stream" : log)
    }
}

/// Receives VLC's callbacks, which arrive on whatever thread VLC likes, and
/// passes them to the player on the main thread in the order they came.
private final class VLCRelay: NSObject, VLCMediaPlayerDelegate, VLCLogging, @unchecked Sendable {
    @MainActor weak var owner: VLCPlayer?

    // Info level is where VLC names the decoder it chose.
    var level: VLCLogLevel = .info

    func mediaPlayerTimeChanged(_: Notification) {
        forward { $0.timeChanged() }
    }

    func mediaPlayerStateChanged(_ notification: Notification) {
        // The state is read here, as it changes: by the time the main thread
        // gets to it, VLC may have moved on (a stream that fails goes through
        // "opening" and "ended" to "stopped" in a moment).
        guard let state = (notification.object as? VLCMediaPlayer)?.state else { return }
        forward { $0.stateChanged(to: state) }
    }

    func handleMessage(_ message: String, logLevel level: VLCLogLevel, context _: VLCLogContext?) {
        guard level == .error || level == .info else { return }
        forward { $0.logged(message, isError: level == .error) }
    }

    private func forward(_ body: @escaping @MainActor @Sendable (VLCPlayer) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let owner = self.owner { body(owner) }
            }
        }
    }
}
#endif
