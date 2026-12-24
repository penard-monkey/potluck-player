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
final class VLCPlayer: DiagnosablePlayer, FrameSavingPlayer, VideoSurfaceProviding {
    let events: AsyncStream<PlayerEvent>
    private let continuation: AsyncStream<PlayerEvent>.Continuation

    private(set) var position: Duration = .zero

    /// VLC puts its own picture view inside this one.
    let surface = PlatformView(frame: CGRect(x: 0, y: 0, width: 640, height: 360))

    // Only touched on the main thread, apart from the last `stop` in deinit.
    private nonisolated(unsafe) let player = VLCPlayer.makePlayer()
    private let relay = VLCRelay()
    private var isLoaded = false
    // Whether VLC has started on the stream given to `play`, and whether it
    // has shown any of it.
    private var hasOpened = false
    private var hasPlayed = false
    /// Whether the app asked for a pause, which VLC's own pause at the end
    /// of a stream is told apart from.
    private var isPausedOnRequest = false
    /// Set by a load or a seek; the next time report goes out at once.
    private var isWaitingForFrame = false
    /// VLC answers a seek at once with a time report that just repeats the
    /// target. It is not playback, so it is not passed on.
    private var seekEcho: Int32?
    private var lastReport = ContinuousClock.now
    private var decoder: String?
    private var recentErrors: [String] = []
    /// The subtitle files added beside the stream playing now, in the
    /// order VLC took them.
    private var besideFiles: [ExternalSubtitle] = []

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
        play(url, from: position, subtitles: [])
    }

    func play(_ url: URL, from position: Duration, subtitles: [ExternalSubtitle]) {
        self.position = position
        isLoaded = true
        isWaitingForFrame = true
        hasOpened = false
        hasPlayed = false
        isPausedOnRequest = false
        seekEcho = nil
        decoder = nil
        recentErrors = []

        let media = VLCMedia(url: url)
        if position > .zero {
            let seconds = Double(position.components.seconds) + Double(position.components.attoseconds) / 1e18
            media.addOption(":start-time=\(seconds)")
        }
        player.media = media
        // Added to the media before it plays, none of them shown. VLC 3
        // lists them after the stream's own, saying nothing of them: what
        // the server said comes from here (`subtitleTracks`), in the order
        // VLC opens them (`vlcOrder`).
        let added = subtitles.filter { file in
            file.url.isFileURL && player.addPlaybackSlave(file.url, type: .subtitle, enforce: false) == 0
        }
        besideFiles = Self.vlcOrder(added)
        player.play()
    }

    /// VLC's player. Its text subtitles are drawn with the font the app
    /// carries (`SubtitleFonts`), when it has one, so that Chinese is not
    /// boxes on the iPad, iPhone and TV; anything that font lacks still
    /// comes from the system's. VLC takes a font for the whole player, not
    /// per track as mpv does.
    private nonisolated static func makePlayer() -> VLCMediaPlayer {
        guard let family = SubtitleFonts.vlcFamily else { return VLCMediaPlayer() }
        return VLCMediaPlayer(options: ["--freetype-font=\(family)"])
    }

    /// The files beside a stream in the order VLC 3 opens and lists them.
    /// It sorts the media's subtitle files by priority with the C library's
    /// `qsort`, which keeps no order among equals, and every file added
    /// here has the same priority: with eleven, Darwin's `qsort` swaps the
    /// first and the last, and the Arabic file was listed as Chinese. The
    /// same `qsort` on the same number of equal pointers gives the same
    /// order.
    static func vlcOrder<T>(_ files: [T]) -> [T] {
        guard files.count > 1 else { return files }
        var slots: [UnsafeMutableRawPointer?] = files.indices.map { UnsafeMutableRawPointer(bitPattern: $0 + 1) }
        qsort(&slots, slots.count, MemoryLayout<UnsafeMutableRawPointer?>.size) { _, _ in 0 }
        return slots.map { files[Int(bitPattern: $0) - 1] }
    }

    func resume() {
        guard isLoaded else { return }
        isPausedOnRequest = false
        player.play()
    }

    func pause() {
        guard isLoaded, player.isPlaying else { return }
        isPausedOnRequest = true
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
        guard isLoaded else { return [] }
        let listed = tracks(
            ids: player.videoSubTitlesIndexes, names: player.videoSubTitlesNames,
            current: player.currentVideoSubTitleIndex, type: VLCMediaTracksInformationTypeText
        )
        // The files added beside the stream are the last ones, once VLC
        // has opened them all.
        guard !besideFiles.isEmpty, listed.count >= besideFiles.count else { return listed }
        let own = listed.count - besideFiles.count
        return listed.enumerated().map { index, track in
            guard index >= own else { return track }
            let file = besideFiles[index - own]
            return PlayerTrack(
                id: track.id, title: file.title, languageCode: file.language, isForced: file.isForced,
                isDefault: file.isDefault, isSelected: track.isSelected, isHearingImpaired: file.isHearingImpaired,
                fallbackName: track.name
            )
        }
        .numberingDuplicates()
    }

    func selectSubtitleTrack(_ id: PlayerTrack.ID?) {
        player.currentVideoSubTitleIndex = Int32(id ?? -1)
    }

    var audioTracks: [PlayerTrack] {
        guard isLoaded else { return [] }
        return tracks(
            ids: player.audioTrackIndexes, names: player.audioTrackNames,
            current: player.currentAudioTrackIndex, type: VLCMediaTracksInformationTypeAudio
        )
    }

    func selectAudioTrack(_ id: PlayerTrack.ID) {
        player.currentAudioTrackIndex = Int32(id)
    }

    var chapters: [PlayerChapter] {
        guard isLoaded else { return [] }
        let list = player.chapterDescriptions(ofTitle: player.currentTitleIndex) as? [[String: Any]] ?? []
        return list.compactMap { chapter in
            guard let offset = chapter[VLCChapterDescriptionTimeOffset] as? NSNumber else { return nil }
            return PlayerChapter(
                start: .milliseconds(max(0, offset.intValue)),
                title: chapter[VLCChapterDescriptionName] as? String
            )
        }
    }

    private(set) var rate = 1.0

    func setRate(_ rate: Double) {
        self.rate = rate
        player.rate = Float(rate)
    }

    private(set) var volume = 1.0

    func setVolume(_ volume: Double) {
        self.volume = volume
        applyVolume()
    }

    /// VLC's own scale is cubic. It only takes a volume once it has a sound
    /// output, and may start a new one at its own.
    private func applyVolume() {
        let wanted = Int32((cbrt(PlayerVolume.gain(volume)) * 100).rounded())
        if player.audio?.volume != wanted { player.audio?.volume = wanted }
    }

    /// What VLC says its volume is, on its own scale. For tests.
    var volumeInUse: Int32? { player.audio?.volume }

    // Night mode: none. VLC has a compressor, but its library makes the
    // player's list of filters empty whatever the options say, so VLCKit
    // cannot turn it on (tried with 3.6.0).

    /// VLC's list of tracks of one kind, with the language and title from
    /// the stream's track information, which VLC keeps apart.
    private func tracks(ids: [Any]?, names: [Any]?, current: Int32, type: String) -> [PlayerTrack] {
        guard let ids = ids as? [NSNumber], let names = names as? [String] else { return [] }
        var information: [Int: [String: Any]] = [:]
        for case let track as [String: Any] in player.media?.tracksInformation ?? [] {
            if track[VLCMediaTracksInformationType] as? String == type,
               let id = (track[VLCMediaTracksInformationId] as? NSNumber)?.intValue
            {
                information[id] = track
            }
        }
        return zip(ids, names).compactMap { id, name -> PlayerTrack? in
            // VLC lists "Disable" as a track of its own, with the id -1.
            guard id.intValue >= 0 else { return nil }
            let info = information[id.intValue]
            return PlayerTrack(
                id: id.intValue,
                title: info?[VLCMediaTracksInformationDescription] as? String,
                languageCode: info?[VLCMediaTracksInformationLanguage] as? String,
                isForced: false, // VLC 3 does not say; a title saying "Forced" still counts
                isDefault: false,
                isSelected: id.int32Value == current,
                fallbackName: name
            )
        }
        .numberingDuplicates()
    }

    // MARK: FrameSavingPlayer

    func saveFrame(to url: URL) async -> Bool {
        guard isLoaded else { return false }
        try? FileManager.default.removeItem(at: url)
        // VLC writes it on its own thread, a moment later.
        player.saveVideoSnapshot(at: url.path(percentEncoded: false), withWidth: 0, andHeight: 0)
        for _ in 0 ..< 40 {
            if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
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
        if !hasPlayed {
            hasPlayed = true
            // VLC lists a stream's tracks once it plays. A new stream may
            // also have put the speed back.
            if player.rate != Float(rate) { player.rate = Float(rate) }
            applyVolume()
            continuation.yield(.tracksLoaded)
        }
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
            // As soon as there is an output, before much of it is heard.
            applyVolume()
        case .paused where isPausedOnRequest:
            break
        case .ended, .stopped, .paused:
            // A "stopped" before VLC opened this stream belongs to the one
            // that was playing before it.
            guard hasOpened else { return }
            // VLCKit plays with "play and pause": at the end of a stream it
            // pauses on the last frame and never says "ended". A pause
            // nobody asked for is that end.
            defer {
                // It lets go of the stream, as after a real end.
                if state == .paused {
                    nonisolated(unsafe) let stopping = player
                    DispatchQueue.global(qos: .userInitiated).async { stopping.stop() }
                }
            }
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
