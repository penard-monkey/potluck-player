// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import Remotes

/// The episode of a show to play next, with where it can be played now.
///
/// It is worked out from the app's own watch history, never from a server's
/// idea of what is next, so it is the same whichever remotes are online and
/// may play from a different remote than the last episode did.
///
/// **The rule.** Take the episode the person watched, or stopped partway
/// through, most recently:
///
/// - stopped partway through: that episode is next, from where it stopped,
///   and that includes one watched before and being watched again;
/// - watched to the end: the episode after it is next, the first one any
///   remote holds, so a gap in the numbering is stepped over;
/// - nothing watched yet: the first episode.
///
/// "Most recently" is by time, not by number: after going back to an early
/// episode, what is next follows on from there.
///
/// Specials (season 0) and episodes with no number never count: they are
/// not looked at for what was watched last and are never what comes next.
/// After the last episode there is no next one.
///
/// The episode is given whether or not it can be played now: `episode`
/// carries its availability, and one with no copy online is still next.
public struct NextEpisode: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Nothing of the show has been watched: this is its first episode.
        case start
        /// The episode was stopped partway through.
        case resume
        /// The episode follows the one watched last.
        case next
    }

    public let showID: ShowID
    public let episode: EpisodeEntry
    public let kind: Kind
    /// Where to start playing from, in seconds: the place it was stopped
    /// at, or zero.
    public let position: TimeInterval
    /// When the show was last watched; nil when it never was.
    public let lastWatchedAt: Date?

    public var id: MovieID { episode.id }

    /// The episode to play next in `show`. `history` gives the entry for an
    /// episode, looked up under every ID the episode is known by.
    public static func find(in show: ShowEntry, history: (MergedEpisode) -> WatchEntry?) -> NextEpisode? {
        let regular = show.regularEpisodes
        var last: (episode: EpisodeEntry, entry: WatchEntry)?
        for episode in regular {
            guard let entry = history(episode.episode), entry.isPlayed || entry.position > 0 else { continue }
            // Episodes are in order, so of two watched at the same moment
            // (a season marked played at once) the later one stands.
            if let best = last, best.entry.updatedAt > entry.updatedAt { continue }
            last = (episode, entry)
        }

        guard let last else {
            return regular.first.map {
                NextEpisode(showID: show.id, episode: $0, kind: .start, position: 0, lastWatchedAt: nil)
            }
        }
        // A position means partway through, also in an episode that was
        // watched before: watching to the end puts it back to zero.
        if last.entry.position > 0 {
            return NextEpisode(
                showID: show.id, episode: last.episode, kind: .resume,
                position: last.entry.position, lastWatchedAt: last.entry.updatedAt
            )
        }
        guard let number = last.episode.episode.number, let next = show.episode(after: number) else { return nil }
        // The next one may have been started earlier and left.
        return NextEpisode(
            showID: show.id, episode: next, kind: .next,
            position: history(next.episode)?.position ?? 0, lastWatchedAt: last.entry.updatedAt
        )
    }
}

extension WatchHistoryStore {
    /// The episode of `show` to play next, from this history. Nil when the
    /// show has been watched to its last episode, or has only specials.
    public func nextEpisode(in show: ShowEntry) -> NextEpisode? {
        NextEpisode.find(in: show) { entry(for: $0) }
    }

    /// The next episode of every show the person has started, the show
    /// watched most recently first. Shows never watched are left out.
    public func nextEpisodes(in shows: [ShowEntry]) -> [NextEpisode] {
        shows
            .compactMap { nextEpisode(in: $0) }
            .filter { $0.kind != .start }
            .sorted {
                ($0.lastWatchedAt ?? .distantPast, $1.showID) > ($1.lastWatchedAt ?? .distantPast, $0.showID)
            }
    }
}
