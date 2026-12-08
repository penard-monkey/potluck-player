// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import Remotes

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
    /// When this was last changed, on whichever device changed it. For an
    /// imported entry, when the film was last played on the server.
    public var updatedAt: Date
    public var origin: Origin

    /// Where an entry came from.
    public enum Origin: String, Codable, Sendable {
        /// Recorded by the app: playback in it, or marking a film played or
        /// unplayed.
        case app
        /// Read from a server's own played state by `WatchHistoryImporter`.
        case imported
    }

    public init(
        id: MovieID,
        position: TimeInterval,
        duration: TimeInterval? = nil,
        isPlayed: Bool = false,
        updatedAt: Date,
        origin: Origin = .app
    ) {
        self.id = id
        self.position = position
        self.duration = duration
        self.isPlayed = isPlayed
        self.updatedAt = updatedAt
        self.origin = origin
    }

    /// Entries saved or synced before `origin` existed have none: they were
    /// all recorded by the app. An origin this version does not know is read
    /// the same way, so the entry is never treated as weaker than it is.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(MovieID.self, forKey: .id)
        position = try values.decode(TimeInterval.self, forKey: .position)
        duration = try values.decodeIfPresent(TimeInterval.self, forKey: .duration)
        isPlayed = try values.decode(Bool.self, forKey: .isPlayed)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        origin = (try? values.decodeIfPresent(String.self, forKey: .origin)).flatMap { $0 }.flatMap(Origin.init) ?? .app
    }

    /// Settles two versions of the same film's entry.
    ///
    /// **The app's own history always wins.** An entry the app recorded
    /// beats an imported one whatever their dates, on this device and when
    /// entries from another device are merged in. An import only fills
    /// gaps. Two entries of the same origin are settled by the most recent
    /// update, which for imported entries means the most recent activity on
    /// a server.
    ///
    /// Two updates stamped with the very same time are settled by fixed
    /// rules (played over unplayed, then the later position), so every
    /// device ends up with the same entry whatever order the versions
    /// arrive in.
    public static func winner(_ a: WatchEntry, _ b: WatchEntry) -> WatchEntry {
        if a.origin != b.origin { return a.origin == .app ? a : b }
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        if a.isPlayed != b.isPlayed { return a.isPlayed ? a : b }
        if a.position != b.position { return a.position > b.position ? a : b }
        return (a.duration ?? 0) >= (b.duration ?? 0) ? a : b
    }
}

/// The note that a remote's history has been imported is synced as an entry
/// of its own, with an ID no film has, so it reaches the person's other
/// devices the same way history does and needs nothing new in iCloud.
extension WatchEntry {
    private static let importPrefix = "import:"

    static func importMarker(for remote: RemoteID, at date: Date) -> WatchEntry {
        WatchEntry(id: MovieID(rawValue: importPrefix + remote.rawValue), position: 0, updatedAt: date)
    }

    /// The remote this entry marks as imported; nil for a film's entry.
    var markedRemote: RemoteID? {
        guard id.rawValue.hasPrefix(Self.importPrefix) else { return nil }
        return RemoteID(rawValue: String(id.rawValue.dropFirst(Self.importPrefix.count)))
    }
}
