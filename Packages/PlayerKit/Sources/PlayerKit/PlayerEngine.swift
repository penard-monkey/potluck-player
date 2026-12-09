// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Synchronization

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

    /// The engines in this build. mpv is part of this module, unless it was
    /// left out with the `POTLUCK_ENGINES` setting in `Package.swift`. VLC
    /// is in the module `PlayerKitVLC` and is here only once
    /// `VLCEngine.install()` has been called, which an app that does not
    /// link that module never does.
    public static var available: [PlayerEngine] {
        allCases.filter { $0.maker != nil }
    }

    /// A new player on this engine, or nil when the engine is not in the
    /// build.
    @MainActor
    public func makePlayer() -> (any Player)? {
        maker?()
    }

    /// Adds an engine that lives in a module of its own.
    public static func install(_ engine: PlayerEngine, _ make: @escaping Maker) {
        installed.withLock { $0[engine] = make }
    }

    public typealias Maker = @MainActor @Sendable () -> any Player

    private static let installed = Mutex<[PlayerEngine: Maker]>([:])

    private var maker: Maker? {
        #if POTLUCK_MPV
        if self == .mpv { return { MPVPlayer() } }
        #endif
        return Self.installed.withLock { $0[self] }
    }
}
