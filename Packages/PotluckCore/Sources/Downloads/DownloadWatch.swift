// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import WatchHistory

extension Download {
    /// The names history may be kept under for the film or for each episode
    /// the file holds, the one to write under first in each: every ID of the
    /// title when the catalog has it, else the one it was downloaded under,
    /// so what was watched is known with the title gone from the library.
    public func watchIDs(film: MergedMovie? = nil, show: MergedShow? = nil) -> [[MovieID]] {
        switch item {
        case let .film(id):
            [film?.allIDs ?? [id]]
        case .episode:
            historyIDs.map { show?.episode(for: $0)?.allIDs ?? [$0] }
        }
    }
}

/// How far a download has been watched, from the app's history.
public struct DownloadWatch: Sendable, Equatable {
    /// True when the film, or every episode the file holds, is watched.
    public let isPlayed: Bool
    /// Where it was stopped partway through, in seconds; zero otherwise.
    public let position: TimeInterval
    /// The same from 0 to 1, when the length is known; nil unless it was
    /// stopped partway through.
    public let progress: Double?

    /// `entries` has one for the film, or one for each episode the file
    /// holds (nil for one never watched), the download's own first. The
    /// position is kept under the episode the file was opened from, so the
    /// first one stopped partway through is what shows.
    public init(_ entries: [WatchEntry?], runtime: TimeInterval?) {
        isPlayed = !entries.isEmpty && entries.allSatisfy { $0?.isPlayed == true }
        let stopped = entries.lazy.compactMap(\.self).first { !$0.isPlayed && $0.position > 0 }
        position = stopped?.position ?? 0
        if let stopped, let length = stopped.duration ?? runtime, length > 0 {
            progress = min(1, stopped.position / length)
        } else {
            progress = nil
        }
    }
}

/// How many of a season's or a show's downloaded episodes are watched.
public struct DownloadWatchCount: Sendable, Equatable {
    /// The episodes on the device: each episode of a file holding several,
    /// and none still on its way.
    public let downloaded: Int
    public let watched: Int

    /// `ids` gives a download's `watchIDs`, `isPlayed` whether the episode
    /// known by any of these IDs is watched.
    public init(of downloads: [Download], ids: (Download) -> [[MovieID]], isPlayed: ([MovieID]) -> Bool) {
        var seen = Set<MovieID>()
        var watched = 0
        for episode in downloads.filter(\.isDone).flatMap(ids) {
            guard let id = episode.first, seen.insert(id).inserted else { continue }
            if isPlayed(episode) { watched += 1 }
        }
        downloaded = seen.count
        self.watched = watched
    }
}
