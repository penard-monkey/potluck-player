// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import SwiftUI

// The VLC engine is a module of the player package that only some builds
// link: `POTLUCK_VLC_ENGINE` is set in project.yml by the targets that do.
// The target the scheme archives does not, so a release has no VLC in it.
#if POTLUCK_VLC_ENGINE
import PlayerKitVLC
#endif

/// Where the app's screens get a player and its picture, whichever engine
/// is chosen. Nothing else in the app's own screens names an engine.
@MainActor
enum Engine {
    /// The engines in this build. Ask here, not `PlayerEngine.available`:
    /// the first look is what adds VLC in a build that has it.
    nonisolated static let available: [PlayerEngine] = {
        #if POTLUCK_VLC_ENGINE
        VLCEngine.install()
        #endif
        return PlayerEngine.available
    }()

    /// A new player on the chosen engine, or on any engine in this build
    /// when the chosen one was left out. Nil only when no engine was built in.
    static func makePlayer() -> (any Player)? {
        for engine in [EngineSetting.current] + available {
            if let player = engine.makePlayer() {
                Log.playback("Engine: \(engine.displayName)")
                return player
            }
        }
        return nil
    }

    static func view(for player: any Player) -> some View {
        PlayerView(player)
    }
}
