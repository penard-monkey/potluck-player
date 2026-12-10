// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes

/// Identifies a show across remotes.
///
/// There are four kinds, written `tmdb:1399`, `tvdb:121361`,
/// `imdb:tt0944947` and `copy:<remote>/<item>`. The last is for a show with
/// none of the three IDs: it names the one remote's series, since nothing
/// says which series on other remotes are the same show.
///
/// A show's ID is not a film's: TMDB numbers films and shows separately, so
/// `tmdb:1399` here and `MovieID.tmdb("1399")` are different things.
public struct ShowID: RawRepresentable, Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static func tmdb(_ id: String) -> ShowID {
        ShowID(rawValue: "tmdb:\(id)")
    }

    public static func tvdb(_ id: String) -> ShowID {
        ShowID(rawValue: "tvdb:\(id)")
    }

    public static func imdb(_ id: String) -> ShowID {
        ShowID(rawValue: "imdb:\(id.lowercased())")
    }

    public static func unmatched(_ copy: CopyID) -> ShowID {
        ShowID(rawValue: "copy:\(copy.remoteID.rawValue)/\(copy.itemID)")
    }

    /// False for a show with no TMDB, TVDB or IMDb ID.
    public var isShared: Bool { !rawValue.hasPrefix("copy:") }

    public var description: String { rawValue }

    public static func < (lhs: ShowID, rhs: ShowID) -> Bool {
        // Shorter first, so numeric IDs sort by value.
        (lhs.rawValue.count, lhs.rawValue) < (rhs.rawValue.count, rhs.rawValue)
    }
}

/// Watch history is kept under `MovieID` for episodes as well as films: an
/// episode's is its show's ID, then its season and episode, such as
/// `tmdb:1399/s1e3`. It names the episode, not a server's item, so resuming
/// works whichever remote plays it.
extension MovieID {
    public static func episode(_ number: EpisodeNumber, of show: ShowID) -> MovieID {
        MovieID(rawValue: "\(show.rawValue)/\(number)")
    }

    /// The show and the season and episode this ID names; nil for a film's
    /// ID, and for an episode with no number.
    public var episode: (show: ShowID, number: EpisodeNumber)? {
        guard let slash = rawValue.lastIndex(of: "/"),
              let number = EpisodeNumber(rawValue[rawValue.index(after: slash)...]),
              slash != rawValue.startIndex
        else { return nil }
        return (ShowID(rawValue: String(rawValue[..<slash])), number)
    }
}

/// One episode of a merged show, with its files on one or more remotes.
public struct MergedEpisode: Identifiable, Sendable, Hashable {
    /// The ID history is saved under: the show's ID with the season and
    /// episode. An episode with no number has `copy:<remote>/<item>`, its
    /// one file's own.
    public let id: MovieID
    /// Every ID the episode is known by, `id` first: one for each of the
    /// show's IDs. History is looked up under all of them.
    public let allIDs: [MovieID]
    /// The season and episode; nil when the server knows neither, in which
    /// case the episode is never matched with another.
    public let number: EpisodeNumber?
    public let title: String
    /// The episode's length in seconds. For an episode that only exists in
    /// a file holding several, the length of that file.
    public let runtime: TimeInterval?
    public let overview: String?
    /// The files, in a stable order. Never empty. A file holding several
    /// episodes is among the copies of each of them.
    public let copies: [EpisodeCopy]
    /// When the first remote added a file of it: the earliest of its files.
    public let dateAdded: Date?

    public init(
        id: MovieID,
        allIDs: [MovieID],
        number: EpisodeNumber?,
        title: String,
        runtime: TimeInterval?,
        overview: String?,
        copies: [EpisodeCopy],
        dateAdded: Date? = nil
    ) {
        self.id = id
        self.allIDs = allIDs
        self.number = number
        self.title = title
        self.runtime = runtime
        self.overview = overview
        self.copies = copies
        self.dateAdded = dateAdded
    }

    /// True for an episode of season 0.
    public var isSpecial: Bool { number?.isSpecial ?? false }

    /// The remotes that hold a file of it.
    public var remoteIDs: Set<RemoteID> {
        Set(copies.map(\.remoteID))
    }

    /// The history IDs of every episode in `copy`'s file, this one first.
    /// More than one only for a file holding several episodes: they are all
    /// watched once the file has been.
    public func historyIDs(playing copy: EpisodeCopy) -> [MovieID] {
        guard let show = id.episode?.show else { return [id] }
        return [id] + copy.numbers.filter { $0 != number }.map { .episode($0, of: show) }
    }
}

/// One season of a merged show. Season 0 holds the specials.
public struct MergedSeason: Identifiable, Sendable, Hashable {
    public let number: Int
    /// The season's episodes from every remote, in order. Never empty.
    public let episodes: [MergedEpisode]

    public init(number: Int, episodes: [MergedEpisode]) {
        self.number = number
        self.episodes = episodes
    }

    public var id: Int { number }
    public var isSpecials: Bool { number == 0 }
}

/// One show in the merged catalog, with its series on one or more remotes
/// and the episodes of all of them merged.
public struct MergedShow: Identifiable, Sendable, Hashable {
    /// The TMDB ID when any copy has it, else the TVDB one, else the IMDb
    /// one, else the single copy's own.
    public let id: ShowID
    /// Every ID the show is known by, `id` first.
    public let allIDs: [ShowID]
    public let title: String
    public let sortTitle: String
    public let year: Int?
    public let overview: String?
    /// The series on each remote, in a stable order. Never empty.
    public let copies: [ShowCopy]
    /// The seasons in order, specials (season 0) first when there are any.
    public let seasons: [MergedSeason]
    /// Episodes whose season or episode number no server knows. Each is its
    /// own entry and belongs to no season.
    public let unnumbered: [MergedEpisode]
    /// An episode's usual length in seconds.
    public let runtime: TimeInterval?
    /// The series' genres, people, ratings, dates, merged from the copies.
    /// `dateAdded` is when the show first arrived on any remote.
    public let metadata: MergedMetadata

    public init(
        id: ShowID,
        allIDs: [ShowID],
        title: String,
        sortTitle: String,
        year: Int?,
        overview: String?,
        copies: [ShowCopy],
        seasons: [MergedSeason],
        unnumbered: [MergedEpisode] = [],
        runtime: TimeInterval? = nil,
        metadata: MergedMetadata = MergedMetadata()
    ) {
        self.id = id
        self.allIDs = allIDs
        self.title = title
        self.sortTitle = sortTitle
        self.year = year
        self.overview = overview
        self.copies = copies
        self.seasons = seasons
        self.unnumbered = unnumbered
        self.runtime = runtime
        self.metadata = metadata
    }

    /// When the newest episode arrived: the latest of the episodes' dates
    /// added, each episode counting from its first file on any remote. For
    /// "new episodes".
    public var latestEpisodeAdded: Date? {
        (episodes + unnumbered).compactMap(\.dateAdded).max()
    }

    /// The remotes that hold any of it.
    public var remoteIDs: Set<RemoteID> {
        Set(copies.map(\.remoteID))
    }

    /// Every numbered episode, in season and episode order.
    public var episodes: [MergedEpisode] {
        seasons.flatMap(\.episodes)
    }

    public var episodeCount: Int {
        seasons.reduce(unnumbered.count) { $0 + $1.episodes.count }
    }

    public func episode(_ number: EpisodeNumber) -> MergedEpisode? {
        seasons.first { $0.number == number.season }?.episodes.first { $0.number == number }
    }

    /// The episode with this history ID, under any of the show's IDs.
    public func episode(for id: MovieID) -> MergedEpisode? {
        if let (show, number) = id.episode, allIDs.contains(show) { return episode(number) }
        return unnumbered.first { $0.id == id }
    }
}
