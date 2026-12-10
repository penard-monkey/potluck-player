// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if POTLUCK_MPV
import Foundation
import Libmpv
import QuartzCore

/// What mpv tells the player, already taken out of mpv's own structures.
enum MPVSignal: Sendable {
    /// The stream is open. Its tracks, chapters and length in seconds come
    /// with the signal, read on mpv's event queue so that the main thread
    /// never waits for mpv.
    case fileLoaded(MPVStreamInfo)
    /// The first frame after a load or a seek is on screen.
    case playbackRestart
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

    /// Returns nil when mpv cannot start at all.
    init?(layer: CAMetalLayer, onSignal: @escaping @Sendable (MPVSignal) -> Void) {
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
            "load-scripts": "no",
            "ytdl": "no",
            "osc": "no",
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
            mpv_set_option_string(handle, name, value)
        }
        mpv_request_log_messages(handle, "warn")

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

    func command(_ arguments: [String]) {
        var pointers: [UnsafePointer<CChar>?] = arguments.map { UnsafePointer(strdup($0)) }
        pointers.append(nil)
        defer { pointers.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        // Asynchronous: the caller, on the main thread, never waits for mpv.
        mpv_command_async(handle, 0, &pointers)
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

/// Reads mpv's events. mpv keeps it alive through the wake-up callback until
/// the instance is destroyed, so a late wake-up never finds it gone.
private final class EventPump: @unchecked Sendable {
    let handle: OpaquePointer
    private let layer: CAMetalLayer // kept for as long as mpv draws into it
    private let onSignal: @Sendable (MPVSignal) -> Void
    private let queue = DispatchQueue(label: "potluck.mpv.events", qos: .userInitiated)
    private var isDestroyed = false // only touched on `queue`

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
                onSignal(.fileLoaded(streamInfo()))
            case MPV_EVENT_PLAYBACK_RESTART:
                onSignal(.playbackRestart)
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

    private func streamInfo() -> MPVStreamInfo {
        var info = MPVStreamInfo()
        var duration = 0.0
        if mpv_get_property(handle, "duration", MPV_FORMAT_DOUBLE, &duration) >= 0 { info.duration = duration }

        let count = string("track-list/count").flatMap(Int.init) ?? 0
        for index in 0 ..< count {
            let prefix = "track-list/\(index)"
            guard let type = string("\(prefix)/type"), type == "audio" || type == "sub",
                  let id = string("\(prefix)/id").flatMap(Int.init)
            else { continue }
            let track = PlayerTrack(
                id: id,
                title: string("\(prefix)/title"),
                languageCode: string("\(prefix)/lang"),
                isForced: string("\(prefix)/forced") == "yes",
                isDefault: string("\(prefix)/default") == "yes",
                isSelected: string("\(prefix)/selected") == "yes",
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
