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
    public let scope: DownloadScope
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
    /// `existing` is every download on the device, and `scope` says whether
    /// an episode there at another size or with other sound is asked for
    /// too. `detail` names an episode for the list ("S1 E3 · Name");
    /// `isPlayed` and `next` are the app's history, for `.unwatched`.
    public init(
        _ selection: EpisodeSelection,
        of show: ShowEntry,
        at quality: DownloadQuality,
        sound: DownloadSound = .myLanguages,
        existing: [Download],
        scope: DownloadScope = .missing,
        isPlayed: (EpisodeEntry) -> Bool = { _ in false },
        next: EpisodeNumber? = nil,
        detail: (EpisodeEntry) -> String? = { _ in nil },
        now: Date = .now
    ) {
        self.show = show.id
        self.quality = quality
        self.scope = scope
        let chosen = selection.episodes(in: show, isPlayed: isPlayed, next: next)
        var there = DownloadsThere(existing, scope: scope, sound: sound)
        var planned: [Planned] = []
        var alreadyThere = 0
        for (index, episode) in chosen.enumerated() {
            let ids = episode.episode.allIDs
            let copy = episode.nearestCopy ?? episode.episode.copies.first
            let source = copy.map(DownloadCopy.init)
            if there.has(ids, at: source?.resolved(quality) ?? quality, asked: quality) {
                alreadyThere += 1
                continue
            }
            var download = Download(
                item: .episode(episode.id, show: show.id).joining(existing, ids: ids), title: show.show.title, detail: detail(episode),
                quality: quality, sound: sound, runtime: copy?.runtime ?? episode.episode.runtime,
                // A moment apart, so the list keeps their order.
                addedAt: now.addingTimeInterval(Double(index) / 1000)
            )
            // A file's other episodes come with it.
            if let source { download.expect(source) }
            there.plan(download, ids)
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
    /// Those not finished, further versions of a title already here included.
    public let unfinishedIDs: Set<UUID>
    /// Which sizes are on the device, the best first, and how many of the
    /// set each has: "1080p: 4, 480p: 10".
    public let versions: [VersionCount]
    /// For a set kept at two sizes: how many of it have each, the lighter
    /// first, by what does for the size (`Download.meets`). Else empty.
    public let kept: [VersionCount]
    /// How far the unfinished ones have come together, from 0 to 1, when
    /// any is under way.
    public let progress: Double?

    /// How many of the set are on the device at one size.
    public struct VersionCount: Sendable, Equatable {
        public let quality: DownloadQuality
        public let titles: Int
    }

    public init(of episodes: [EpisodeEntry], in downloads: [Download]) {
        self.init(ofTitles: episodes.map(\.episode.allIDs), in: downloads)
    }

    /// Where the downloads of a set of films (a collection) stand.
    public init(of films: [LibraryEntry], in downloads: [Download]) {
        self.init(ofTitles: films.map(\.movie.allIDs), in: downloads)
    }

    /// Each title by every ID it is known by. `kept`: the sizes a title must
    /// be here at to count; none for any version.
    init(ofTitles episodes: [[MovieID]], keeping kept: [DownloadQuality] = [], in downloads: [Download]) {
        self.episodes = episodes.count
        var downloaded = 0, active = 0, stopped = 0
        var ids = Set<UUID>(), unfinished = Set<UUID>()
        // Of titles with nothing on the device yet, which is what the count
        // and the progress are about.
        var coming = Set<UUID>()
        var sizes: [DownloadQuality: Int] = [:]
        var keptCounts: [DownloadQuality: Int] = [:]
        for episode in episodes {
            let holding = downloads.filter { $0.covers(episode) }
            let waited = holding.filter { !$0.isDone }
            ids.formUnion(holding.map(\.id))
            unfinished.formUnion(waited.map(\.id))
            let done = holding.filter(\.isDone)
            let met = kept.filter { quality in done.contains { $0.meets(quality) } }
            for quality in met { keptCounts[quality, default: 0] += 1 }
            for quality in Set(done.map(\.effectiveQuality)) { sizes[quality, default: 0] += 1 }
            if kept.isEmpty ? !done.isEmpty : met.count == kept.count {
                downloaded += 1
            } else if !waited.isEmpty {
                coming.formUnion(waited.map(\.id))
                if waited.contains(where: \.state.isActive) { active += 1 } else { stopped += 1 }
            }
        }
        let progressed = downloads.filter { coming.contains($0.id) }.map { $0.progress ?? 0 }
        versions = DownloadQuality.bestFirst.compactMap { quality in sizes[quality].map { VersionCount(quality: quality, titles: $0) } }
        self.kept = DownloadQuality.lighterFirst(kept).map { VersionCount(quality: $0, titles: keptCounts[$0] ?? 0) }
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
