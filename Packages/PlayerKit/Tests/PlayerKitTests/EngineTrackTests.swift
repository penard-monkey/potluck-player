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
