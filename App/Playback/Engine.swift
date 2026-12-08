// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import SwiftUI

/// The one place where the app picks a playback engine and its picture.
///
/// For now it is the temporary engine on Apple's player. When the VLCKit and
/// MPVKit engines are merged, this is the only file that changes.
@MainActor
enum Engine {
    static let displayName = "Apple's player (temporary)"

    static func makePlayer() -> any Player {
        AVFoundationPlayer()
    }

    @ViewBuilder
    static func view(for player: any Player) -> some View {
        if let player = player as? AVFoundationPlayer {
            AVFoundationPlayerView(player)
        } else {
            Color.black
        }
    }

    static func stop(_ player: any Player) {
        (player as? AVFoundationPlayer)?.stop()
    }
}
