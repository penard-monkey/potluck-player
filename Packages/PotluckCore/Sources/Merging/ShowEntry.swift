// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import HealthChecks
import Remotes

/// An episode of a merged show together with where it can be played now.
public struct EpisodeEntry: Identifiable, Sendable, Equatable {
    /// One file and the state of the remote that holds it.
    public struct CopyStatus: Sendable, Equatable {
        public let copy: EpisodeCopy
        public let health: RemoteHealth
    }

    public let episode: MergedEpisode
    /// Every file with its remote's state: playable ones first, nearest
    /// first, then the rest in a stable order.
    public let copies: [CopyStatus]

    public var id: MovieID { episode.id }

    /// The file to play, or nil when no remote holding the episode is online
    /// or reconnecting.
    public var nearestCopy: EpisodeCopy? {
        copies.first { $0.health.isAvailable }?.copy
    }

    /// True when the episode is downloaded to this device.
    public let isDownloaded: Bool

    /// False when the episode is to be shown greyed out: no file is online
    /// and it is not downloaded.
    public var isPlayable: Bool { isDownloaded || nearestCopy != nil }

    /// When a remote holding the episode last answered. Meant for an
    /// unplayable episode ("last seen …").
    public var lastSeen: Date? {
        copies.compactMap { status -> Date? in
            if case let .offline(lastSeen) = status.health { return lastSeen }
            return nil
        }.max()
    }

    public init(episode: MergedEpisode, health: HealthSnapshot, downloaded: Set<MovieID> = []) {
        self.episode = episode
        self.isDownloaded = !downloaded.isEmpty && episode.allIDs.contains(where: downloaded.contains)
        self.copies = CopyChooser.statuses(of: episode.copies, health: health).map {
            CopyStatus(copy: $0.copy, health: $0.health)
        }
    }
}

/// A season of a merged show, summarised from its episodes.
public struct SeasonEntry: Identifiable, Sendable, Equatable {
    public let number: Int
    public let episodes: [EpisodeEntry]

    public var id: Int { number }
    public var isSpecials: Bool { number == 0 }

    /// False when the season is to be shown greyed out: none of its
    /// episodes has a copy online.
    public var isPlayable: Bool { episodes.contains(where: \.isPlayable) }

    public var playableCount: Int { episodes.count(where: \.isPlayable) }
}

/// A show in the merged catalog with the availability of every episode.
///
/// A show is listed when any remote holds any episode of it, online or not.
public struct ShowEntry: Identifiable, Sendable, Equatable {
    public let show: MergedShow
    /// The seasons in order, specials first when there are any.
    public let seasons: [SeasonEntry]
    /// Episodes with no season or episode number, each on its own.
    public let unnumbered: [EpisodeEntry]

    public var id: ShowID { show.id }

    /// Every episode: the numbered ones in order, then the rest.
    public var episodes: [EpisodeEntry] {
        seasons.flatMap(\.episodes) + unnumbered
    }

    public var episodeCount: Int { show.episodeCount }

    public var playableCount: Int {
        seasons.reduce(unnumbered.count(where: \.isPlayable)) { $0 + $1.playableCount }
    }

    /// False when the show is to be shown greyed out: no episode of it has
    /// a copy online.
    public var isPlayable: Bool {
        seasons.contains(where: \.isPlayable) || unnumbered.contains(where: \.isPlayable)
    }

    /// When a remote holding any of the show last answered.
    public var lastSeen: Date? {
        episodes.compactMap(\.lastSeen).max()
    }

    public func season(_ number: Int) -> SeasonEntry? {
        seasons.first { $0.number == number }
    }

    public func episode(_ number: EpisodeNumber) -> EpisodeEntry? {
        season(number.season)?.episodes.first { $0.episode.number == number }
    }

    /// The episode with this history ID, under any of the show's IDs.
    public func episode(for id: MovieID) -> EpisodeEntry? {
        if let (show, number) = id.episode, self.show.allIDs.contains(show) { return episode(number) }
        return unnumbered.first { $0.id == id }
    }

    /// The episodes that count when working out what comes next: every
    /// numbered one outside the specials, in order.
    public var regularEpisodes: [EpisodeEntry] {
        seasons.filter { !$0.isSpecials }.flatMap(\.episodes)
    }

    /// The episode that follows `number`, for playing on when one ends. It
    /// is the next one any remote holds, so a gap is stepped over, and it
    /// may be on another remote or offline. Specials are skipped, and
    /// nothing follows a special. Nil after the last episode.
    public func episode(after number: EpisodeNumber) -> EpisodeEntry? {
        guard !number.isSpecial else { return nil }
        return regularEpisodes.first { ($0.episode.number ?? number) > number }
    }

    /// The episode to play on with when `number` ends: the first one after
    /// it with a copy online. `skipped` holds the episodes stepped over on
    /// the way because none of their remotes is online, in order; with no
    /// `next`, they are everything that follows and none can be played.
    /// Both are empty after the last episode and after a special.
    public func playableEpisode(after number: EpisodeNumber) -> (next: EpisodeEntry?, skipped: [EpisodeEntry]) {
        guard !number.isSpecial else { return (nil, []) }
        let following = regularEpisodes.filter { ($0.episode.number ?? number) > number }
        guard let index = following.firstIndex(where: \.isPlayable) else { return (nil, following) }
        return (following[index], Array(following[..<index]))
    }

    public init(show: MergedShow, health: HealthSnapshot, downloaded: Set<MovieID> = []) {
        self.show = show
        self.seasons = show.seasons.map { season in
            SeasonEntry(number: season.number, episodes: season.episodes.map { EpisodeEntry(episode: $0, health: health, downloaded: downloaded) })
        }
        self.unnumbered = show.unnumbered.map { EpisodeEntry(episode: $0, health: health, downloaded: downloaded) }
    }
}
