// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging

/// Which episodes of a show to download in one go.
public enum EpisodeSelection: Sendable, Hashable {
    /// Every numbered episode of one season. Season 0 is the specials,
    /// which are only ever downloaded this way.
    case season(Int)
    /// Every numbered episode outside the specials.
    case all
    /// The episodes outside the specials not yet watched, from the next
    /// episode on.
    case unwatched

    /// The episodes it chooses, in season and episode order. Episodes with
    /// no number are never chosen. `isPlayed` and `next` come from the
    /// app's history: `next` is the next episode to watch, when there is
    /// one, and unwatched episodes before it are left out.
    public func episodes(in show: ShowEntry, isPlayed: (EpisodeEntry) -> Bool, next: EpisodeNumber?) -> [EpisodeEntry] {
        switch self {
        case let .season(number):
            return show.season(number)?.episodes ?? []
        case .all:
            return show.regularEpisodes
        case .unwatched:
            return show.regularEpisodes.filter { episode in
                guard !isPlayed(episode) else { return false }
                guard let next, let number = episode.episode.number else { return true }
                return number >= next
            }
        }
    }
}

/// The downloads a season or a whole show asks for, worked out before
/// anything is queued, so the person can be told how many and how much.
///
/// Each episode is its own download, in season and episode order. An
/// episode already downloaded or on its way is skipped, and so is one
/// whose file (holding several episodes) is already planned or there: a
/// file is downloaded once. Episodes with no copy online are planned all
/// the same, and wait in the queue until a server holding them answers.
public struct EpisodeBatch: Sendable {
    /// One episode to download, with what it is thought to weigh.
    public struct Planned: Sendable, Identifiable {
        public let episode: EpisodeEntry
        public let download: Download
        /// The nearest file's size, or for a smaller size the level's
        /// bitrate over the length; nil when neither is known.
        public let estimatedBytes: Int64?

        public var id: UUID { download.id }
    }

    public let show: ShowID
    public let quality: DownloadQuality
    public let planned: [Planned]
    /// Episodes chosen that need nothing: downloaded, on their way, or in
    /// a file holding several that is.
    public let alreadyThere: Int

    public var downloads: [Download] { planned.map(\.download) }

    /// The estimated size of everything planned, counting what is known.
    public var estimatedBytes: Int64 {
        planned.reduce(0) { $0 + ($1.estimatedBytes ?? 0) }
    }

    /// How many planned episodes have no size to go by.
    public var unknownSizes: Int { planned.count(where: { $0.estimatedBytes == nil }) }

    /// How many have no copy online now, and will wait for one.
    public var waitingCount: Int { planned.count(where: { $0.episode.nearestCopy == nil }) }

    /// Plans downloading `selection` of `show` at `quality`.
    ///
    /// `existing` is every download on the device. `detail` names an
    /// episode for the list ("S1 E3 · Name"); `isPlayed` and `next` are the
    /// app's history, for `.unwatched`.
    public init(
        _ selection: EpisodeSelection,
        of show: ShowEntry,
        at quality: DownloadQuality,
        existing: [Download],
        isPlayed: (EpisodeEntry) -> Bool = { _ in false },
        next: EpisodeNumber? = nil,
        detail: (EpisodeEntry) -> String? = { _ in nil },
        now: Date = .now
    ) {
        self.show = show.id
        self.quality = quality
        let chosen = selection.episodes(in: show, isPlayed: isPlayed, next: next)
        var covered = Set(existing.flatMap(\.historyIDs))
        var planned: [Planned] = []
        var alreadyThere = 0
        for (index, episode) in chosen.enumerated() {
            let ids = episode.episode.allIDs
            if ids.contains(where: covered.contains) {
                alreadyThere += 1
                continue
            }
            let copy = episode.nearestCopy ?? episode.episode.copies.first
            let source = copy.map(DownloadCopy.init)
            var download = Download(
                item: .episode(episode.id, show: show.id), title: show.show.title, detail: detail(episode),
                quality: quality, runtime: copy?.runtime ?? episode.episode.runtime,
                // A moment apart, so the list keeps their order.
                addedAt: now.addingTimeInterval(Double(index) / 1000)
            )
            // A file's other episodes come with it.
            if let source { download.cover(source) }
            covered.formUnion(download.historyIDs)
            covered.formUnion(ids)
            planned.append(Planned(episode: episode, download: download, estimatedBytes: Self.estimate(source, episode: episode, at: quality)))
        }
        self.planned = planned
        self.alreadyThere = alreadyThere
    }

    /// What one episode is thought to weigh at `quality`.
    static func estimate(_ copy: DownloadCopy?, episode: EpisodeEntry, at quality: DownloadQuality) -> Int64? {
        guard let copy else { return nil }
        let resolved = copy.resolved(quality)
        if let estimate = copy.estimate(at: resolved) { return estimate }
        // A file with no length of its own: the episode's.
        guard let conversion = resolved.conversion, let runtime = episode.episode.runtime else { return nil }
        return Int64(runtime * Double(conversion.bytesPerSecond))
    }
}

/// Where the downloads of a set of episodes (a season, a show, a playlist) or films (a
/// collection) stand, for the screens: "4 of 10 downloaded", downloading.
public struct EpisodeDownloadState: Sendable, Equatable {
    /// How many episodes, or films, the set has.
    public let episodes: Int
    /// How many are on the device.
    public let downloaded: Int
    /// How many have a download still to finish by itself: queued,
    /// downloading, or waiting for a server.
    public let active: Int
    /// How many have a download paused or failed.
    public let stopped: Int
    /// Every download that holds an episode of the set.
    public let downloadIDs: Set<UUID>
    /// Those not finished.
    public let unfinishedIDs: Set<UUID>
    /// How far the unfinished ones have come together, from 0 to 1, when
    /// any is under way.
    public let progress: Double?

    public init(of episodes: [EpisodeEntry], in downloads: [Download]) {
        self.init(ofTitles: episodes.map(\.episode.allIDs), in: downloads)
    }

    /// Where the downloads of a set of films (a collection) stand.
    public init(of films: [LibraryEntry], in downloads: [Download]) {
        self.init(ofTitles: films.map(\.movie.allIDs), in: downloads)
    }

    /// Each title by every ID it is known by.
    init(ofTitles episodes: [[MovieID]], in downloads: [Download]) {
        self.episodes = episodes.count
        var downloaded = 0, active = 0, stopped = 0
        var ids = Set<UUID>(), unfinished = Set<UUID>()
        var progressed: [Double] = []
        for episode in episodes {
            let holding = downloads.filter { $0.covers(episode) }
            ids.formUnion(holding.map(\.id))
            if holding.contains(where: \.isDone) {
                downloaded += 1
                continue
            }
            guard let download = holding.first else { continue }
            unfinished.insert(download.id)
            if download.state.isActive { active += 1 } else { stopped += 1 }
        }
        for download in downloads where unfinished.contains(download.id) {
            progressed.append(download.progress ?? 0)
        }
        self.downloaded = downloaded
        self.active = active
        self.stopped = stopped
        self.downloadIDs = ids
        self.unfinishedIDs = unfinished
        self.progress = active > 0 && !progressed.isEmpty ? progressed.reduce(0, +) / Double(progressed.count) : nil
    }

    /// True when none of the set is downloaded or on its way.
    public var isEmpty: Bool { downloadIDs.isEmpty }
    /// True when every episode is on the device.
    public var isComplete: Bool { episodes > 0 && downloaded == episodes }
}

/// The downloads list grouped for the screen: each film on its own, each
/// show's episodes under it by season, in episode order.
public enum DownloadGroup: Sendable, Identifiable {
    case film(Download)
    case show(ShowDownloads)

    public struct ShowDownloads: Sendable, Identifiable {
        public let show: ShowID
        /// The show's title as it was when downloaded.
        public let title: String
        public let seasons: [Season]

        public var id: String { show.rawValue }
        public var downloads: [Download] { seasons.flatMap(\.downloads) }
    }

    public struct Season: Sendable, Identifiable {
        /// Nil for episodes with no number.
        public let number: Int?
        public let downloads: [Download]

        public var id: Int { number ?? -1 }
    }

    public var id: String {
        switch self {
        case let .film(download): download.id.uuidString
        case let .show(show): show.id
        }
    }

    /// The newest download in it, for ordering.
    var latest: Date {
        switch self {
        case let .film(download): download.addedAt
        case let .show(show): show.downloads.map(\.addedAt).max() ?? .distantPast
        }
    }

    /// Groups `downloads`: the group with the newest download first; within
    /// a show, seasons in order (specials first, episodes with no number
    /// last) and episodes in order.
    public static func grouped(_ downloads: [Download]) -> [DownloadGroup] {
        var groups: [DownloadGroup] = []
        var shows: [ShowID: [Download]] = [:]
        var showOrder: [ShowID] = []
        for download in downloads {
            switch download.item {
            case .film:
                groups.append(.film(download))
            case let .episode(_, show):
                if shows[show] == nil { showOrder.append(show) }
                shows[show, default: []].append(download)
            }
        }
        for show in showOrder {
            let episodes = shows[show] ?? []
            let bySeason = Dictionary(grouping: episodes) { $0.item.historyID.episode?.number.season }
            let seasons = bySeason.keys.sorted { ($0 ?? Int.max) < ($1 ?? Int.max) }.map { number in
                Season(number: number, downloads: (bySeason[number] ?? []).sorted(by: Self.episodeOrder))
            }
            let title = episodes.max(by: { $0.addedAt < $1.addedAt })?.title ?? ""
            groups.append(.show(ShowDownloads(show: show, title: title, seasons: seasons)))
        }
        return groups.sorted { $0.latest > $1.latest }
    }

    private static func episodeOrder(_ a: Download, _ b: Download) -> Bool {
        switch (a.item.historyID.episode?.number, b.item.historyID.episode?.number) {
        case let (x?, y?): x < y
        case (_?, nil): true
        case (nil, _?): false
        case (nil, nil): a.addedAt < b.addedAt
        }
    }
}
