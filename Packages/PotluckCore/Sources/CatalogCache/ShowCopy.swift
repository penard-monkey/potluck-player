// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes

/// One remote's copy of something that can be played: a film or an episode.
/// It is what `CopyChooser` ranks.
public protocol CatalogCopy: Sendable {
    var id: CopyID { get }
}

extension CatalogCopy {
    public var remoteID: RemoteID { id.remoteID }
    public var itemID: String { id.itemID }
}

extension MovieCopy: CatalogCopy {}

/// A season and episode number, written `s1e3`. Season 0 holds specials.
public struct EpisodeNumber: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public var season: Int
    public var episode: Int

    public init(season: Int, episode: Int) {
        self.season = season
        self.episode = episode
    }

    /// True for season 0.
    public var isSpecial: Bool { season == 0 }

    public var description: String { "s\(season)e\(episode)" }

    /// Reads `s1e3`; nil for anything else.
    public init?(_ text: some StringProtocol) {
        guard text.first == "s", let e = text.firstIndex(of: "e"),
              let season = Int(text[text.index(after: text.startIndex) ..< e]),
              let episode = Int(text[text.index(after: e)...]),
              season >= 0, episode >= 0
        else { return nil }
        self.init(season: season, episode: episode)
    }

    public static func < (lhs: EpisodeNumber, rhs: EpisodeNumber) -> Bool {
        (lhs.season, lhs.episode) < (rhs.season, rhs.episode)
    }
}

/// One remote's file of an episode, as saved in the catalog cache.
///
/// A file can hold several episodes in a row (S01E01–E02): `episode` is then
/// the first and `lastEpisode` the last, and the file is a copy of each.
public struct EpisodeCopy: Codable, Sendable, Hashable, Identifiable, CatalogCopy {
    /// The longest run of episodes one file is taken to hold. A longer run
    /// is a server's mistake, and only the first episode is believed.
    public static let longestRun = 30

    public var id: CopyID
    public var title: String
    /// The season number, when the server knows it. 0 for specials.
    public var season: Int?
    /// The episode number within the season, when the server knows it.
    public var episode: Int?
    /// The last episode in the file, for a file holding several.
    public var lastEpisode: Int?
    /// The episode's own IDs, when the server knows them. They are kept but
    /// not used for matching: many episodes have none.
    public var tmdbID: String?
    public var tvdbID: String?
    public var imdbID: String?
    /// The file's length in seconds.
    public var runtime: TimeInterval?
    public var overview: String?
    /// The tag of the episode's still image on the server.
    public var imageTag: String?
    public var sources: [MovieCopy.Source]
    /// When the server added the file (`DateCreated`).
    public var dateAdded: Date?

    public init(
        remoteID: RemoteID,
        itemID: String,
        title: String,
        season: Int?,
        episode: Int?,
        lastEpisode: Int? = nil,
        tmdbID: String? = nil,
        tvdbID: String? = nil,
        imdbID: String? = nil,
        runtime: TimeInterval? = nil,
        overview: String? = nil,
        imageTag: String? = nil,
        sources: [MovieCopy.Source] = [],
        dateAdded: Date? = nil
    ) {
        self.id = CopyID(remoteID: remoteID, itemID: itemID)
        self.title = title
        self.season = season
        self.episode = episode
        self.lastEpisode = lastEpisode
        self.tmdbID = tmdbID
        self.tvdbID = tvdbID
        self.imdbID = imdbID
        self.runtime = runtime
        self.overview = overview
        self.imageTag = imageTag
        self.sources = sources
        self.dateAdded = dateAdded
    }

    /// Every episode the file holds, in order. Empty when the server does
    /// not know the season or the episode number.
    public var numbers: [EpisodeNumber] {
        Self.numbers(season: season, episode: episode, lastEpisode: lastEpisode)
    }

    /// True for a file holding more than one episode.
    public var holdsSeveral: Bool { numbers.count > 1 }

    public static func numbers(season: Int?, episode: Int?, lastEpisode: Int?) -> [EpisodeNumber] {
        guard let season, let episode, season >= 0, episode >= 0 else { return [] }
        var last = episode
        if let lastEpisode, lastEpisode > episode, lastEpisode - episode < longestRun { last = lastEpisode }
        return (episode ... last).map { EpisodeNumber(season: season, episode: $0) }
    }
}

/// One remote's copy of a show: the series as the server lists it, with the
/// episodes that server holds.
public struct ShowCopy: Codable, Sendable, Hashable, Identifiable {
    /// The remote and the series item on it.
    public var id: CopyID
    public var title: String
    public var sortTitle: String
    public var year: Int?
    /// The show's ID at The Movie Database, when the server knows it.
    public var tmdbID: String?
    /// The show's ID at TheTVDB, when the server knows it.
    public var tvdbID: String?
    /// The show's ID at IMDb, when the server knows it.
    public var imdbID: String?
    public var overview: String?
    /// The tag of the poster image on the server, for building its address.
    public var posterTag: String?
    /// An episode's usual length in seconds, as the server gives it for the
    /// series.
    public var runtime: TimeInterval?
    /// The episodes this remote holds, in season and episode order.
    public var episodes: [EpisodeCopy]
    /// Genres, people, ratings and the rest, of the series. `dateAdded` is
    /// when the series or, if earlier, its first episode here was added.
    public var metadata: CatalogMetadata

    public var remoteID: RemoteID { id.remoteID }
    public var itemID: String { id.itemID }

    public init(
        remoteID: RemoteID,
        itemID: String,
        title: String,
        sortTitle: String? = nil,
        year: Int? = nil,
        tmdbID: String? = nil,
        tvdbID: String? = nil,
        imdbID: String? = nil,
        overview: String? = nil,
        posterTag: String? = nil,
        runtime: TimeInterval? = nil,
        episodes: [EpisodeCopy] = [],
        metadata: CatalogMetadata = CatalogMetadata()
    ) {
        self.id = CopyID(remoteID: remoteID, itemID: itemID)
        self.title = title
        self.sortTitle = sortTitle ?? title.lowercased()
        self.year = year
        self.tmdbID = tmdbID
        self.tvdbID = tvdbID
        self.imdbID = imdbID
        self.overview = overview
        self.posterTag = posterTag
        self.runtime = runtime
        self.episodes = episodes
        self.metadata = metadata
    }

    /// When the most recently added episode here was added, for "new
    /// episodes".
    public var latestEpisodeAdded: Date? {
        episodes.compactMap(\.dateAdded).max()
    }
}
