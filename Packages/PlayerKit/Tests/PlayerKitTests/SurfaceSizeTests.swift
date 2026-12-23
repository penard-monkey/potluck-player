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
    /// The player's view changes size while a film is up: the iPad is
    /// turned, or the window resized. mpv must draw for the new size.
    @MainActor
    @Suite(.serialized)
    struct SurfaceSizeTests {
        private let file = Bundle.module.url(forResource: "Resources/languages-and-chapters", withExtension: "mkv")!

        private func drawnSize(_ player: MPVPlayer, becomes size: CGSize) async -> Bool {
            let scale = player.metalLayerScale
            let deadline = ContinuousClock.now + .seconds(4)
            while ContinuousClock.now < deadline {
                if let drawn = player.drawnSize, drawn == CGSize(width: size.width * scale, height: size.height * scale) { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }

        @Test(arguments: [false, true]) func mpvDrawsForTheNewSize(paused: Bool) async throws {
            let player = MPVPlayer()
            defer { player.stop() }
            let upright = CGSize(width: 300, height: 400), onItsSide = CGSize(width: 400, height: 300)
            player.surface.frame = CGRect(origin: .zero, size: upright)
            let listener = EventListener(player)
            player.play(file, from: .zero)
            #expect(await listener.waits(seconds: 10, for: EventListener.isPosition))
            #expect(await drawnSize(player, becomes: upright))
            if paused { player.pause() }
            // There and back, and there again.
            for size in [onItsSide, upright, onItsSide] {
                player.surface.frame = CGRect(origin: .zero, size: size)
                #expect(await drawnSize(player, becomes: size), "mpv still draws for \(String(describing: player.drawnSize))")
            }
            #expect(!listener.events.contains(.paused))
        }

        /// MoltenVK may give the layer its new size before the view does.
        @Test func aSizeTheLayerAlreadyHasIsStillDrawnFor() async throws {
            let player = MPVPlayer()
            defer { player.stop() }
            let view = try #require(player.surface as? MPVSurfaceView)
            view.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            let listener = EventListener(player)
            player.play(file, from: .zero)
            #expect(await listener.waits(seconds: 10, for: EventListener.isPosition))
            #expect(await drawnSize(player, becomes: CGSize(width: 600, height: 400)))
            let scale = player.metalLayerScale
            view.metalLayer.drawableSize = CGSize(width: 200 * scale, height: 400 * scale)
            view.frame = CGRect(x: 0, y: 0, width: 200, height: 400)
            #expect(await drawnSize(player, becomes: CGSize(width: 200, height: 400)))
        }

        /// A window dragged by its edge changes size many times a second.
        @Test func theLastOfManySizesStands() async throws {
            let player = MPVPlayer()
            defer { player.stop() }
            let listener = EventListener(player)
            player.play(file, from: .zero)
            #expect(await listener.waits(seconds: 10, for: EventListener.isPosition))
            player.pause()
            for width in stride(from: 400, through: 600, by: 10) {
                player.surface.frame = CGRect(x: 0, y: 0, width: width, height: 300)
                try await Task.sleep(for: .milliseconds(16))
            }
            #expect(await drawnSize(player, becomes: CGSize(width: 600, height: 300)))
        }
    }
}
#endif
