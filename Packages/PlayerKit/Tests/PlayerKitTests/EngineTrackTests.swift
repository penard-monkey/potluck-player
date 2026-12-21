// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import PlayerKit
import PlayerKitVLC
import Testing

/// Each engine opens a real file and lists its tracks and chapters the same
/// way, so that the app's choices work whichever engine plays.
@MainActor
@Suite(.serialized) struct EngineTrackTests {
    private let file = Bundle.module.url(forResource: "Resources/languages-and-chapters", withExtension: "mkv")!

    @Test(arguments: [PlayerEngine.mpv, .vlc])
    func listsTracksAndChapters(_ engine: PlayerEngine) async throws {
        VLCEngine.install()
        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        player.setRate(1.5)
        player.play(file, from: .zero)
        #expect(await opened(player), "\(engine) never reported its tracks")

        #expect(player.audioTracks.map(\.language) == ["en", "es"])
        #expect(player.audioTracks.first?.name == TrackLanguage.name(of: "en"))
        #expect(player.audioTracks.last?.name.hasSuffix("Dub") == true)
        #expect(player.subtitleTracks.map(\.language) == ["en", "es"])
        // VLC 3 does not report the forced flag, only titles saying so.
        if engine == .mpv { #expect(player.subtitleTracks.map(\.isForced) == [false, true]) }
        #expect(player.chapters.map(\.title) == ["Opening", "Ending"])
        #expect(player.chapters.map(\.start) == [.zero, .seconds(2)])
        #expect(player.rate == 1.5)

        let spanish = try #require(player.audioTracks.last)
        player.selectAudioTrack(spanish.id)
        let english = try #require(player.subtitleTracks.first)
        player.selectSubtitleTrack(english.id)
        try await Task.sleep(for: .milliseconds(300))
        #expect(player.audioTracks.first(where: \.isSelected)?.id == spanish.id)
        #expect(player.subtitleTracks.first(where: \.isSelected)?.id == english.id)
    }

    @Test(arguments: [PlayerEngine.mpv, .vlc])
    func listsSubtitleFilesBesideTheStream(_ engine: PlayerEngine) async throws {
        VLCEngine.install()
        let folder = FileManager.default.temporaryDirectory.appending(path: "beside-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Named as downloads name them: by index, saying nothing of themselves.
        let srt = folder.appending(path: "7.srt")
        try Data("1\n00:00:00,500 --> 00:00:03,500\nBonjour\n\n".utf8).write(to: srt)
        let ass = folder.appending(path: "3.ass")
        try Data("""
        [Script Info]
        ScriptType: v4.00+

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:00.50,0:00:03.50,Default,,0,0,0,,Hallo

        """.utf8).write(to: ass)

        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        player.play(file, from: .zero, subtitles: [
            ExternalSubtitle(url: srt, language: "fre", isForced: true),
            ExternalSubtitle(url: ass, title: "Beside", language: "ger"),
        ])
        #expect(await opened(player), "\(engine) never reported its tracks")

        // The file's own two, then the ones beside it, with what the
        // server said of them.
        let tracks = player.subtitleTracks
        #expect(tracks.map(\.language) == ["en", "es", "fr", "de"])
        #expect(tracks.map(\.isForced) == [false, engine == .mpv, true, false])
        #expect(tracks[2].name == "\(TrackLanguage.name(of: "fr")) (Forced)")
        #expect(tracks[3].name.hasSuffix("Beside") || tracks[3].name.hasPrefix("Beside"))

        let beside = try #require(tracks.last)
        player.selectSubtitleTrack(beside.id)
        try await Task.sleep(for: .milliseconds(300))
        #expect(player.subtitleTracks.first(where: \.isSelected)?.id == beside.id)
    }

    @Test(arguments: [PlayerEngine.mpv, .vlc])
    func reportsTheEnd(_ engine: PlayerEngine) async throws {
        VLCEngine.install()
        let player = try #require(engine.makePlayer())
        defer { player.stop() }
        player.play(file, from: .zero)
        #expect(await wait(for: .ended, from: player, seconds: 15), "\(engine) never said the stream ended")
    }

    /// Waits for `.tracksLoaded`, for up to ten seconds.
    private func opened(_ player: any Player) async -> Bool {
        await wait(for: .tracksLoaded, from: player, seconds: 10)
    }

    private func wait(for wanted: PlayerEvent, from player: any Player, seconds: Int) async -> Bool {
        let events = player.events
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await event in events where event == wanted { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }
}
