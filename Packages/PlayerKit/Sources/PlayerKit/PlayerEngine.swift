// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

/// The playback engines the app can use. Each sits behind `Player`.
public enum PlayerEngine: String, CaseIterable, Sendable, Identifiable {
    case vlc
    case mpv

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .vlc: "VLC"
        case .mpv: "mpv"
        }
    }

    /// The engines built into this copy of the package. Either can be left
    /// out with the `POTLUCK_ENGINES` setting in `Package.swift`.
    public static var available: [PlayerEngine] {
        var engines: [PlayerEngine] = []
        #if POTLUCK_VLC
        engines.append(.vlc)
        #endif
        #if POTLUCK_MPV
        engines.append(.mpv)
        #endif
        return engines
    }

    /// A new player on this engine, or nil when the engine was left out of
    /// the build.
    @MainActor
    public func makePlayer() -> (any Player)? {
        switch self {
        case .vlc:
            #if POTLUCK_VLC
            return VLCPlayer()
            #else
            return nil
            #endif
        case .mpv:
            #if POTLUCK_MPV
            return MPVPlayer()
            #else
            return nil
            #endif
        }
    }
}
