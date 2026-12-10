// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging

extension LibraryIndex {
    /// Films and shows like the one given, for "More Like This".
    ///
    /// A simple score, compared in this order, the larger first:
    ///
    /// 1. **Shared genres**, compared through `MatchName`.
    /// 2. **Shared people and collections**: one for each person credited in
    ///    both (by name and kind; for actors only the first ten billed of
    ///    each title count), and one more for each collection both are in.
    /// 3. **The same kind** (a film for a film, a show for a show).
    /// 4. **The audience score**, then the sort title.
    ///
    /// A title sharing nothing at all, and the title itself (under any of
    /// its IDs), are left out.
    public func related(to item: LibraryItem.ID, limit: Int = 20) -> [LibraryItem] {
        let memberships = Related.Memberships(self)
        guard let source = Related.Profile(item, in: self, memberships: memberships) else { return [] }
        let candidates = movies.map(LibraryItem.movie) + shows.map(LibraryItem.show)
        let scored: [(item: LibraryItem, score: Related.Score)] = candidates.compactMap { candidate in
            guard !source.isSame(as: candidate) else { return nil }
            let profile = Related.Profile(candidate, memberships: memberships)
            let score = source.score(against: profile)
            guard score.genres + score.links > 0 else { return nil }
            return (candidate, score)
        }
        return scored
            .sorted { $0.score > $1.score }
            .prefix(limit)
            .map(\.item)
    }
}

enum Related {
    /// The collections each film and show is in, worked out once.
    struct Memberships {
        var movies: [MovieID: [CollectionID]] = [:]
        var shows: [ShowID: [CollectionID]] = [:]

        init(_ index: LibraryIndex) {
            for entry in index.collections {
                for id in entry.collection.movieIDs { movies[id, default: []].append(entry.id) }
                for id in entry.collection.showIDs { shows[id, default: []].append(entry.id) }
            }
        }
    }

    /// What a title is compared by.
    struct Profile {
        let isMovie: Bool
        let movieIDs: Set<MovieID>
        let showIDs: Set<ShowID>
        let genres: Set<MatchName>
        let people: Set<MergedPerson.ID>
        let collections: Set<CollectionID>
        let rating: Double
        let sortTitle: String

        init?(_ id: LibraryItem.ID, in index: LibraryIndex, memberships: Memberships) {
            switch id {
            case let .movie(movieID):
                guard let entry = index.movies.first(where: { $0.movie.allIDs.contains(movieID) }) else { return nil }
                self.init(.movie(entry), memberships: memberships)
            case let .show(showID):
                guard let entry = index.shows.first(where: { $0.show.allIDs.contains(showID) }) else { return nil }
                self.init(.show(entry), memberships: memberships)
            }
        }

        init(_ item: LibraryItem, memberships: Memberships) {
            let metadata: MergedMetadata
            switch item {
            case let .movie(entry):
                isMovie = true
                movieIDs = Set(entry.movie.allIDs)
                showIDs = []
                metadata = entry.movie.metadata
                sortTitle = entry.movie.sortTitle
            case let .show(entry):
                isMovie = false
                movieIDs = []
                showIDs = Set(entry.show.allIDs)
                metadata = entry.show.metadata
                sortTitle = entry.show.sortTitle
            }
            genres = Set(metadata.genres.map { MatchName($0) })
            let actors = metadata.people.filter { $0.kind == .actor }.prefix(10)
            let others = metadata.people.filter { $0.kind != .actor && $0.kind != .guestStar }
            people = Set((Array(actors) + others).map(\.id))
            collections = Set(movieIDs.flatMap { memberships.movies[$0] ?? [] }
                + showIDs.flatMap { memberships.shows[$0] ?? [] })
            rating = metadata.communityRating ?? 0
        }

        func isSame(as item: LibraryItem) -> Bool {
            switch item {
            case let .movie(entry): !movieIDs.isDisjoint(with: entry.movie.allIDs)
            case let .show(entry): !showIDs.isDisjoint(with: entry.show.allIDs)
            }
        }

        func score(against other: Profile) -> Score {
            Score(
                genres: genres.intersection(other.genres).count,
                links: people.intersection(other.people).count + collections.intersection(other.collections).count,
                sameKind: isMovie == other.isMovie,
                rating: other.rating,
                sortTitle: other.sortTitle
            )
        }
    }

    struct Score: Comparable {
        let genres: Int
        let links: Int
        let sameKind: Bool
        let rating: Double
        let sortTitle: String

        /// "Greater" is more alike; on everything else equal, A comes
        /// before Z.
        static func < (lhs: Score, rhs: Score) -> Bool {
            if lhs.genres != rhs.genres { return lhs.genres < rhs.genres }
            if lhs.links != rhs.links { return lhs.links < rhs.links }
            if lhs.sameKind != rhs.sameKind { return !lhs.sameKind }
            if lhs.rating != rhs.rating { return lhs.rating < rhs.rating }
            return lhs.sortTitle.localizedStandardCompare(rhs.sortTitle) == .orderedDescending
        }
    }
}
