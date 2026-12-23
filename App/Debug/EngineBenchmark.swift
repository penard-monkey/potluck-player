// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if DEBUG
import Darwin
import PlayerKit
import SwiftUI

/// Plays every dev-server film on every engine and writes down what happened:
/// whether it started, how long starting and seeking took, and what playing
/// cost. docs/player-engines.md is written from its output.
///
/// Launch the app with `POTLUCK_BENCH` set to where the JSON should go (a
/// path on the Mac; on a simulator any value, and the file lands in the
/// app's Documents folder). `POTLUCK_BENCH_FILMS` and `POTLUCK_BENCH_ENGINES`
/// narrow the run to comma-separated parts of film names and engine names.
@MainActor
@Observable
final class EngineBenchmark {
    static var isRequested: Bool { environment["POTLUCK_BENCH"] != nil }

    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    struct Seek: Codable {
        var target: Double
        var landed: Double?
        var milliseconds: Int?
    }

    struct Result: Codable {
        var film: String
        var server: String
        var file: String
        var engine: String
        var platform: String
        var startMilliseconds: Int?
        var failure: String?
        /// Seconds of film played per second of wall time. 1 is keeping up.
        var playbackSpeed: Double?
        /// Share of one processor core used while playing, in percent.
        var cpuPercent: Double?
        /// Energy the processor used for this app while playing, in watts.
        var cpuWatts: Double?
        var memoryMegabytes: Double?
        var seeks: [Seek] = []
        var videoCodec: String?
        var audioCodec: String?
        var decoder: String?
        var size: String?
        var output: String?
        var sound: String?
        var framesDecoded: Int?
        var framesDropped: Int?
        var subtitles: [String] = []
    }

    private(set) var player: (any Player)?
    private(set) var log: [String] = []
    private var results: [Result] = []

    func run() async {
        let (allFilms, problems) = await DevServers.films()
        problems.forEach(note)
        let wantedFilms = Self.environment["POTLUCK_BENCH_FILMS"]?.split(separator: ",").map(String.init)
        let wantedEngines = Self.environment["POTLUCK_BENCH_ENGINES"]?.split(separator: ",").map(String.init)
        let films = allFilms.filter { film in
            wantedFilms?.contains { film.name.localizedCaseInsensitiveContains($0) } ?? true
        }
        let engines = Engine.available.filter { wantedEngines?.contains($0.rawValue) ?? true }

        for film in films {
            for engine in engines {
                note("\(film.name) (\(film.server)) on \(engine.displayName)")
                let result = await measure(film, on: engine)
                results.append(result)
                note("  " + (result.failure ?? "started in \(result.startMilliseconds ?? -1) ms, cpu \(result.cpuPercent.map { "\(Int($0))%" } ?? "?")"))
                save()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        note("done")
        exit(0)
    }

    private func measure(_ film: DevFilm, on engine: PlayerEngine) async -> Result {
        var result = Result(film: film.name, server: film.server, file: film.summary, engine: engine.rawValue, platform: Self.platform)
        guard let player = engine.makePlayer() else {
            result.failure = "engine not built in"
            return result
        }
        self.player = player
        let events = EventInbox(player.events)
        defer {
            player.stop()
            events.close()
            self.player = nil
        }

        // Starting: from asking for the film to the first position report.
        var asked = ContinuousClock.now
        player.play(film.direct, from: .zero)
        switch await events.next(within: .seconds(30), where: { $0 != .tracksLoaded }) {
        case .position, .tracksLoaded, .paused, .resumed:
            result.startMilliseconds = Self.milliseconds(since: asked)
        case let .failed(failure, _):
            result.failure = "failed to start: \(failure)"
            return result
        case .ended:
            result.failure = "ended at once"
            return result
        case nil:
            result.failure = "did not start within 30 seconds"
            return result
        }

        // Playing: what ten seconds of the film cost, after it has settled.
        try? await Task.sleep(for: .seconds(4))
        let before = Usage.now()
        let positionBefore = player.position
        try? await Task.sleep(for: .seconds(10))
        let after = Usage.now()
        let wall = Self.seconds(after.time - before.time)
        result.playbackSpeed = Self.rounded(Self.seconds(player.position - positionBefore) / wall, places: 2)
        result.cpuPercent = Self.rounded((after.cpuSeconds - before.cpuSeconds) / wall * 100, places: 1)
        if let joulesAfter = after.joules, let joulesBefore = before.joules {
            result.cpuWatts = Self.rounded((joulesAfter - joulesBefore) / wall, places: 3)
        }
        result.memoryMegabytes = after.megabytes.map { Self.rounded($0, places: 0) }

        let facts = (player as? any DiagnosablePlayer)?.diagnostics ?? PlayerDiagnostics()
        result.videoCodec = facts.videoCodec
        result.audioCodec = facts.audioCodec
        result.decoder = facts.videoDecoder
        result.output = facts.videoOutput
        result.sound = facts.audioOutput
        result.framesDecoded = facts.decodedFrames
        result.framesDropped = facts.droppedFrames
        if let width = facts.videoWidth, let height = facts.videoHeight { result.size = "\(width)x\(height)" }
        result.subtitles = player.subtitleTracks.map { $0.isSelected ? "\($0.name) (shown)" : $0.name }

        // Seeking: far forward, far back, then forward again, so each seek
        // needs a part of the file that has not been read yet.
        let length = Self.seconds(facts.duration ?? film.length ?? .seconds(120))
        for fraction in [0.6, 0.15, 0.85] {
            let target = (length * fraction).rounded()
            var seek = Seek(target: target)
            asked = .now
            await player.seek(to: .seconds(target))
            let event = await events.next(within: .seconds(30)) { event in
                // Keyframe seeks land a little before the target.
                if case let .position(landed) = event { return abs(Self.seconds(landed) - target) < 20 }
                return true
            }
            if case let .position(landed) = event {
                seek.landed = Self.rounded(Self.seconds(landed), places: 1)
                seek.milliseconds = Self.milliseconds(since: asked)
            }
            result.seeks.append(seek)
            guard seek.milliseconds != nil else { break }
            try? await Task.sleep(for: .seconds(2))
        }
        return result
    }

    private func note(_ line: String) {
        NSLog("bench: %@", line)
        log.append(line)
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(results) else { return }
        #if os(macOS)
        let target = URL(fileURLWithPath: Self.environment["POTLUCK_BENCH"] ?? "bench.json")
        #else
        let target = URL.documentsDirectory.appending(path: "bench.json")
        #endif
        do { try data.write(to: target) } catch { note("could not write \(target.path): \(error)") }
    }

    private static var platform: String {
        #if os(macOS)
        "Mac"
        #elseif targetEnvironment(simulator)
        "iPad simulator"
        #else
        "iPad"
        #endif
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        Int(seconds(ContinuousClock.now - start) * 1000)
    }

    private static func rounded(_ value: Double, places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (value * scale).rounded() / scale
    }
}

/// The one reader of a player's events, with a way to wait for the next one
/// that matters.
@MainActor
private final class EventInbox {
    private var waiting: (matches: (PlayerEvent) -> Bool, resume: CheckedContinuation<PlayerEvent?, Never>)?
    private var reader: Task<Void, Never>?

    init(_ events: AsyncStream<PlayerEvent>) {
        reader = Task { [weak self] in
            for await event in events {
                self?.deliver(event)
            }
        }
    }

    func close() {
        reader?.cancel()
        deliver(nil)
    }

    /// The next event that `matches`, or nil when none comes in time. Events
    /// that arrive while nobody waits are dropped.
    func next(within limit: Duration, where matches: @escaping (PlayerEvent) -> Bool) async -> PlayerEvent? {
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { self?.deliver(nil) }
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { continuation in
            waiting = (matches, continuation)
        }
    }

    private func deliver(_ event: PlayerEvent?) {
        guard let waiting else { return }
        if let event, !waiting.matches(event) { return }
        self.waiting = nil
        waiting.resume.resume(returning: event)
    }
}

/// What the app has used so far: processor time, energy and memory.
private struct Usage {
    var time: ContinuousClock.Instant
    var cpuSeconds: Double
    var joules: Double?
    var megabytes: Double?

    static func now() -> Usage {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        var result = Usage(time: .now, cpuSeconds: cpu)

        var memory = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &memory) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if status == KERN_SUCCESS { result.megabytes = Double(memory.phys_footprint) / 1_048_576 }

        #if os(macOS)
        // The energy the system bills to this process for processor work.
        // It leaves out the display, and work done for the app elsewhere.
        var info = rusage_info_v6()
        let read = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        if read == 0 { result.joules = Double(info.ri_energy_nj) / 1e9 }
        #endif
        return result
    }
}

struct EngineBenchmarkScreen: View {
    @State private var benchmark = EngineBenchmark()

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let player = benchmark.player { PlayerView(player) }
            }
            ScrollView {
                Text(benchmark.log.suffix(8).joined(separator: "\n"))
                    .font(.footnote.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(height: 130)
        }
        #if os(macOS)
        .frame(minWidth: 1100, minHeight: 700)
        #endif
        .task { await benchmark.run() }
    }
}
#endif
