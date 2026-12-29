// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if POTLUCK_MPV
import AVFoundation
import Foundation
import Libmpv

#if !os(macOS)
import UIKit
#endif

/// Plays through mpv (libmpv from MPVKit).
@MainActor
final class MPVPlayer: DiagnosablePlayer, VideoSurfaceProviding {
    let events: AsyncStream<PlayerEvent>
    private let continuation: AsyncStream<PlayerEvent>.Continuation

    private(set) var position: Duration = .zero
    private(set) var subtitleTracks: [PlayerTrack] = []
    private(set) var audioTracks: [PlayerTrack] = []
    private(set) var chapters: [PlayerChapter] = []
    private(set) var rate = 1.0
    private(set) var volume = 1.0
    private(set) var nightMode = false

    private let surfaceView = MPVSurfaceView()
    var surface: PlatformView { surfaceView }

    private var core: MPVCore?
    private var isLoaded = false
    /// The stream's length as mpv gave it when the stream opened. By the
    /// time a stream has ended mpv no longer answers for it.
    private var loadedDuration: Double?
    /// Between asking for a load or a seek and its first frame, mpv already
    /// reports the new time. Those reports are held back, so a position
    /// event always means that playback has reached it.
    private var isWaitingForFrame = false
    private var lastReport = ContinuousClock.now
    private var recentLog: [String] = []
    /// Where a converted stream that opened at its first frame is to go
    /// once that frame is up, and whether it then plays.
    private var pendingStart: Double?
    private var resumesAfterStart = false
    /// Set while waiting for mpv to have read as far as `pendingStart`.
    private var pendingStartToken: UUID?
    private var isConverted = false
    /// What the app last asked for: playing, or paused.
    private var wantsToPlay = false
    // Read in deinit, which is not on the main actor; otherwise only
    // touched on it.
    private nonisolated(unsafe) var clockObserver: (any NSObjectProtocol)?
    private var clockCheck: Task<Void, Never>?
    /// Tells this player's clock from those of the players before it.
    private var clockOwner = ClockOwner(others: ClocksHeard.shared.all)
    /// For tests: as if the system never told of a clock's start.
    var missesStarts = false
    private var resizeTask: Task<Void, Never>?

    /// How far before a seek's target mpv asks a converted stream (the
    /// server's HLS) to go, so that it lands at or before the target.
    ///
    /// FFmpeg's HLS demuxer, which mpv reads HLS through, ignores "at or
    /// before": after a seek it drops everything until the first keyframe
    /// at or after the target, by decoding time. Jellyfin puts a keyframe
    /// only at the start of each segment (every 6 seconds), 0.083 seconds of
    /// decoding time ahead of its picture's time, so every seek landed at
    /// the next segment: 60 played from 66, and 0 from 6, the first six
    /// seconds never shown. Asked for the target less this, the demuxer
    /// lands on the keyframe before the target and mpv decodes its way
    /// to the target exactly (`hr-seek`).
    ///
    /// It cannot reach the first segment: mpv takes a target before the
    /// stream's start as its start, the audio's time (-0.043 s), which is
    /// past the first keyframe's decoding time (-0.083 s). A stream opened
    /// that close to the start opens at its first frame instead, with no
    /// seek, and then goes to the position from what mpv has read
    /// (`pendingStart`). One segment and a second: the longest gap
    /// between keyframes, and the decoding time ahead.
    static let convertedSeekOffset = 7.0

    /// Whether a stream is a converted one (`RemoteConnection.hlsStreamURL`).
    /// A file as it is, a download and a local file seek as they should.
    static func isConverted(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "m3u8"
    }
    #if !os(macOS)
    private var observers: [any NSObjectProtocol] = []
    #endif

    init() {
        (events, continuation) = AsyncStream.makeStream()
        // In place before mpv's first sound.
        _ = MPVSound.shared
        core = MPVCore(layer: surfaceView.metalLayer) { [weak self] signal in
            // The main queue keeps mpv's events in the order they happened.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(signal) }
            }
        }
        #if !os(macOS)
        watchForBackground()
        #endif
        watchTheClock()
        surfaceView.onResize = { [weak self] in self?.surfaceResized() }
    }

    deinit {
        continuation.finish()
        clockCheck?.cancel()
        resizeTask?.cancel()
        if let clockObserver { NotificationCenter.default.removeObserver(clockObserver) }
    }

    // MARK: Player

    func play(_ url: URL, from position: Duration) {
        play(url, from: position, subtitles: [], shape: nil)
    }

    func play(_ url: URL, from position: Duration, subtitles: [ExternalSubtitle]) {
        play(url, from: position, subtitles: subtitles, shape: nil)
    }

    /// `shape` matters for HLS: FFmpeg's demuxer drops the shape of the
    /// pixels an MP4 segment's header gives, and a server on a Mac
    /// (VideoToolbox) writes it nowhere else.
    func play(_ url: URL, from position: Duration, subtitles: [ExternalSubtitle], shape: Double?) {
        guard let core else {
            continuation.yield(.failed(.engine("mpv could not start"), position: position))
            return
        }
        self.position = position
        wantsToPlay = true
        pendingStart = nil
        pendingStartToken = nil
        isLoaded = false
        loadedDuration = nil
        isWaitingForFrame = true
        subtitleTracks = []
        audioTracks = []
        chapters = []
        recentLog = []
        let start = Double(position.components.seconds) + Double(position.components.attoseconds) / 1e18
        // Added once the stream has opened, before its tracks are listed.
        core.setSubtitles(subtitles.filter(\.url.isFileURL), for: url.absoluteString)
        isConverted = Self.isConverted(url)
        var options = ""
        if isConverted, start < Self.convertedSeekOffset {
            // No seek from the demuxer reaches the first segment (see
            // `convertedSeekOffset`), so the stream opens at its first
            // frame, paused and hidden, and goes on to `start` from what
            // mpv has read.
            pendingStart = start > 0 ? start : nil
        } else {
            options = "start=\(start)"
            setSeekOffset(for: start)
        }
        resumesAfterStart = pendingStart != nil
        // The shape of the last stream's picture is not this one's.
        core.setShape(shape)
        core.set("pause", pendingStart == nil ? "no" : "yes")
        core.command(["loadfile", url.absoluteString, "replace", "-1", options])
    }

    func resume() {
        wantsToPlay = true
        resumesAfterStart = pendingStart != nil || pendingStartToken != nil
        guard !resumesAfterStart else { return }
        core?.set("pause", "no")
    }

    func pause() {
        wantsToPlay = false
        resumesAfterStart = false
        core?.set("pause", "yes")
    }

    func seek(to position: Duration) async {
        guard isLoaded, core != nil else { return }
        isWaitingForFrame = true
        // A seek asked for wins over where the stream was to start.
        pendingStart = nil
        pendingStartToken = nil
        seekAhead(to: Double(position.components.seconds) + Double(position.components.attoseconds) / 1e18)
    }

    /// An exact seek. In a converted stream the demuxer is asked for
    /// earlier than `seconds` (`convertedSeekOffset`), except near the
    /// start, where mpv has the first segment from its own cache once it
    /// has played it.
    private func seekAhead(to seconds: Double) {
        setSeekOffset(for: seconds)
        core?.command(["seek", String(seconds), "absolute+exact"])
    }

    private func setSeekOffset(for seconds: Double) {
        let offset = isConverted && seconds >= Self.convertedSeekOffset ? Self.convertedSeekOffset : 0
        core?.set("hr-seek-demuxer-offset", String(offset))
    }

    func stop() {
        wantsToPlay = false
        clockCheck?.cancel()
        pendingStart = nil
        pendingStartToken = nil
        resumesAfterStart = false
        isLoaded = false
        isWaitingForFrame = false
        subtitleTracks = []
        audioTracks = []
        chapters = []
        core?.command(["stop"])
        // mpv leaves its last frame, and any subtitle on it, in the layer.
        // The picture comes back with the first frame of the next stream.
        surfaceView.isHidden = true
    }

    func selectSubtitleTrack(_ id: PlayerTrack.ID?) {
        // A Chinese track is drawn with the font the app carries: libass
        // finds the system's Chinese font (PingFang) but cannot open it.
        // Every other language keeps mpv's own choice.
        let track = subtitleTracks.first { $0.id == id }
        core?.set("sub-font", SubtitleFonts.family(for: track?.languageTag) ?? SubtitleFonts.mpvDefault)
        core?.set("sid", id.map(String.init) ?? "no")
        subtitleTracks = subtitleTracks.map { $0.selected($0.id == id) }
    }

    func selectAudioTrack(_ id: PlayerTrack.ID) {
        core?.set("aid", String(id))
        audioTracks = audioTracks.map { $0.selected($0.id == id) }
    }

    func setRate(_ rate: Double) {
        self.rate = rate
        // mpv keeps the speed from one stream to the next, and keeps the
        // pitch while it is not 1 (its "audio-pitch-correction").
        core?.set("speed", String(rate))
    }

    func setVolume(_ volume: Double) {
        self.volume = volume
        // Not mpv's own volume: see `MPVSound`.
        MPVSound.shared.setGain(PlayerVolume.gain(volume))
    }

    let offersNightMode = true

    func setNightMode(_ isOn: Bool) {
        let changes = isOn != nightMode
        nightMode = isOn
        MPVSound.shared.setNightMode(isOn)
        // Almost two seconds of sound are queued as they were. Going to the
        // very place it is at lets go of them, so the change is heard now.
        guard changes, isLoaded, !isWaitingForFrame else { return }
        Task { await seek(to: position) }
    }

    public func intake() async -> Double? {
        guard isLoaded, let core else { return nil }
        return await core.bytesCached()
    }

    /// The shape mpv shows the picture in, width over height. Waits for mpv.
    var shownShape: Double? { core?.double("video-params/aspect") }

    // MARK: DiagnosablePlayer

    var diagnostics: PlayerDiagnostics {
        var result = PlayerDiagnostics()
        guard let core, isLoaded else { return result }
        result.duration = core.double("duration").map { .milliseconds(Int($0 * 1000)) }
        result.videoCodec = core.string("video-format")
        result.audioCodec = core.string("audio-codec-name")
        if let decoder = core.string("hwdec-current") {
            result.videoDecoder = decoder == "no" ? "software" : decoder
        }
        result.videoWidth = core.int("width")
        result.videoHeight = core.int("height")
        result.decodedFrames = core.int("estimated-frame-number")
        if let late = core.int("frame-drop-count"), let skipped = core.int("decoder-frame-drop-count") {
            result.droppedFrames = late + skipped
        }
        // The film's own transfer curve, and the one mpv puts on screen.
        let output = [
            core.string("current-vo"),
            core.string("video-params/gamma").map { "film \($0)" },
            core.string("video-target-params/gamma").map { "screen \($0)" },
        ]
        result.videoOutput = output.compactMap(\.self).joined(separator: ", ")
        if let device = core.string("current-ao"), let format = core.string("audio-out-params/format") {
            let rate = core.int("audio-out-params/samplerate").map { ", \($0) Hz" } ?? ""
            let channels = core.string("audio-out-params/hr-channels").map { ", \($0)" } ?? ""
            result.audioOutput = "\(device), \(format)\(rate)\(channels)"
        }
        return result
    }

    // MARK: The view's size

    /// The iPad was turned or the window resized. A window dragged by its
    /// edge changes size with every frame: mpv is told at most ten times a
    /// second, and always of the last size.
    private func surfaceResized() {
        guard resizeTask == nil else { return }
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            resizeTask = nil
            core?.fit(to: surfaceView.fittedSize)
        }
    }

    /// The size mpv draws for, in pixels, and how many of them the view has
    /// to a point. For tests: waits for mpv.
    var drawnSize: CGSize? { core?.drawnSize }
    var metalLayerScale: CGFloat { surfaceView.metalLayer.contentsScale }

    // MARK: mpv events

    private func handle(_ signal: MPVSignal) {
        switch signal {
        case let .fileLoaded(info):
            isLoaded = true
            loadedDuration = info.duration
            subtitleTracks = info.subtitles
            audioTracks = info.audio
            chapters = info.chapters
            continuation.yield(.tracksLoaded)

        case let .playbackRestart(time):
            if let start = pendingStart {
                // The first frame of a converted stream opened short of
                // its position: on to it, still paused and hidden, once mpv
                // can get there from what it has read.
                pendingStart = nil
                let token = UUID()
                pendingStartToken = token
                core?.whenCached(start, limit: .seconds(10)) { [weak self] in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, self.pendingStartToken == token else { return }
                            self.pendingStartToken = nil
                            self.seekAhead(to: start)
                        }
                    }
                }
                return
            }
            if resumesAfterStart {
                resumesAfterStart = false
                core?.set("pause", "no")
            }
            // Where mpv restarted, not where it was asked to go.
            if let time { position = .milliseconds(Int(max(0, time) * 1000)) }
            isWaitingForFrame = false
            surfaceView.isHidden = false
            // Turned while the stream was opening.
            surfaceResized()
            report()

        case let .time(seconds):
            guard isLoaded else { return }
            position = .milliseconds(Int(seconds * 1000))
            if !isWaitingForFrame, ContinuousClock.now - lastReport >= .seconds(1) {
                report()
            }

        case let .endFile(reason, error):
            let wasLoaded = isLoaded
            isLoaded = false
            switch reason {
            case MPV_END_FILE_REASON_EOF:
                // A stream that stops well short of its length was cut off:
                // its server went away, and mpv calls that the end too.
                if wasLoaded, let length = loadedDuration, position < .seconds(length - 10) {
                    continuation.yield(.failed(.connectionLost, position: position))
                } else {
                    continuation.yield(.ended)
                }
            case MPV_END_FILE_REASON_ERROR:
                continuation.yield(.failed(failure(for: error, wasLoaded: wasLoaded), position: position))
            default:
                break // stopped on purpose, or replaced by the next stream
            }

        case let .log(line):
            recentLog = Array((recentLog + [line]).suffix(5))
        }
    }

    private func report() {
        lastReport = .now
        continuation.yield(.position(position))
    }

    private func failure(for error: Int32, wasLoaded: Bool) -> PlayerFailure {
        switch mpv_error(rawValue: error) {
        case MPV_ERROR_UNKNOWN_FORMAT, MPV_ERROR_NOTHING_TO_PLAY, MPV_ERROR_UNSUPPORTED:
            return .unsupportedMedia
        case MPV_ERROR_LOADING_FAILED:
            // mpv says the same for a server that does not answer and for a
            // stream it cannot open; its log tells the two apart.
            let log = recentLog.joined(separator: " ").lowercased()
            let network = ["connection", "timed out", "network", "resolve", "http error", "refused", "unreachable"]
            if wasLoaded || network.contains(where: log.contains) {
                return .connectionLost
            }
            return .unsupportedMedia
        default:
            let reason = String(cString: mpv_error_string(error))
            return .engine(([reason] + recentLog).joined(separator: "; "))
        }
    }

    // MARK: Stopped by the system

    /// mpv plays its sound through an `AVSampleBufferRenderSynchronizer`,
    /// whose clock the picture follows. The system sets that clock to zero
    /// by itself when headphones are unplugged or another app takes the
    /// sound, and mpv is not told: it goes on calling itself playing over a
    /// picture that stands still. The system says so for every such clock,
    /// also when mpv set it (a pause, a seek, waiting for data), so what
    /// mpv knows of is left out.
    private func watchTheClock() {
        clockObserver = NotificationCenter.default.addObserver(
            forName: AVSampleBufferRenderSynchronizer.rateDidChangeNotification, object: nil, queue: nil
        ) { [weak self] note in
            guard let clock = note.object as? AVSampleBufferRenderSynchronizer else { return }
            let isStopped = clock.rate == 0
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if isStopped {
                        self.clockStopped(clock)
                    } else if self.wantsToPlay, !self.missesStarts {
                        self.clockOwner.started(clock)
                    }
                }
            }
        }
    }

    private func clockStopped(_ clock: AVSampleBufferRenderSynchronizer) {
        guard isStopped(by: clock) else { return }
        clockCheck?.cancel()
        clockCheck = Task { [weak self, weak clock] in
            // mpv reckons its time from the sound it has handed over, so
            // the position still creeps on for the two seconds or so of
            // sound it is ahead by. Sound that ends before the picture
            // stops the clock too, but then the position never stands.
            let deadline = ContinuousClock.now + .seconds(8)
            var before: Duration?
            while ContinuousClock.now < deadline {
                // First of all: mpv stops and starts the clock in a moment
                // when the output changes.
                try? await Task.sleep(for: .milliseconds(250))
                guard let clock, let self, self.isStopped(by: clock) else { return }
                if !self.isWaitingForFrame, self.position == before, let core = self.core, await core.believesItPlays() {
                    guard self.isStopped(by: clock) else { return }
                    // mpv is paused too, so that `resume()` starts the
                    // clock again.
                    self.pause()
                    self.continuation.yield(.paused)
                    return
                }
                before = self.position
            }
        }
    }

    /// Whether `clock` is stopped although a stream is to play, and may be
    /// this player's.
    private func isStopped(by clock: AVSampleBufferRenderSynchronizer) -> Bool {
        !Task.isCancelled && wantsToPlay && isLoaded && clock.rate == 0
            && clockOwner.heeds(clock) { ($0 as? AVSampleBufferRenderSynchronizer)?.rate != 0 }
    }

    // MARK: Background

    #if !os(macOS)
    /// iOS stops an app that draws with Metal in the background, so the
    /// picture is switched off while the app is away.
    private func watchForBackground() {
        // Made while the app is away, for the next entry of a list.
        if UIApplication.shared.applicationState == .background { core?.set("vid", "no") }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.core?.set("vid", "no") }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.core?.set("vid", "auto") }
            },
        ]
    }
    #endif
}
#endif
