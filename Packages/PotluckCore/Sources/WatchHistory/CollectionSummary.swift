// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging

/// Where the person is in a collection's films: how many they have watched,
/// how long they all are, and the one to play next. Worked out from the
/// app's own watch history, as a show's `NextEpisode` is, never from a
/// server's idea of it. A collection's shows are not counted.
public struct CollectionSummary: Sendable, Equatable {
    /// The film to play next.
    ///
    /// **The rule.** A film stopped partway through is next, from where it
    /// stopped; of several, the one stopped most recently. That includes a
    /// film watched before and being watched again, as for episodes. Else
    /// the first film, in the collection's order, not watched. Once every
    /// film has been watched and none is partway, the first one, to start
    /// over.
    ///
    /// The film is given whether or not it can be played now.
    public struct Next: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// It was stopped partway through.
            case resume
            /// It has not been watched.
            case play
            /// Every film has been watched to its end: this is the first.
            case again
        }

        public let film: LibraryEntry
        /// Its place in the collection, from 1.
        public let number: Int
        public let kind: Kind
        /// Where to start playing from, in seconds.
        public let position: TimeInterval
    }

    public let filmCount: Int
    public let watchedCount: Int
    /// How many films can be played now.
    public let playableCount: Int
    /// Every film's length together, counting those whose length is known.
    public let totalRuntime: TimeInterval
    /// How many films no server gives a length for.
    public let unknownRuntimes: Int
    /// Nil when the collection has no film.
    public let next: Next?

    public var isWatched: Bool { filmCount > 0 && watchedCount == filmCount }

    /// `history` gives the entry for a film, looked up under every ID the
    /// film is known by.
    public init(of films: [LibraryEntry], history: (MergedMovie) -> WatchEntry?) {
        var watched = 0, playable = 0, unknown = 0
        var runtime: TimeInterval = 0
        var partway: (index: Int, entry: WatchEntry)?
        var firstUnwatched: Int?
        for (index, film) in films.enumerated() {
            if film.isPlayable { playable += 1 }
            if let length = film.movie.runtime, length > 0 { runtime += length } else { unknown += 1 }
            let entry = history(film.movie)
            if entry?.isPlayed == true {
                watched += 1
            } else if firstUnwatched == nil {
                firstUnwatched = index
            }
            // A position means partway through, also in a film watched
            // before: watching to the end puts it back to zero.
            if let entry, entry.position > 0, partway.map({ $0.entry.updatedAt < entry.updatedAt }) ?? true {
                partway = (index, entry)
            }
        }
        filmCount = films.count
        watchedCount = watched
        playableCount = playable
        totalRuntime = runtime
        unknownRuntimes = unknown
        if let partway {
            next = Next(film: films[partway.index], number: partway.index + 1, kind: .resume, position: partway.entry.position)
        } else if let index = firstUnwatched {
            next = Next(film: films[index], number: index + 1, kind: .play, position: 0)
        } else {
            next = films.first.map { Next(film: $0, number: 1, kind: .again, position: 0) }
        }
    }
}

extension WatchHistoryStore {
    /// Where the person is in a collection's films, from this history.
    public func summary(of collection: LibraryIndex.Collection) -> CollectionSummary {
        CollectionSummary(of: collection.movies) { entry(for: $0) }
    }
}
