// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import PlayerKit
import PlayerKitVLC
import Testing

/// A stand-in engine: proves the interface can be implemented and driven.
@MainActor
private final class FakePlayer: Player {
    let events: AsyncStream<PlayerEvent>
    private let continuation: AsyncStream<PlayerEvent>.Continuation
    private(set) var position: Duration = .zero
    private(set) var isPlaying = false
    private(set) var played: [URL] = []
    private(set) var subtitleTracks: [PlayerTrack] = []

    init() {
        (events, continuation) = AsyncStream.makeStream()
    }

    func play(_ url: URL, from position: Duration) {
        played.append(url)
        self.position = position
        isPlaying = true
        continuation.yield(.position(position))
    }

    func resume() { isPlaying = true }
    func pause() { isPlaying = false }

    func seek(to position: Duration) async {
        self.position = position
        continuation.yield(.position(position))
    }

    func stop() { isPlaying = false }

    func selectSubtitleTrack(_ id: PlayerTrack.ID?) {
        subtitleTracks = subtitleTracks.map { $0.selected($0.id == id) }
    }

    func fail(_ failure: PlayerFailure, andFinish finishes: Bool) {
        isPlaying = false
        continuation.yield(.failed(failure, position: position))
        if finishes { continuation.finish() }
    }

    func finish() {
        isPlaying = false
        continuation.yield(.ended)
        continuation.finish()
    }

    func fail(_ failure: PlayerFailure) {
        fail(failure, andFinish: true)
    }
}

@MainActor
@Suite struct PlayerInterfaceTests {
    private let url = URL(string: "http://localhost:8196/Videos/1/stream")!

    @Test func reportsPositionsThenEnded() async {
        let player = FakePlayer()
        player.play(url, from: .seconds(30))
        player.pause()
        #expect(!player.isPlaying)
        player.resume()
        await player.seek(to: .seconds(90))
        player.finish()

        var received: [PlayerEvent] = []
        for await event in player.events { received.append(event) }
        #expect(received == [.position(.seconds(30)), .position(.seconds(90)), .ended])
    }

    /// An engine that cannot list sound tracks, chapters or change speed
    /// still conforms, and says so through the defaults.
    @Test func anEngineWithoutExtrasGetsTheDefaults() {
        let player: any Player = FakePlayer()
        #expect(player.audioTracks.isEmpty)
        #expect(player.chapters.isEmpty)
        player.setRate(2)
        #expect(player.rate == 1)
    }

    @Test func failureCarriesTheLastPosition() async {
        let player = FakePlayer()
        player.play(url, from: .seconds(600))
        player.fail(.connectionLost)

        var last: PlayerEvent?
        for await event in player.events { last = event }
        #expect(last == .failed(.connectionLost, position: .seconds(600)))
    }

    // MARK: Falling back to the converted version

    private let converted = URL(string: "http://localhost:8196/Videos/1/main.m3u8")!

    @Test func convertsOnlyWhenTheFileCannotBePlayed() async {
        let player = FakePlayer()
        let playback = FallbackPlayback(player: player)
        playback.play([url, converted], from: .seconds(40))
        player.fail(.unsupportedMedia, andFinish: false)
        // The failure is answered by the converted version, from the same place.
        var events = playback.events.makeAsyncIterator()
        #expect(await events.next() == .position(.seconds(40)))
        #expect(await events.next() == .position(.seconds(40)))
        #expect(player.played == [url, converted])
        #expect(playback.versionInUse == 1)

        // Nothing is left to try, so the next failure is passed on.
        player.fail(.unsupportedMedia)
        #expect(await events.next() == .failed(.unsupportedMedia, position: .seconds(40)))
        #expect(await events.next() == nil)
    }

    @Test func aLostConnectionIsNotAReasonToConvert() async {
        let player = FakePlayer()
        let playback = FallbackPlayback(player: player)
        playback.play([url, converted], from: .zero)
        player.fail(.connectionLost)

        var received: [PlayerEvent] = []
        for await event in playback.events { received.append(event) }
        #expect(received == [.position(.zero), .failed(.connectionLost, position: .zero)])
        #expect(player.played == [url])
    }

    /// Creating both in one process is also the check of the `mpvFirst`
    /// linker setting: without it, creating mpv's player quits the process.
    @Test func bothEnginesAreBuiltIn() {
        // mpv is the module's own; VLC is there once its module adds it.
        #expect(PlayerEngine.available.contains(.mpv))
        VLCEngine.install()
        #expect(PlayerEngine.available == [.vlc, .mpv])
        #expect(PlayerEngine.allCases.allSatisfy { $0.makePlayer() != nil })
    }
}
