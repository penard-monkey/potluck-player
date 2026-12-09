// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import SwiftUI

/// Where the app's screens get a player and its picture, whichever engine
/// is chosen. Nothing else in the app's own screens names an engine.
@MainActor
enum Engine {
    /// A new player on the chosen engine, or on any engine in this build
    /// when the chosen one was left out. Nil only when no engine was built in.
    static func makePlayer() -> (any Player)? {
        for engine in [EngineSetting.current] + PlayerEngine.available {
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
