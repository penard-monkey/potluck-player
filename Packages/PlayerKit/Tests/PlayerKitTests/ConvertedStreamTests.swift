// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import PlayerKit
import PlayerKitVLC
import Testing

/// Server a's conversions, as the app asks for them (`RemoteConnection.hlsStreamURL`):
/// each engine plays a stream at 1.5 Mbps and seeks in it, and plays and
/// seeks in a conversion downloaded by segments and joined into one file,
/// as converted downloads are kept.
///
/// Only with `POTLUCK_DEV_SERVERS=1` and the dev servers up. The server's
/// work is stopped after each test.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["POTLUCK_DEV_SERVERS"] == "1"))
struct ConvertedStreamTests {
    private static let server = URL(string: "http://127.0.0.1:\(ProcessInfo.processInfo.environment["POTLUCK_DEV_PORT_A"] ?? "8196")")!
    private static let deviceID = "playerkit-tests"

    @Test(arguments: [PlayerEngine.mpv, .vlc])
    func aStreamAtOneAndAHalfMegabitsPlaysAndSeeks(_ engine: PlayerEngine) async throws {
        VLCEngine.install()
        let token = try await Self.signIn()
        let item = try await Self.item(named: "Tears of Steel", token: token)
        let session = "playerkit-\(engine)-\(UUID().uuidString.prefix(8))"
        defer { Task { await Self.stopConverting(session, token: token) } }
        let url = Self.master(item: item, session: session, token: token)

        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        let positions = Positions(player)
        player.play(url, from: .seconds(30))
        #expect(await positions.reach(.seconds(31), within: .seconds(30)), "\(engine) never played the stream")

        // Far ahead: the server starts converting from there.
        await player.seek(to: .seconds(500))
        #expect(await positions.reach(.seconds(501), within: .seconds(30)), "\(engine) never played after seeking")
        #expect(player.position < .seconds(560))
        player.stop()
        await Self.stopConverting(session, token: token)
    }

    /// From the start, a conversion shows its first frame and every second
    /// after it. mpv's seek at the start (`loadfile … start=0`) went past
    /// the whole first segment: the position went from 0:00 to 0:07 a
    /// second after the picture came (`MPVPlayer.convertedSeekOffset`).
    @Test(arguments: [PlayerEngine.mpv, .vlc])
    func aConversionStartsAtItsFirstFrame(_ engine: PlayerEngine) async throws {
        VLCEngine.install()
        let token = try await Self.signIn()
        let item = try await Self.item(named: "Tears of Steel", token: token)
        let session = "playerkit-start-\(engine)-\(UUID().uuidString.prefix(8))"
        defer { Task { await Self.stopConverting(session, token: token) } }
        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        let positions = Positions(player)
        player.play(Self.master(item: item, session: session, token: token), from: .zero)
        #expect(await positions.reach(.seconds(8), within: .seconds(30)), "\(engine) never played the stream")
        let first = try #require(positions.reports.first?.position)
        #expect(first < .milliseconds(500), "\(engine) started at \(first)")
        #expect(positions.largestLeap < .milliseconds(1500), "\(engine) went past \(positions.largestLeap)")
        player.stop()
        await Self.stopConverting(session, token: token)
    }

    /// A conversion opened partway lands where it was asked to: in the
    /// first segment, and past it. mpv lands on the very place; VLC on the
    /// keyframe before it, at the start of its segment (six seconds), which
    /// shows a few seconds again but skips nothing.
    @Test(arguments: [PlayerEngine.mpv, .vlc], [3, 62])
    func aConversionOpensWhereItWasLeft(_ engine: PlayerEngine, seconds: Int) async throws {
        VLCEngine.install()
        let token = try await Self.signIn()
        let item = try await Self.item(named: "Tears of Steel", token: token)
        let session = "playerkit-resume-\(engine)-\(UUID().uuidString.prefix(8))"
        defer { Task { await Self.stopConverting(session, token: token) } }
        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        let positions = Positions(player)
        let target = Duration.seconds(seconds)
        player.play(Self.master(item: item, session: session, token: token), from: target)
        #expect(await positions.reach(target + .seconds(3), within: .seconds(30)), "\(engine) never played the stream")
        let first = try #require(positions.reports.first?.position)
        Self.expectLanded(first, at: target, engine: engine)
        #expect(positions.largestLeap < .milliseconds(1500), "\(engine) went past \(positions.largestLeap)")
        player.stop()
        await Self.stopConverting(session, token: token)
    }

    /// Night mode goes to the very place playback is at, to let go of the
    /// sound already queued. In a conversion too that skips nothing, in the
    /// first segment and past it.
    @Test(arguments: [2, 20])
    func nightModeKeepsTheConversionsPlace(seconds: Int) async throws {
        let token = try await Self.signIn()
        let item = try await Self.item(named: "Tears of Steel", token: token)
        let session = "playerkit-night-\(UUID().uuidString.prefix(8))"
        defer { Task { await Self.stopConverting(session, token: token) } }
        let player = try #require(PlayerEngine.mpv.makePlayer())
        defer {
            player.stop()
            player.setNightMode(false)
        }
        let positions = Positions(player)
        player.play(Self.master(item: item, session: session, token: token), from: .zero)
        #expect(await positions.reach(.seconds(seconds), within: .seconds(60)), "never played the stream")
        player.setNightMode(true)
        #expect(await positions.reach(.seconds(seconds + 4), within: .seconds(20)), "never played on")
        #expect(positions.largestLeap < .milliseconds(1800), "went past \(positions.largestLeap)")
        player.stop()
        await Self.stopConverting(session, token: token)
    }

    /// Seeks while a conversion plays land where they were asked to: back
    /// into the first segment, from mpv's cache, and ahead into one not
    /// yet fetched, from the server.
    @Test(arguments: [PlayerEngine.mpv, .vlc])
    func seeksInAConversionLandWhereAsked(_ engine: PlayerEngine) async throws {
        VLCEngine.install()
        let token = try await Self.signIn()
        let item = try await Self.item(named: "Tears of Steel", token: token)
        let session = "playerkit-seeks-\(engine)-\(UUID().uuidString.prefix(8))"
        defer { Task { await Self.stopConverting(session, token: token) } }
        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        let positions = Positions(player)
        player.play(Self.master(item: item, session: session, token: token), from: .zero)
        #expect(await positions.reach(.seconds(9), within: .seconds(30)), "\(engine) never played the stream")
        for target in [Duration.seconds(2), .seconds(62)] {
            let mark = positions.reports.count
            await player.seek(to: target)
            #expect(await positions.report(after: mark, within: .seconds(20)), "\(engine) never played after seeking")
            Self.expectLanded(positions.reports[mark].position, at: target, engine: engine)
            #expect(await positions.reach(target + .seconds(3), within: .seconds(10)))
            // VLC's first positions after a seek run ahead of the time
            // that passes by up to three seconds (VLC 3, as before mpv
            // seeked right); VLC is in debug builds only.
            if engine == .mpv {
                let leap = positions.largestLeap(from: mark)
                #expect(leap < .milliseconds(1500), "mpv went past \(leap) after a seek to \(target)")
            }
        }
        player.stop()
        await Self.stopConverting(session, token: token)
    }

    private static func expectLanded(_ landed: Duration, at target: Duration, engine: PlayerEngine) {
        switch engine {
        case .mpv:
            #expect(landed >= target - .seconds(1) && landed <= target + .seconds(1), "mpv landed at \(landed) for \(target)")
        default:
            #expect(landed >= target - .seconds(7) && landed <= target + .seconds(1), "\(engine) landed at \(landed) for \(target)")
        }
    }

    /// Audio only, as the app asks for it: the conversion with the sound
    /// track chosen and a picture of 160 by 90 the app never shows. It
    /// plays and seeks far ahead quickly (the server's own sound-only
    /// stream took 17 seconds to settle after a seek: AGENTS.md, "Quality").
    @Test(arguments: [PlayerEngine.mpv, .vlc])
    func audioOnlyPlaysAndSeeks(_ engine: PlayerEngine) async throws {
        VLCEngine.install()
        let token = try await Self.signIn()
        let item = try await Self.item(named: "Potluck Awkward - Large File", token: token)
        let session = "playerkit-audio-\(engine)-\(UUID().uuidString.prefix(8))"
        defer { Task { await Self.stopConverting(session, token: token) } }

        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        let positions = Positions(player)
        player.play(Self.audioOnly(item: item, session: session, token: token), from: .seconds(30))
        #expect(await positions.reach(.seconds(31), within: .seconds(30)), "\(engine) never played the stream")
        let seeking = ContinuousClock.now
        await player.seek(to: .seconds(3000))
        #expect(await positions.reach(.seconds(3001), within: .seconds(10)), "\(engine) took too long after seeking")
        print("\(engine) audio only: playing after a seek in \(ContinuousClock.now - seeking)")
        #expect(player.position < .seconds(3060))
        player.stop()
        await Self.stopConverting(session, token: token)
    }

    @Test(arguments: [PlayerEngine.mpv, .vlc])
    func audioOnlyCarriesTheSoundTrackAskedFor(_ engine: PlayerEngine) async throws {
        VLCEngine.install()
        let token = try await Self.signIn()
        let item = try await Self.item(named: "Potluck Awkward - Languages and Chapters", token: token)
        let session = "playerkit-audio-track-\(engine)-\(UUID().uuidString.prefix(8))"
        defer { Task { await Self.stopConverting(session, token: token) } }
        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        let positions = Positions(player)
        player.play(Self.audioOnly(item: item, session: session, token: token, audioStreamIndex: 2), from: .seconds(10))
        #expect(await positions.reach(.seconds(11), within: .seconds(30)), "\(engine) never played the stream")
        await player.seek(to: .seconds(120))
        #expect(await positions.reach(.seconds(121), within: .seconds(10)), "\(engine) never played after seeking")
        player.stop()
        await Self.stopConverting(session, token: token)
    }

    /// Audio only, as `RemoteConnection.hlsStreamURL` asks for it.
    private static func audioOnly(item: String, session: String, token: String, audioStreamIndex: Int? = nil) -> URL {
        var components = URLComponents(url: master(item: item, session: session, token: token), resolvingAgainstBaseURL: false)!
        let tiny = ["MaxStreamingBitrate": "200000", "VideoBitrate": "40000", "AudioBitrate": "160000", "MaxWidth": "160", "MaxHeight": "90"]
        components.queryItems = components.queryItems!.map { URLQueryItem(name: $0.name, value: tiny[$0.name] ?? $0.value) }
            + (audioStreamIndex.map { [URLQueryItem(name: "AudioStreamIndex", value: String($0))] } ?? [])
        return components.url!
    }

    /// The player's change of quality: the same player stops the
    /// conversion and plays the file as it is from the same place, while
    /// the app tells the server to stop converting.
    @Test(arguments: [PlayerEngine.mpv, .vlc])
    func fromAConversionBackToTheFileQuickly(_ engine: PlayerEngine) async throws {
        VLCEngine.install()
        let token = try await Self.signIn()
        let item = try await Self.item(named: "Potluck Awkward - Languages and Chapters", token: token)
        let session = "playerkit-back-\(engine)-\(UUID().uuidString.prefix(8))"
        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        let positions = Positions(player)
        player.play(Self.master(item: item, session: session, token: token), from: .seconds(30))
        #expect(await positions.reach(.seconds(33), within: .seconds(30)), "\(engine) never played the conversion")

        let reached = player.position
        let changed = SuspendingClock.now
        player.stop()
        let stopping = Task { await Self.stopConverting(session, token: token) }
        player.play(Self.file(item: item, token: token), from: reached)
        let back = await positions.reach(reached + .seconds(2), within: .seconds(60))
        print("\(engine): the file as it is played again after \(SuspendingClock.now - changed)")
        #expect(back, "\(engine) never played the file after the conversion")
        #expect(SuspendingClock.now - changed < .seconds(12), "\(engine) took too long to play the file")
        await stopping.value
    }

    /// The same file with no conversion before it: what the change of
    /// quality is measured against.
    @Test(arguments: [PlayerEngine.mpv, .vlc])
    func theFileAsItIsOpensQuickly(_ engine: PlayerEngine) async throws {
        VLCEngine.install()
        let token = try await Self.signIn()
        let item = try await Self.item(named: "Potluck Awkward - Languages and Chapters", token: token)
        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        let positions = Positions(player)
        let started = SuspendingClock.now
        player.play(Self.file(item: item, token: token), from: .seconds(36))
        let playing = await positions.reach(.seconds(38), within: .seconds(60))
        print("\(engine): the file as it is played after \(SuspendingClock.now - started)")
        #expect(playing, "\(engine) never played the file")
    }

    @Test(arguments: [PlayerEngine.mpv, .vlc])
    func aJoinedConversionPlaysSeeksAndEnds(_ engine: PlayerEngine) async throws {
        VLCEngine.install()
        let file = try await Self.joinedFile()
        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        let positions = Positions(player)
        player.play(file, from: .seconds(20))
        #expect(await positions.reach(.seconds(21), within: .seconds(15)), "\(engine) never played the file")
        await player.seek(to: .seconds(150))
        #expect(await positions.reach(.seconds(151), within: .seconds(15)), "\(engine) never played after seeking")
        // The file is as long as the film (three minutes): it ends there.
        await player.seek(to: .seconds(176))
        #expect(await positions.ended(within: .seconds(20)), "\(engine) never reached the end")
        #expect(positions.furthest >= .seconds(176) && positions.furthest <= .seconds(182))
    }

    // MARK: The server

    private static var joined: URL?

    /// "Potluck Awkward - Languages and Chapters" at 1.5 Mbps, every segment
    /// fetched and joined after the initialisation segment, once per run.
    /// The second half comes from a second run of the server's conversion,
    /// as after a gap, which starts its own count of fragments again: the
    /// app numbers them again when it joins them, this file does not, the
    /// harder case for an engine.
    private static func joinedFile() async throws -> URL {
        if let joined { return joined }
        let token = try await signIn()
        let item = try await item(named: "Potluck Awkward - Languages and Chapters", token: token)
        var data = Data()
        for (half, range) in [0 ..< 15, 15 ..< Int.max].enumerated() {
            let session = "playerkit-join-\(half)-\(UUID().uuidString.prefix(8))"
            let master = Self.master(item: item, session: session, token: token)
            let masterText = String(decoding: try await fetch(master), as: UTF8.self)
            let variantLine = try #require(masterText.split(separator: "\n").first { !$0.hasPrefix("#") })
            let variant = try #require(URL(string: String(variantLine), relativeTo: master)?.absoluteURL)
            let media = String(decoding: try await fetch(variant), as: UTF8.self)
            let lines = media.split(separator: "\n").map(String.init)
            if half == 0 {
                let mapLine = try #require(lines.first { $0.hasPrefix("#EXT-X-MAP:") })
                let initPath = try #require(mapLine.split(separator: "\"").dropFirst().first.map(String.init))
                data += try await fetch(try #require(URL(string: initPath, relativeTo: variant)))
            }
            let segmentPaths = lines.filter { !$0.hasPrefix("#") && !$0.isEmpty }
            for path in segmentPaths[range.clamped(to: 0 ..< segmentPaths.count)] {
                data += try await fetch(try #require(URL(string: path, relativeTo: variant)))
            }
            await stopConverting(session, token: token)
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "potluck-joined-\(UUID().uuidString).mp4")
        try data.write(to: file)
        joined = file
        return file
    }

    private static func master(item: String, session: String, token: String) -> URL {
        var components = URLComponents(url: server.appending(path: "/Videos/\(item)/master.m3u8"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            ("MediaSourceId", item), ("DeviceId", deviceID), ("PlaySessionId", session),
            ("VideoCodec", "h264"), ("AudioCodec", "aac"), ("SegmentContainer", "mp4"), ("SegmentLength", "6"),
            ("MinSegments", "1"), ("MaxStreamingBitrate", "1500000"), ("VideoBitrate", "1372000"),
            ("AudioBitrate", "128000"), ("TranscodingMaxAudioChannels", "2"), ("MaxWidth", "854"), ("MaxHeight", "480"),
            ("AllowVideoStreamCopy", "false"), ("AllowAudioStreamCopy", "false"), ("BreakOnNonKeyFrames", "false"),
            ("ApiKey", token),
        ].map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.url!
    }

    /// The file as it is, as the app asks for it (`directStreamURL`).
    private static func file(item: String, token: String) -> URL {
        var components = URLComponents(url: server.appending(path: "/Videos/\(item)/stream"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "static", value: "true"), URLQueryItem(name: "MediaSourceId", value: item),
            URLQueryItem(name: "DeviceId", value: deviceID), URLQueryItem(name: "ApiKey", value: token),
        ]
        return components.url!
    }

    private static func signIn() async throws -> String {
        var request = URLRequest(url: server.appending(path: "/Users/AuthenticateByName"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authorization(), forHTTPHeaderField: "Authorization")
        let name = ProcessInfo.processInfo.environment["POTLUCK_DEV_VIEWER"] ?? "viewer"
        let password = ProcessInfo.processInfo.environment["POTLUCK_DEV_PASSWORD"] ?? "potluck-dev"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["Username": name, "Pw": password])
        let (data, _) = try await URLSession.shared.data(for: request)
        let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return try #require(answer?["AccessToken"] as? String)
    }

    private static func item(named name: String, token: String) async throws -> String {
        var components = URLComponents(url: server.appending(path: "/Items"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "Recursive", value: "true"), URLQueryItem(name: "IncludeItemTypes", value: "Movie"),
            URLQueryItem(name: "SearchTerm", value: name),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue(authorization(token), forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = answer?["Items"] as? [[String: Any]] ?? []
        return try #require(items.first { $0["Name"] as? String == name }?["Id"] as? String)
    }

    private static func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        try #require((response as? HTTPURLResponse)?.statusCode == 200)
        return data
    }

    private static func stopConverting(_ session: String, token: String) async {
        var components = URLComponents(url: server.appending(path: "/Videos/ActiveEncodings"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "DeviceId", value: deviceID), URLQueryItem(name: "PlaySessionId", value: session)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "DELETE"
        request.setValue(authorization(token), forHTTPHeaderField: "Authorization")
        _ = try? await URLSession.shared.data(for: request)
    }

    private static func authorization(_ token: String? = nil) -> String {
        var value = #"MediaBrowser Client="PlayerKit tests", Device="tests", DeviceId="\#(deviceID)", Version="1""#
        if let token { value += #", Token="\#(token)""# }
        return value
    }
}

/// Follows a player's positions.
@MainActor
private final class Positions {
    private(set) var furthest: Duration = .zero
    private(set) var latest: Duration = .zero
    private(set) var didEnd = false
    /// Every position reported, with when it came.
    private(set) var reports: [(at: ContinuousClock.Instant, position: Duration)] = []
    private var task: Task<Void, Never>?

    init(_ player: any Player) {
        let events = player.events
        task = Task { [weak self] in
            for await event in events {
                switch event {
                case let .position(position):
                    self?.latest = position
                    self?.furthest = max(self?.furthest ?? .zero, position)
                    self?.reports.append((ContinuousClock.now, position))
                case .ended:
                    self?.didEnd = true
                default:
                    break
                }
            }
        }
    }

    deinit { task?.cancel() }

    /// How far the position went beyond the time that passed, at most,
    /// between two reports: what playback went past without showing.
    var largestLeap: Duration { largestLeap(from: 0) }

    /// The same, from the report numbered `first` on.
    func largestLeap(from first: Int) -> Duration {
        let later = reports[min(first, reports.count)...]
        return zip(later, later.dropFirst()).map { ($1.position - $0.position) - ($1.at - $0.at) }.max() ?? .zero
    }

    /// Whether the position reaches `target` in time.
    func reach(_ target: Duration, within limit: Duration) async -> Bool {
        let deadline = SuspendingClock.now + limit
        while SuspendingClock.now < deadline {
            if latest >= target { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return latest >= target
    }

    /// Whether a position comes after the first `count` in time.
    func report(after count: Int, within limit: Duration) async -> Bool {
        let deadline = SuspendingClock.now + limit
        while SuspendingClock.now < deadline, reports.count <= count {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return reports.count > count
    }

    func ended(within limit: Duration) async -> Bool {
        let deadline = SuspendingClock.now + limit
        while SuspendingClock.now < deadline, !didEnd {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return didEnd
    }
}
