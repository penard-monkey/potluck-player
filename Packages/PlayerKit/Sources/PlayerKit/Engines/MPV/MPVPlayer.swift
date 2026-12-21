// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if POTLUCK_MPV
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
    #if !os(macOS)
    private var observers: [any NSObjectProtocol] = []
    #endif

    init() {
        (events, continuation) = AsyncStream.makeStream()
        core = MPVCore(layer: surfaceView.metalLayer) { [weak self] signal in
            // The main queue keeps mpv's events in the order they happened.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(signal) }
            }
        }
        #if !os(macOS)
        watchForBackground()
        #endif
    }

    deinit {
        continuation.finish()
    }

    // MARK: Player

    func play(_ url: URL, from position: Duration) {
        play(url, from: position, subtitles: [])
    }

    func play(_ url: URL, from position: Duration, subtitles: [ExternalSubtitle]) {
        guard let core else {
            continuation.yield(.failed(.engine("mpv could not start"), position: position))
            return
        }
        self.position = position
        isLoaded = false
        loadedDuration = nil
        isWaitingForFrame = true
        subtitleTracks = []
        audioTracks = []
        chapters = []
        recentLog = []
        core.set("pause", "no")
        let start = Double(position.components.seconds) + Double(position.components.attoseconds) / 1e18
        // Added once the stream has opened, before its tracks are listed.
        core.setSubtitles(subtitles.filter(\.url.isFileURL), for: url.absoluteString)
        core.command(["loadfile", url.absoluteString, "replace", "-1", "start=\(start)"])
    }

    func resume() {
        core?.set("pause", "no")
    }

    func pause() {
        core?.set("pause", "yes")
    }

    func seek(to position: Duration) async {
        guard isLoaded, let core else { return }
        isWaitingForFrame = true
        let seconds = Double(position.components.seconds) + Double(position.components.attoseconds) / 1e18
        core.command(["seek", String(seconds), "absolute"])
    }

    func stop() {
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

        case .playbackRestart:
            isWaitingForFrame = false
            surfaceView.isHidden = false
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

    // MARK: Background

    #if !os(macOS)
    /// iOS stops an app that draws with Metal in the background, so the
    /// picture is switched off while the app is away.
    private func watchForBackground() {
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
