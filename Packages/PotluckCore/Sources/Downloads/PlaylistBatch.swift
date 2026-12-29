// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import WatchHistory

/// The downloads a playlist asks for: every film and episode it plays, in
/// its order (`PlaybackQueue`), each once. What is already downloaded or on
/// its way is skipped, a file holding several episodes is downloaded once,
/// and one with no copy online is planned all the same and waits.
public struct PlaylistBatch: DownloadBatch {
    public let quality: DownloadQuality
    public let scope: DownloadScope
    public let downloads: [Download]
    public let alreadyThere: Int
    public let estimatedBytes: Int64
    public let unknownSizes: Int
    public let waitingCount: Int

    /// `existing` is every download on the device; `scope` says whether a
    /// title there at another size or with other sound is asked for too.
    /// `detail` names an episode for the list ("S1 E3 · Name").
    public init(
        _ entries: [PlaylistEntry], at quality: DownloadQuality, sound: DownloadSound = .myLanguages, existing: [Download],
        scope: DownloadScope = .missing, detail: (EpisodeEntry) -> String? = { _ in nil }, now: Date = .now
    ) {
        self.quality = quality
        self.scope = scope
        var there = DownloadsThere(existing, scope: scope, sound: sound)
        var downloads: [Download] = []
        var alreadyThere = 0, unknown = 0, waiting = 0
        var bytes: Int64 = 0
        for (index, entry) in entries.enumerated() {
            let ids = entry.allIDs
            // A moment apart, so the list keeps their order.
            let addedAt = now.addingTimeInterval(Double(index) / 1000)
            let source: DownloadCopy?
            var download: Download
            let isWaiting: Bool
            let estimate: Int64?
            switch entry {
            case let .film(film):
                let copy = film.nearestCopy ?? film.movie.copies.first
                source = copy.map(DownloadCopy.init)
                download = Download(
                    item: .film(film.id).joining(existing, ids: ids), title: film.movie.title, quality: quality, sound: sound,
                    runtime: copy?.runtime ?? film.movie.runtime, addedAt: addedAt
                )
                estimate = source.flatMap { $0.estimate(at: $0.resolved(quality)) }
                isWaiting = film.nearestCopy == nil
            case let .episode(episode, show):
                let copy = episode.nearestCopy ?? episode.episode.copies.first
                source = copy.map(DownloadCopy.init)
                download = Download(
                    item: .episode(episode.id, show: show.id).joining(existing, ids: ids), title: show.show.title, detail: detail(episode),
                    quality: quality, sound: sound, runtime: copy?.runtime ?? episode.episode.runtime, addedAt: addedAt
                )
                estimate = EpisodeBatch.estimate(source, episode: episode, at: quality)
                isWaiting = episode.nearestCopy == nil
            }
            if there.has(ids, at: source?.resolved(quality) ?? quality, asked: quality) {
                alreadyThere += 1
                continue
            }
            // A file's other episodes come with it.
            if let source { download.expect(source) }
            there.plan(download, ids)
            downloads.append(download)
            if isWaiting { waiting += 1 }
            if let estimate { bytes += estimate } else { unknown += 1 }
        }
        self.downloads = downloads
        self.alreadyThere = alreadyThere
        estimatedBytes = bytes
        unknownSizes = unknown
        waitingCount = waiting
    }
}

/// What a playlist asks for at two sizes, worked out together: every title at
/// the lighter, then every title at the other. A batch of one is that one.
public struct PlaylistSizesBatch: DownloadBatch {
    /// One for each size, the lighter first.
    public let parts: [PlaylistBatch]
    public let scope: DownloadScope

    public var quality: DownloadQuality { parts[0].quality }
    public var downloads: [Download] { parts.flatMap(\.downloads) }
    /// The titles that need nothing at any of the sizes.
    public let alreadyThere: Int
    public let titleCount: Int
    public var estimatedBytes: Int64 { parts.reduce(0) { $0 + $1.estimatedBytes } }
    public var unknownSizes: Int { parts.reduce(0) { $0 + $1.unknownSizes } }
    /// How many titles wait, not how many files.
    public var waitingCount: Int { parts.map(\.waitingCount).max() ?? 0 }

    /// `qualities`: at least one. `besides`: those the playlist is kept at
    /// already, which are not asked for again but count: what does for a size
    /// is then worked out as for two.
    public init(
        _ entries: [PlaylistEntry], at qualities: [DownloadQuality], besides kept: [DownloadQuality] = [],
        sound: DownloadSound = .myLanguages, existing: [Download], scope: DownloadScope = .missing,
        detail: (EpisodeEntry) -> String? = { _ in nil }, now: Date = .now
    ) {
        let isPair = Set(qualities + kept).count > 1
        var there = existing
        var parts: [PlaylistBatch] = []
        for (index, quality) in DownloadQuality.lighterFirst(qualities).enumerated() {
            let part = PlaylistBatch(
                entries, at: quality, sound: sound, existing: there, scope: scope == .everyTitle ? .everyTitle : isPair ? .missingSize : .missing,
                // After every title at the size before it.
                detail: detail, now: now.addingTimeInterval(Double(index * entries.count) / 1000)
            )
            there += part.downloads
            parts.append(part)
        }
        self.parts = parts
        self.scope = scope
        let asked = Set(parts.flatMap { $0.downloads.flatMap(\.historyIDs) })
        let complete = entries.count { !$0.allIDs.contains(where: asked.contains) }
        alreadyThere = parts.count == 1 ? parts[0].alreadyThere : complete
        titleCount = parts.count == 1 ? parts[0].count : entries.count - complete
    }
}

extension EpisodeDownloadState {
    /// Where the downloads of what a playlist plays stand. Kept at two
    /// `sizes`, a title is downloaded once it is here at both.
    public init(of entries: [PlaylistEntry], keeping sizes: [DownloadQuality] = [], in downloads: [Download]) {
        self.init(ofTitles: entries.map(\.allIDs), keeping: sizes.count > 1 ? sizes : [], in: downloads)
    }
}
