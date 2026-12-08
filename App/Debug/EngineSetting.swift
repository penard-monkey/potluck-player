// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import SwiftUI

/// Which playback engine the app uses: the one chosen in the servers screen
/// or the Debug menu, and otherwise the default.
enum EngineSetting {
    static let key = "playerEngine"

    /// mpv, which the engine comparison recommends (docs/player-engines.md),
    /// or whichever engine this build has when mpv was left out.
    static var fallback: PlayerEngine {
        PlayerEngine.available.contains(.mpv) ? .mpv : PlayerEngine.available.first ?? .mpv
    }

    static var current: PlayerEngine {
        let saved = UserDefaults.standard.string(forKey: key).flatMap(PlayerEngine.init(rawValue:))
        return saved.flatMap { PlayerEngine.available.contains($0) ? $0 : nil } ?? fallback
    }
}
