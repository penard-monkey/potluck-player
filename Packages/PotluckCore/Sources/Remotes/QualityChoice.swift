// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// The quality a person chose for every playback until the app quits,
/// from a Play button's menu or the player's Quality menu: a level, or
/// automatic, which follows the setting for the kind of network the server
/// is reached on. The app keeps it in memory only.
public enum QualityChoice: Hashable, Sendable {
    case automatic
    case level(StreamLevel)

    /// The choice a level stands for; nil is automatic.
    public init(_ level: StreamLevel?) {
        self = level.map(QualityChoice.level) ?? .automatic
    }

    /// The choice a launch request names: "automatic" (or "auto"), or a
    /// level as `StreamLevel(name:)` reads it.
    public init?(name: String) {
        let folded = name.lowercased().trimmingCharacters(in: .whitespaces)
        if folded == "automatic" || folded == "auto" {
            self = .automatic
        } else if let level = StreamLevel(name: name) {
            self = .level(level)
        } else {
            return nil
        }
    }

    /// The level chosen, nil for automatic.
    public var level: StreamLevel? {
        if case let .level(level) = self { return level }
        return nil
    }

    /// The level a playback asks for: the one chosen, else `setting`.
    public func wanted(setting: StreamLevel) -> StreamLevel {
        level ?? setting
    }

    /// What a playback of a file with this picture and bitrate asks for
    /// and plays (`StreamLevel.resolved`).
    public func decide(setting: StreamLevel, width: Int?, height: Int?, bitrate: Int?) -> Decision {
        let wanted = wanted(setting: setting)
        return Decision(wanted: wanted, played: wanted.resolved(width: width, height: height, bitrate: bitrate), isChosen: level != nil)
    }

    public struct Decision: Equatable, Sendable {
        /// The level asked for.
        public let wanted: StreamLevel
        /// What plays: the original when the file is lighter than `wanted`.
        public let played: StreamLevel
        /// Whether `wanted` was chosen by the person rather than the setting.
        public let isChosen: Bool

        public init(wanted: StreamLevel, played: StreamLevel, isChosen: Bool) {
            self.wanted = wanted
            self.played = played
            self.isChosen = isChosen
        }

        /// A conversion was asked for and the file plays as it is.
        public var playsAsItIs: Bool { wanted != .original && played == .original }
    }
}

extension StreamLevel {
    /// Whether a file with this picture and bitrate is lighter than this
    /// level, so that asking for it plays the file as it is. Never for the
    /// original itself.
    public func playsAsItIs(width: Int?, height: Int?, bitrate: Int?) -> Bool {
        self != .original && resolved(width: width, height: height, bitrate: bitrate) == .original
    }
}
