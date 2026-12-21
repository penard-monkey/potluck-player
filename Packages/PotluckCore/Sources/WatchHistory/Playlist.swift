// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import CatalogCache
import Merging

/// Names a playlist. Made once, when the playlist is, and the same on every
/// device it syncs to.
public struct PlaylistID: RawRepresentable, Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static func make() -> PlaylistID {
        PlaylistID(rawValue: UUID().uuidString.lowercased())
    }

    public var description: String { rawValue }

    public static func < (lhs: PlaylistID, rhs: PlaylistID) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What a playlist holds: a film, a whole show, one season of a show or
/// one episode, by one of the title's catalog IDs.
///
/// Written `film/tmdb:10378`, `show/tmdb:1399`, `season/tmdb:1399/s2` or
/// `episode/tmdb:1399/s2e3`. The kind comes first, as in `FavouriteID`,
/// because a film's ID and a show's can be spelled the same. An episode is
/// named as history names it: the show's ID with the numbers.
public struct PlaylistItemID: RawRepresentable, Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public enum Kind: Sendable, Hashable {
        case film(MovieID)
        case show(ShowID)
        case season(Int, of: ShowID)
        case episode(EpisodeNumber, of: ShowID)
    }

    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static func film(_ id: MovieID) -> PlaylistItemID {
        PlaylistItemID(rawValue: "film/\(id.rawValue)")
    }

    public static func show(_ id: ShowID) -> PlaylistItemID {
        PlaylistItemID(rawValue: "show/\(id.rawValue)")
    }

    public static func season(_ number: Int, of show: ShowID) -> PlaylistItemID {
        PlaylistItemID(rawValue: "season/\(show.rawValue)/s\(number)")
    }

    public static func episode(_ number: EpisodeNumber, of show: ShowID) -> PlaylistItemID {
        PlaylistItemID(rawValue: "episode/\(MovieID.episode(number, of: show).rawValue)")
    }

    /// What this names; nil for a name this build cannot read, which a
    /// later build may have written.
    public var kind: Kind? {
        func rest(after prefix: String) -> String? {
            rawValue.hasPrefix(prefix) ? String(rawValue.dropFirst(prefix.count)) : nil
        }
        if let film = rest(after: "film/") { return .film(MovieID(rawValue: film)) }
        if let show = rest(after: "show/") { return .show(ShowID(rawValue: show)) }
        if let episode = rest(after: "episode/") {
            guard let (show, number) = MovieID(rawValue: episode).episode else { return nil }
            return .episode(number, of: show)
        }
        if let season = rest(after: "season/") {
            guard let slash = season.lastIndex(of: "/"), slash != season.startIndex,
                  season[season.index(after: slash)...].first == "s",
                  let number = Int(season[season.index(slash, offsetBy: 2)...])
            else { return nil }
            return .season(number, of: ShowID(rawValue: String(season[..<slash])))
        }
        return nil
    }

    /// The show this names, or a season or episode of; nil for a film.
    public var showID: ShowID? {
        switch kind {
        case let .show(show), let .season(_, show), let .episode(_, show): show
        case .film, nil: nil
        }
    }

    public var description: String { rawValue }

    public static func < (lhs: PlaylistItemID, rhs: PlaylistItemID) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A playlist the person made: its name and where it goes among the
/// others. What it holds is kept apart, one `PlaylistItem` each.
///
/// Playlists belong to the app: none is read from a server and none is
/// written to one. A deleted playlist is kept, with `isDeleted` true, so
/// the deletion reaches the person's other devices.
public struct Playlist: Codable, Sendable, Hashable, Identifiable {
    public var id: PlaylistID
    public var name: String
    /// Where it goes in the list of playlists: the smallest first.
    public var position: Double
    public var isDeleted: Bool
    /// When the name, the position or the deletion last changed.
    public var updatedAt: Date

    public init(id: PlaylistID, name: String, position: Double, isDeleted: Bool = false, updatedAt: Date) {
        self.id = id
        self.name = name
        self.position = position
        self.isDeleted = isDeleted
        self.updatedAt = updatedAt
    }

    /// Settles two versions of one playlist: the most recent change wins,
    /// and at the very same time a deletion, then the rest by value, so
    /// every device settles alike.
    public static func winner(_ a: Playlist, _ b: Playlist) -> Playlist {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        if a.isDeleted != b.isDeleted { return a.isDeleted ? a : b }
        return (a.name, a.position) <= (b.name, b.position) ? a : b
    }
}

/// One title in one playlist. Each title is in a playlist once; taking it
/// out keeps the entry with `isRemoved` true, so the removal syncs.
public struct PlaylistItem: Codable, Sendable, Hashable, Identifiable {
    /// The playlist and the title together: an item's name in the cloud.
    public struct Key: Hashable, Codable, Sendable, Comparable {
        public let playlist: PlaylistID
        public let item: PlaylistItemID

        public init(playlist: PlaylistID, item: PlaylistItemID) {
            self.playlist = playlist
            self.item = item
        }

        public static func < (lhs: Key, rhs: Key) -> Bool { (lhs.playlist, lhs.item) < (rhs.playlist, rhs.item) }
    }

    public var playlist: PlaylistID
    public var item: PlaylistItemID
    /// Where it goes in the playlist: the smallest first. A move gives it a
    /// position between its new neighbours', so only that item changes.
    public var position: Double
    public var isRemoved: Bool
    public var updatedAt: Date

    public var id: Key { Key(playlist: playlist, item: item) }

    public init(playlist: PlaylistID, item: PlaylistItemID, position: Double, isRemoved: Bool = false, updatedAt: Date) {
        self.playlist = playlist
        self.item = item
        self.position = position
        self.isRemoved = isRemoved
        self.updatedAt = updatedAt
    }

    /// Settles two versions of one item: the most recent change wins, and
    /// at the very same time the one still in the playlist.
    public static func winner(_ a: PlaylistItem, _ b: PlaylistItem) -> PlaylistItem {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        if a.isRemoved != b.isRemoved { return a.isRemoved ? b : a }
        return a.position <= b.position ? a : b
    }
}

extension MergedMovie {
    /// Every name the film may be kept under in a playlist, the one a new
    /// item is saved under first.
    public var playlistItemIDs: [PlaylistItemID] { allIDs.map(PlaylistItemID.film) }
}

extension MergedShow {
    /// Every name the whole show may be kept under in a playlist.
    public var playlistItemIDs: [PlaylistItemID] { allIDs.map(PlaylistItemID.show) }

    /// Every name one of its seasons may be kept under.
    public func playlistItemIDs(season: Int) -> [PlaylistItemID] {
        allIDs.map { PlaylistItemID.season(season, of: $0) }
    }

    /// Every name one of its episodes may be kept under. Empty for an
    /// episode with no number, which cannot go in a playlist.
    public func playlistItemIDs(episode: MergedEpisode) -> [PlaylistItemID] {
        guard let number = episode.number else { return [] }
        return allIDs.map { PlaylistItemID.episode(number, of: $0) }
    }
}
