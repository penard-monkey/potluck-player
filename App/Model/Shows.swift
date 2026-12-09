// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import HealthChecks
import Merging
import Remotes
import WatchHistory

/// Something to carry on with: a film stopped partway through, or the next
/// episode of a show the person has started.
enum ContinueItem: Identifiable, Equatable {
    case film(LibraryEntry, WatchEntry)
    case episode(NextEpisode, of: ShowEntry)

    var id: String {
        switch self {
        case let .film(entry, _): "film:\(entry.id)"
        case let .episode(next, _): "show:\(next.showID)"
        }
    }

    /// When it was last watched.
    var date: Date {
        switch self {
        case let .film(_, watch): watch.updatedAt
        case let .episode(next, _): next.lastWatchedAt ?? .distantPast
        }
    }
}

/// What follows an episode that has just ended.
struct EpisodeFollowUp: Equatable {
    /// The episode to play: the first one after it with a copy online.
    var next: EpisodeEntry?
    /// Episodes stepped over on the way, because no server holding them is
    /// online.
    var skipped: [EpisodeEntry] = []
}

extension AppModel {
    // MARK: Looking up

    /// The show as it is now, under any of its IDs.
    func showEntry(for id: ShowID) -> ShowEntry? {
        showEntries.first { $0.show.allIDs.contains(id) }
    }

    func watchEntry(for episode: MergedEpisode) -> WatchEntry? {
        watchEntry(for: episode.allIDs)
    }

    /// Where playing an episode would carry on from, in seconds.
    func resumePosition(for episode: MergedEpisode) -> TimeInterval {
        guard let entry = watchEntry(for: episode), !entry.isPlayed else { return 0 }
        return entry.position
    }

    /// The episode to play next in a show, from the app's own history.
    func nextEpisode(in show: ShowEntry) -> NextEpisode? {
        NextEpisode.find(in: show) { self.watchEntry(for: $0) }
    }

    /// True when every episode outside the specials has been watched.
    func isWatched(_ show: ShowEntry) -> Bool {
        let regular = show.regularEpisodes
        return !regular.isEmpty && regular.allSatisfy { watchEntry(for: $0.episode)?.isPlayed == true }
    }

    // MARK: Marking

    func setPlayed(_ isPlayed: Bool, for episodes: [EpisodeEntry]) {
        let ids = episodes.map(\.id)
        Task {
            await history.setPlayed(isPlayed, for: ids)
            await syncHistory()
        }
    }

    // MARK: Continue watching

    /// Works the row out again. Called when the catalog or the history
    /// changes, so screens read a saved list.
    func refreshContinueWatching() {
        let films: [ContinueItem] = entries.compactMap { entry in
            guard let watch = watchEntry(for: entry.movie), !watch.isPlayed, watch.position > 0 else { return nil }
            return .film(entry, watch)
        }
        let episodes: [ContinueItem] = showEntries.compactMap { show in
            guard let next = nextEpisode(in: show), next.kind != .start else { return nil }
            return .episode(next, of: show)
        }
        let items = (films + episodes).sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        let limited = Array(items.prefix(24))
        if limited != continueWatching { continueWatching = limited }
    }

    // MARK: Playing on

    /// What to play when the episode `number` of a show ends: the next
    /// episode with a copy online. Specials are never next, and nothing
    /// follows a special.
    func followUp(to number: EpisodeNumber, in showID: ShowID) -> EpisodeFollowUp {
        guard let show = showEntry(for: showID) else { return EpisodeFollowUp() }
        let (next, skipped) = show.playableEpisode(after: number)
        return EpisodeFollowUp(next: next, skipped: skipped)
    }
}
