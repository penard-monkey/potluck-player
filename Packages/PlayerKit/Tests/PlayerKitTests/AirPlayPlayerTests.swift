// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if !os(tvOS)
import Foundation
import PlayerKit
import Testing

/// The AVPlayer engine used while sending to an AirPlay device. Nothing
/// here can reach a TV; these check that it reports in the terms of
/// `PlayerEvent`, so the app's failover works while sending.
@MainActor
@Suite(.serialized) struct AirPlayPlayerTests {
    private func firstEvent(of player: AirPlayPlayer) async -> PlayerEvent? {
        var events = player.events.makeAsyncIterator()
        return await events.next()
    }

    @Test func aServerThatIsNotThereIsALostConnection() async {
        let player = AirPlayPlayer()
        // Port 9 (discard) refuses connections.
        player.play(URL(string: "http://127.0.0.1:9/Videos/1/master.m3u8")!, from: .seconds(42))
        #expect(await firstEvent(of: player) == .failed(.connectionLost, position: .seconds(42)))
        #expect(!player.isSendingToDevice)
    }

    @Test func somethingThatIsNotAFilmFails() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "not-a-film-\(UUID()).mp4")
        try Data("not a film".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let player = AirPlayPlayer()
        player.play(file, from: .zero)
        guard case let .failed(failure, _) = await firstEvent(of: player) else {
            Issue.record("expected a failure")
            return
        }
        #expect(failure != .connectionLost)
    }

    @Test func itIsNeverAnEverydayEngine() {
        #expect(!PlayerEngine.allCases.map(\.rawValue).contains { $0.lowercased().contains("air") })
    }
}
#endif
