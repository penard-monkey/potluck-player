// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if POTLUCK_MPV
import Foundation
import Libmpv
import os
import QuartzCore
import Synchronization

/// What mpv tells the player, already taken out of mpv's own structures.
enum MPVSignal: Sendable {
    /// The stream is open. Its tracks, chapters and length in seconds come
    /// with the signal, read on mpv's event queue so that the main thread
    /// never waits for mpv.
    case fileLoaded(MPVStreamInfo)
    /// The first frame after a load or a seek is on screen, at `time`
    /// (mpv's position then, read on the event queue).
    case playbackRestart(time: Double?)
    case time(Double)
    case endFile(reason: mpv_end_file_reason, error: Int32)
    case log(String)
}

/// What a stream holds, as mpv lists it when the stream opens.
struct MPVStreamInfo: Sendable {
    var audio: [PlayerTrack] = []
    var subtitles: [PlayerTrack] = []
    var chapters: [PlayerChapter] = []
    var duration: Double?
}

/// One mpv instance: options, commands, properties and its event queue.
///
/// mpv's client functions may be called from any thread, so this class is
/// not tied to the main actor. Events are read on a queue of their own and
/// handed to `onSignal` in order.
final class MPVCore: @unchecked Sendable {
    private let pump: EventPump

    private var handle: OpaquePointer { pump.handle }

    /// The options that turn off every script mpv would otherwise start:
    /// the scripts folder and each of mpv's built-in scripts, as mpv 0.41
    /// (MPVKit 1.1.0) names them. `MPVScriptTests` fails if one comes back.
    static let scriptOptions = [
        "load-scripts", "osc", "ytdl", "load-stats-overlay", "load-console", "load-auto-profiles",
        "load-select", "load-positioning", "load-commands", "load-context-menu",
    ]

    private static let logger = Logger(subsystem: "com.penard.potluckplayer", category: "mpv")

    /// Sets an option before mpv starts and logs its name if mpv refuses it.
    /// An option mpv does not have is only worth a note when `missingIsFine`.
    private static func setOption(_ handle: OpaquePointer, _ name: String, _ value: String, missingIsFine: Bool = false) {
        let result = mpv_set_option_string(handle, name, value)
        guard result < 0 else { return }
        if missingIsFine, result == MPV_ERROR_OPTION_NOT_FOUND.rawValue {
            logger.debug("mpv has no option \(name, privacy: .public)")
        } else {
            let reason = String(cString: mpv_error_string(result))
            logger.error("mpv refused option \(name, privacy: .public): \(reason, privacy: .public)")
        }
    }

    /// Returns nil when mpv cannot start at all. `logLevel` is the least
    /// important of mpv's messages that come as `.log` signals.
    init?(layer: CAMetalLayer, logLevel: String = "warn", onSignal: @escaping @Sendable (MPVSignal) -> Void) {
        guard let handle = mpv_create() else { return nil }

        // mpv draws into the layer it is given as a "window".
        var window = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &window)

        let options = [
            // Picture: libplacebo over Vulkan, which MoltenVK turns into Metal.
            "vo": "gpu-next",
            "gpu-api": "vulkan",
            "gpu-context": "moltenvk",
            // Decode with the device's own hardware when it can.
            "hwdec": "videotoolbox",
            // Nothing of mpv's own interface: the app draws the controls.
            "config": "no",
            "osd-level": "0",
            "input-default-bindings": "no",
            "input-vo-keyboard": "no",
            // Stay alive between streams, and end a stream when it ends.
            "idle": "yes",
            "keep-open": "no",
            // How much of the film mpv keeps in memory ahead of and behind
            // the position. Its own limits (150 and 50 MiB) are a lot for an
            // iPad; these still hold minutes of an ordinary film.
            "demuxer-max-bytes": "64MiB",
            "demuxer-max-back-bytes": "16MiB",
            // Text subtitles sized to the picture, not the window: on an
            // iPad held upright the picture is a band across the middle,
            // and subtitles sized to the window covered a third of it.
            "sub-scale-with-window": "no",
        ]
        // Sound through AVFoundation, never mpv's CoreAudio output: with that
        // one, this build of mpv crashes the app when the Mac's audio devices
        // change (headphones connecting) while a player exists.
        #if os(macOS)
        mpv_set_option_string(handle, "ao", "avfoundation")
        #else
        mpv_set_option_string(handle, "ao", "avfoundation,audiounit")
        #endif
        for (name, value) in options {
            Self.setOption(handle, name, value)
        }
        // Fonts the app carries for scripts the system's font files lack
        // (`SubtitleFonts`).
        if let fonts = SubtitleFonts.folder {
            Self.setOption(handle, "sub-fonts-dir", fonts.path(percentEncoded: false))
        }
        // No script at all, mpv's own included. `load-scripts` only covers
        // the scripts folder: mpv's built-in scripts (stats, console, ...)
        // have an option each. On the Mac they run under LuaJIT, whose
        // compiled code the hardened runtime refuses to run: the first time
        // the stats script's code was compiled, the system killed the app
        // (0.6.0 from TestFlight). The iPad, iPhone and TV builds have no
        // Lua and no such options; mpv says so and nothing is lost.
        for name in Self.scriptOptions {
            Self.setOption(handle, name, "no", missingIsFine: true)
        }
        mpv_request_log_messages(handle, logLevel)

        guard mpv_initialize(handle) >= 0 else {
            mpv_terminate_destroy(handle)
            return nil
        }

        mpv_observe_property(handle, 0, "time-pos", MPV_FORMAT_DOUBLE)
        pump = EventPump(handle: handle, layer: layer, onSignal: onSignal)
        pump.start()
    }

    deinit {
        pump.shutDown()
    }

    /// Whether a client of mpv's goes by this name: a script mpv started is
    /// one. Waits for mpv; for tests.
    func hasClient(named name: String) -> Bool {
        var pointers: [UnsafePointer<CChar>?] = ["script-message-to", name, "potluck-ping"].map { UnsafePointer(strdup($0)) }
        pointers.append(nil)
        defer { pointers.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        return mpv_command(handle, &pointers) >= 0
    }

    /// The subtitle files to add to the stream at `path` (as given to
    /// `loadfile`) once it has opened. Replaces any for another stream.
    func setSubtitles(_ files: [ExternalSubtitle], for path: String) {
        pump.pending.withLock { $0 = files.isEmpty ? nil : PendingSubtitles(path: path, files: files) }
    }

    func command(_ arguments: [String]) {
        var pointers: [UnsafePointer<CChar>?] = arguments.map { UnsafePointer(strdup($0)) }
        pointers.append(nil)
        defer { pointers.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        // Asynchronous: the caller, on the main thread, never waits for mpv.
        mpv_command_async(handle, 0, &pointers)
    }

    /// Calls `ready`, on a queue of its own, once mpv can seek to `seconds`
    /// within what it has read (one of its cache's seekable ranges holds
    /// it), or after `limit` if it never can.
    func whenCached(_ seconds: Double, limit: Duration, ready: @escaping @Sendable () -> Void) {
        let deadline = ContinuousClock.now + limit
        @Sendable func check() {
            if ContinuousClock.now >= deadline || cacheCanSeek(to: seconds) {
                ready()
            } else {
                Self.cacheQueue.asyncAfter(deadline: .now() + .milliseconds(100), execute: check)
            }
        }
        Self.cacheQueue.async(execute: check)
    }

    private static let cacheQueue = DispatchQueue(label: "potluck.mpv.cache", qos: .userInitiated)
    /// Counts the sizes asked for: only the last is seen to. Only touched
    /// on `cacheQueue`.
    private var fitting = 0
    /// The shape asked for with the stream (`setShape`). Only on `cacheQueue`.
    private nonisolated(unsafe) var askedShape: Double?

    /// mpv marks a part of its cache seekable once it has read past the
    /// keyframe after it: in a converted stream, the first segment once the
    /// second has begun to arrive.
    private func cacheCanSeek(to seconds: Double) -> Bool {
        let ranges = cacheState()?["seekable-ranges"] as? [[String: Any]] ?? []
        return ranges.contains { range in
            guard let start = range["start"] as? Double, let end = range["end"] as? Double else { return false }
            return start <= seconds && seconds < end
        }
    }

    private func cacheState() -> [String: Any]? {
        guard let text = mpv_get_property_string(handle, "demuxer-cache-state") else { return nil }
        defer { mpv_free(text) }
        return try? JSONSerialization.jsonObject(with: Data(String(cString: text).utf8)) as? [String: Any]
    }

    /// How much mpv has read ahead, in bytes: it changes as data comes in.
    /// Nil until the stream has opened. Waits for mpv off the main thread.
    func bytesCached() async -> Double? {
        await withCheckedContinuation { continuation in
            Self.cacheQueue.async {
                let state = self.cacheState()
                continuation.resume(returning: (state?["total-bytes"] ?? state?["fw-bytes"]) as? Double)
            }
        }
    }

    /// Whether mpv takes itself to be playing: not paused, seeking,
    /// waiting for data or between streams. Waits for mpv off the main
    /// thread.
    func believesItPlays() async -> Bool {
        await withCheckedContinuation { continuation in
            Self.cacheQueue.async { continuation.resume(returning: self.string("core-idle") == "no") }
        }
    }

    /// The size mpv's video output draws for, in pixels. Waits for mpv.
    var drawnSize: CGSize? {
        guard let width = int("osd-width"), let height = int("osd-height"), width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    /// Shows the next stream's picture in this shape (width over height),
    /// or in its own when nil.
    func setShape(_ shape: Double?) {
        Self.cacheQueue.async { [self] in askedShape = shape }
        set("video-aspect-override", shape.map { String($0) } ?? "-1")
    }

    /// Has mpv draw for `size`, the layer's drawable size in pixels, if it
    /// draws for another. Returns at once.
    ///
    /// This build of mpv reads the layer's size only when it configures its
    /// video output (`context_moltenvk.m`: `reconfig`, and no resize event),
    /// which is when what it knows of the picture changes. So something of
    /// it is changed that cannot be seen: the picture's shape, by a
    /// hundred-thousandth (`video-aspect-override`), and back the next time.
    /// Paused, mpv draws its frame again by itself.
    func fit(to size: CGSize) {
        Self.cacheQueue.async { [self] in
            fitting += 1
            fit(to: size, turn: fitting, attempts: 4)
        }
    }

    /// Only on `cacheQueue`. mpv may be between two frames, or the output
    /// not made yet, so it is looked at again until the size is right.
    private func fit(to size: CGSize, turn: Int, attempts: Int) {
        guard turn == fitting, attempts > 0 else { return }
        // No picture (the sound alone, no stream yet): mpv reads the size
        // when it makes its output.
        guard let drawn = drawnSize, let shape = double("video-params/aspect"), shape > 0 else { return }
        guard drawn != size else { return }
        let override = double("video-aspect-override") ?? -1
        // mpv keeps it as a float, so equal is only nearly equal.
        let isChanged = askedShape.map { abs(override / $0 - 1) > 0.000_005 } ?? (override > 0)
        set("video-aspect-override", isChanged ? askedShape.map { String($0) } ?? "-1" : String(shape * 1.00001))
        Self.cacheQueue.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self] in
            self?.fit(to: size, turn: turn, attempts: attempts - 1)
        }
    }

    func set(_ property: String, _ value: String) {
        // Through the "set" command, so that this too never waits for mpv.
        command(["set", property, value])
    }

    // The readers below wait for mpv's answer. They are only for the
    // diagnostics, which the debug screens ask for; the player itself never
    // waits for mpv on the main thread.
    func string(_ property: String) -> String? {
        guard let value = mpv_get_property_string(handle, property) else { return nil }
        defer { mpv_free(value) }
        return String(cString: value)
    }

    func double(_ property: String) -> Double? {
        var value = 0.0
        guard mpv_get_property(handle, property, MPV_FORMAT_DOUBLE, &value) >= 0 else { return nil }
        return value
    }

    func int(_ property: String) -> Int? {
        var value: Int64 = 0
        guard mpv_get_property(handle, property, MPV_FORMAT_INT64, &value) >= 0 else { return nil }
        return Int(value)
    }
}

/// Subtitle files waiting for their stream to open.
struct PendingSubtitles: Sendable {
    let path: String
    let files: [ExternalSubtitle]
}

/// Reads mpv's events. mpv keeps it alive through the wake-up callback until
/// the instance is destroyed, so a late wake-up never finds it gone.
private final class EventPump: @unchecked Sendable {
    let handle: OpaquePointer
    private let layer: CAMetalLayer // kept for as long as mpv draws into it
    private let onSignal: @Sendable (MPVSignal) -> Void
    private let queue = DispatchQueue(label: "potluck.mpv.events", qos: .userInitiated)
    private var isDestroyed = false // only touched on `queue`
    /// Set by the player before a load; taken when that stream opens.
    let pending = Mutex<PendingSubtitles?>(nil)

    init(handle: OpaquePointer, layer: CAMetalLayer, onSignal: @escaping @Sendable (MPVSignal) -> Void) {
        self.handle = handle
        self.layer = layer
        self.onSignal = onSignal
    }

    func start() {
        mpv_set_wakeup_callback(handle, { context in
            guard let context else { return }
            Unmanaged<EventPump>.fromOpaque(context).takeUnretainedValue().wake()
        }, Unmanaged.passRetained(self).toOpaque())
    }

    private func wake() {
        queue.async { self.drain() }
    }

    private func drain() {
        while !isDestroyed, let event = mpv_wait_event(handle, 0)?.pointee, event.event_id != MPV_EVENT_NONE {
            switch event.event_id {
            case MPV_EVENT_FILE_LOADED:
                let added = addPendingSubtitles()
                onSignal(.fileLoaded(streamInfo(external: added)))
            case MPV_EVENT_PLAYBACK_RESTART:
                var time = 0.0
                let known = mpv_get_property(handle, "time-pos", MPV_FORMAT_DOUBLE, &time) >= 0
                onSignal(.playbackRestart(time: known ? time : nil))
            case MPV_EVENT_PROPERTY_CHANGE:
                let property = event.data.assumingMemoryBound(to: mpv_event_property.self).pointee
                if property.format == MPV_FORMAT_DOUBLE, let data = property.data {
                    onSignal(.time(data.assumingMemoryBound(to: Double.self).pointee))
                }
            case MPV_EVENT_END_FILE:
                let end = event.data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                onSignal(.endFile(reason: end.reason, error: end.error))
            case MPV_EVENT_LOG_MESSAGE:
                let message = event.data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                if let prefix = message.prefix, let text = message.text {
                    let line = "[\(String(cString: prefix))] \(String(cString: text))"
                    onSignal(.log(line.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            default:
                break
            }
        }
    }

    private func string(_ property: String) -> String? {
        guard let value = mpv_get_property_string(handle, property) else { return nil }
        defer { mpv_free(value) }
        return String(cString: value)
    }

    /// Adds the subtitle files waiting for the stream that has just opened,
    /// none of them shown, and gives them by the path mpv keeps for each.
    /// Waits for mpv, which reads each file: they are on the device.
    private func addPendingSubtitles() -> [String: ExternalSubtitle] {
        let opened = string("path")
        let waiting = pending.withLock { pending -> PendingSubtitles? in
            guard let current = pending, let opened, Self.samePath(current.path, opened) else { return nil }
            pending = nil
            return current
        }
        guard let waiting else { return [:] }
        var added: [String: ExternalSubtitle] = [:]
        for file in waiting.files {
            let path = file.url.path(percentEncoded: false)
            if syncCommand(["sub-add", path, "auto", file.title ?? "", file.language ?? ""]) {
                added[path] = file
            }
        }
        return added
    }

    /// Whether two of mpv's paths name the same stream, written alike or
    /// one of them percent-decoded.
    private static func samePath(_ one: String, _ other: String) -> Bool {
        func plain(_ path: String) -> String {
            if path.hasPrefix("file:"), let url = URL(string: path) { return url.path(percentEncoded: false) }
            return path.removingPercentEncoding ?? path
        }
        return one == other || plain(one) == plain(other)
    }

    private func syncCommand(_ arguments: [String]) -> Bool {
        var pointers: [UnsafePointer<CChar>?] = arguments.map { UnsafePointer(strdup($0)) }
        pointers.append(nil)
        defer { pointers.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        return mpv_command(handle, &pointers) >= 0
    }

    private func streamInfo(external: [String: ExternalSubtitle] = [:]) -> MPVStreamInfo {
        var info = MPVStreamInfo()
        var duration = 0.0
        if mpv_get_property(handle, "duration", MPV_FORMAT_DOUBLE, &duration) >= 0 { info.duration = duration }

        let count = string("track-list/count").flatMap(Int.init) ?? 0
        for index in 0 ..< count {
            let prefix = "track-list/\(index)"
            guard let type = string("\(prefix)/type"), type == "audio" || type == "sub",
                  let id = string("\(prefix)/id").flatMap(Int.init)
            else { continue }
            // A file added beside the stream says nothing of itself: what
            // the server said of it comes with it.
            let file = type == "sub" ? string("\(prefix)/external-filename").flatMap { external[$0] } : nil
            let track = PlayerTrack(
                id: id,
                title: file.map(\.title) ?? string("\(prefix)/title"),
                languageCode: file.map(\.language) ?? string("\(prefix)/lang"),
                isForced: file?.isForced ?? (string("\(prefix)/forced") == "yes"),
                isDefault: file?.isDefault ?? (string("\(prefix)/default") == "yes"),
                isSelected: string("\(prefix)/selected") == "yes",
                isHearingImpaired: file?.isHearingImpaired ?? (string("\(prefix)/hearing-impaired") == "yes"),
                fallbackName: type == "sub" ? "Subtitles \(id)" : "Track \(id)"
            )
            if type == "sub" { info.subtitles.append(track) } else { info.audio.append(track) }
        }
        info.audio = info.audio.numberingDuplicates()
        info.subtitles = info.subtitles.numberingDuplicates()

        let chapters = string("chapter-list/count").flatMap(Int.init) ?? 0
        info.chapters = (0 ..< chapters).compactMap { index in
            var time = 0.0
            guard mpv_get_property(handle, "chapter-list/\(index)/time", MPV_FORMAT_DOUBLE, &time) >= 0 else { return nil }
            return PlayerChapter(start: .milliseconds(Int(max(0, time) * 1000)), title: string("chapter-list/\(index)/title"))
        }
        return info
    }

    func shutDown() {
        mpv_set_wakeup_callback(handle, nil, nil)
        queue.async {
            self.isDestroyed = true
            // Waits for mpv's own threads, so never on the main thread.
            mpv_terminate_destroy(self.handle)
            Unmanaged.passUnretained(self).release() // the reference `start` gave mpv
        }
    }
}
#endif
