// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import SwiftUI

/// Which playback engine the app uses. Set from the debug menu while both
/// engines are being compared.
enum EngineSetting {
    static let key = "playerEngine"

    static var current: PlayerEngine {
        let saved = UserDefaults.standard.string(forKey: key).flatMap(PlayerEngine.init(rawValue:))
        return saved ?? PlayerEngine.available.first ?? .vlc
    }
}
