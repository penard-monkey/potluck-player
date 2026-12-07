// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import PlayerKit
import Testing

/// A stand-in engine: proves the interface can be implemented and driven.
@MainActor
private final class FakePlayer: Player {
    let events: AsyncStream<PlayerEvent>
    private let continuation: AsyncStream<PlayerEvent>.Continuation
    private(set) var position: Duration = .zero
    private(set) var isPlaying = false

    init() {
        (events, continuation) = AsyncStream.makeStream()
    }

    func play(_: URL, from position: Duration) {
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

    func finish() {
        isPlaying = false
        continuation.yield(.ended)
        continuation.finish()
    }

    func fail(_ failure: PlayerFailure) {
        isPlaying = false
        continuation.yield(.failed(failure, position: position))
        continuation.finish()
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

    @Test func failureCarriesTheLastPosition() async {
        let player = FakePlayer()
        player.play(url, from: .seconds(600))
        player.fail(.connectionLost)

        var last: PlayerEvent?
        for await event in player.events { last = event }
        #expect(last == .failed(.connectionLost, position: .seconds(600)))
    }
}
