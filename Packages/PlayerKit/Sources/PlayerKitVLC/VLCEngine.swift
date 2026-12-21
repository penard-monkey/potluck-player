// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit

/// The VLC engine, in a module of its own so that an app can be built
/// without it: an app that does not link `PlayerKitVLC` has no VLCKit in it.
/// The app's release archives are built that way (docs/release.md).
public enum VLCEngine {
    /// Makes `PlayerEngine.vlc` available. Call it once, before the first
    /// look at `PlayerEngine.available`. It does nothing when VLC was left
    /// out of the package with `POTLUCK_ENGINES`.
    public static func install() {
        #if POTLUCK_VLC
        SubtitleFonts.register()
        PlayerEngine.install(.vlc) { VLCPlayer() }
        #endif
    }
}
