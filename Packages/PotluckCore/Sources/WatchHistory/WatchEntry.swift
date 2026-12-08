// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging

/// What the app remembers about watching one film.
///
/// It is keyed by the film's TMDB or IMDb ID, not by a server's item, so
/// resuming works whichever remote plays the film.
public struct WatchEntry: Codable, Sendable, Hashable, Identifiable {
    /// The share of a film after which it counts as played.
    public static let playedFraction = 0.9

    public var id: MovieID
    /// Where to resume from, in seconds. Zero for a film that was played to
    /// the end or put back to unplayed.
    public var position: TimeInterval
    /// The film's length in seconds, when known.
    public var duration: TimeInterval?
    public var isPlayed: Bool
    /// When this was last changed, on whichever device changed it.
    public var updatedAt: Date

    public init(id: MovieID, position: TimeInterval, duration: TimeInterval? = nil, isPlayed: Bool = false, updatedAt: Date) {
        self.id = id
        self.position = position
        self.duration = duration
        self.isPlayed = isPlayed
        self.updatedAt = updatedAt
    }

    /// Settles two versions of the same film's entry: the most recent update
    /// wins.
    ///
    /// Two updates stamped with the very same time are settled by fixed
    /// rules (played over unplayed, then the later position), so every
    /// device ends up with the same entry whatever order the versions
    /// arrive in.
    public static func winner(_ a: WatchEntry, _ b: WatchEntry) -> WatchEntry {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        if a.isPlayed != b.isPlayed { return a.isPlayed ? a : b }
        if a.position != b.position { return a.position > b.position ? a : b }
        return (a.duration ?? 0) >= (b.duration ?? 0) ? a : b
    }
}
