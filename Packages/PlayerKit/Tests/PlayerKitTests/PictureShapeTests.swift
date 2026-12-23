// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if canImport(Libmpv) && !os(tvOS) && DEBUG
import Foundation
@testable import PlayerKit
import Testing

extension EngineTrackTests {
    /// A conversion as a server on a Mac makes it (`h264_videotoolbox`):
    /// 320 by 180 pixels shown at 2.39:1, which only the MP4's header says,
    /// where FFmpeg does not look in HLS. mpv is told the shape.
    @MainActor
    @Suite(.serialized)
    struct PictureShapeTests {
        private let stream = Bundle.module.url(forResource: "Resources/mac-conversion/stream", withExtension: "m3u8")!

        private func shape(_ player: MPVPlayer, becomes wanted: Double) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(10)
            while ContinuousClock.now < deadline {
                if let shown = player.shownShape, abs(shown - wanted) < 0.01 { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }

        @Test func aConvertedStreamIsShownInTheShapeGiven() async {
            let player = MPVPlayer()
            defer { player.stop() }
            player.play(stream, from: .zero, subtitles: [], shape: 2.4)
            #expect(await shape(player, becomes: 2.4), "shown at \(String(describing: player.shownShape))")
        }

        /// What the shape is given for. Once this fails, mpv finds the
        /// shape by itself and no longer needs it.
        @Test func withoutItMPVTakesThePixelsForSquare() async {
            let player = MPVPlayer()
            defer { player.stop() }
            player.play(stream, from: .zero)
            #expect(await shape(player, becomes: 16.0 / 9), "shown at \(String(describing: player.shownShape))")
        }

        /// A new size has mpv set the picture up again by a change of its
        /// shape (`MPVCore.fit`), which must end at the one given.
        @Test func theShapeStaysWhenTheViewChangesSize() async throws {
            let player = MPVPlayer()
            defer { player.stop() }
            player.surface.frame = CGRect(x: 0, y: 0, width: 300, height: 400)
            player.play(stream, from: .zero, subtitles: [], shape: 2.4)
            #expect(await shape(player, becomes: 2.4))
            player.pause()
            let scale = player.metalLayerScale
            for size in [CGSize(width: 400, height: 300), CGSize(width: 300, height: 400), CGSize(width: 500, height: 300)] {
                player.surface.frame = CGRect(origin: .zero, size: size)
                let wanted = CGSize(width: size.width * scale, height: size.height * scale)
                let deadline = ContinuousClock.now + .seconds(4)
                while player.drawnSize != wanted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
                #expect(player.drawnSize == wanted)
                #expect(await shape(player, becomes: 2.4), "shown at \(String(describing: player.shownShape))")
            }
        }

        @Test func theNextStreamHasItsOwnShape() async {
            let player = MPVPlayer()
            defer { player.stop() }
            player.play(stream, from: .zero, subtitles: [], shape: 2.4)
            #expect(await shape(player, becomes: 2.4))
            player.play(stream, from: .zero)
            #expect(await shape(player, becomes: 16.0 / 9))
        }
    }
}
#endif
