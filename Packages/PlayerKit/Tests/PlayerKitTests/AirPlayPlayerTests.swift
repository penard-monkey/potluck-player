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

    #if DEBUG
    /// As in Picture in Picture: the system pauses AVPlayer when headphones
    /// are unplugged, and something else may start it again.
    @Test func itSaysWhenItIsPausedAndStartedFromOutside() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "silence-\(UUID()).wav")
        try silence(seconds: 20).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let player = AirPlayPlayer(forPictureInPicture: true)
        defer { player.stop() }
        let listener = EventListener(player)
        player.play(file, from: .zero)
        #expect(await listener.waits(seconds: 8) { $0 == .tracksLoaded })
        try await Task.sleep(for: .seconds(1))

        SystemPauseRehearsal.shared.stopAVPlayer()
        #expect(await listener.waits(seconds: 8) { $0 == .paused })

        // The app's own pause and play are not told back to it.
        listener.forget()
        player.resume()
        try await Task.sleep(for: .milliseconds(600))
        player.pause()
        try await Task.sleep(for: .milliseconds(600))
        #expect(!listener.events.contains(.paused) && !listener.events.contains(.resumed))
        SystemPauseRehearsal.shared.startAVPlayer()
        #expect(await listener.waits(seconds: 8) { $0 == .resumed })
    }

    private func silence(seconds: Int) -> Data {
        let rate = 8000
        let bytes = rate * seconds * 2
        func little(_ value: Int, _ size: Int) -> Data { Data((0 ..< size).map { UInt8(value >> (8 * $0) & 0xFF) }) }
        var wave = Data("RIFF".utf8)
        wave += little(36 + bytes, 4)
        wave += Data("WAVEfmt ".utf8)
        for (value, size) in [(16, 4), (1, 2), (1, 2), (rate, 4), (rate * 2, 4), (2, 2), (16, 2)] {
            wave += little(value, size)
        }
        wave += Data("data".utf8)
        wave += little(bytes, 4)
        return wave + Data(count: bytes)
    }
    #endif

    @Test func itIsNeverAnEverydayEngine() {
        #expect(!PlayerEngine.allCases.map(\.rawValue).contains { $0.lowercased().contains("air") })
    }
}
#endif
