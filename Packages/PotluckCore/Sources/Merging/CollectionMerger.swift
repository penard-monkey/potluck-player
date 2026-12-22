// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes

/// Identifies a collection across remotes: `tmdb:<id>` for one TMDB knows,
/// else `name:<name>` with the name as `MatchName` sets it.
public struct CollectionID: RawRepresentable, Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static func tmdb(_ id: String) -> CollectionID {
        CollectionID(rawValue: "tmdb:\(id)")
    }

    public static func name(_ name: String) -> CollectionID {
        CollectionID(rawValue: "name:\(MatchName(name).rawValue)")
    }

    public var description: String { rawValue }

    public static func < (lhs: CollectionID, rhs: CollectionID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A collection in the merged catalog, with its members as merged titles.
public struct MergedCollection: Identifiable, Sendable, Hashable {
    public let id: CollectionID
    /// The first copy's name. Nil for a collection no server has made, known
    /// only because films carry its TMDB ID.
    public let name: String?
    public let sortName: String
    public let tmdbID: String?
    /// The collection on each remote that has made it, in a stable order.
    /// Empty for a collection known only from its films.
    public let copies: [CollectionCopy]
    /// The films in it, by release date (else year), then title.
    public let movieIDs: [MovieID]
    /// The shows in it, by title.
    public let showIDs: [ShowID]

    public init(
        id: CollectionID,
        name: String?,
        sortName: String,
        tmdbID: String?,
        copies: [CollectionCopy],
        movieIDs: [MovieID],
        showIDs: [ShowID]
    ) {
        self.id = id
        self.name = name
        self.sortName = sortName
        self.tmdbID = tmdbID
        self.copies = copies
        self.movieIDs = movieIDs
        self.showIDs = showIDs
    }

    public var count: Int { movieIDs.count + showIDs.count }

    /// What it is about, from the first server that says.
    public var overview: String? { copies.lazy.compactMap(\.overview).first }
}

/// Merges the remotes' collections.
///
/// **Matching.** Collections with a TMDB ID match on it. One with none
/// matches by name: it joins the collection with a TMDB ID of the same name
/// when there is exactly one, else other collections of that name with no
/// TMDB ID.
///
/// **Members** are merged titles: a film or show is in the collection when
/// any copy of it is in any remote's copy of the collection. A film whose
/// copy carries the collection's TMDB ID (`TmdbCollection`) is in it too,
/// so a film on a server that made no collection still shows up there.
///
/// **Collections no server made.** Films that share a `TmdbCollection` ID
/// that no server's collection has make a collection of their own, with no
/// name, when there are at least two of them. A single film is not listed:
/// most films in a TMDB collection have no siblings in the library.
public enum CollectionMerger {
    /// The fewest films that make a collection no server has made.
    public static let unnamedMinimum = 2

    public static func merge(
        _ catalogs: [RemoteCatalog],
        movies: [MergedMovie],
        shows: [MergedShow]
    ) -> [MergedCollection] {
        let copies = catalogs.flatMap(\.collections)
            .sorted { ($0.remoteID, $0.itemID) < ($1.remoteID, $1.itemID) }

        // Group: by TMDB ID, then nameless-ID copies by name.
        var groups: [CollectionID: [CollectionCopy]] = [:]
        var tmdbByName: [MatchName: Set<CollectionID>] = [:]
        for copy in copies {
            guard let tmdb = cleaned(copy.tmdbID) else { continue }
            groups[.tmdb(tmdb), default: []].append(copy)
            tmdbByName[MatchName(copy.name), default: []].insert(.tmdb(tmdb))
        }
        for copy in copies where cleaned(copy.tmdbID) == nil {
            let matches = tmdbByName[MatchName(copy.name)] ?? []
            let id = matches.count == 1 ? matches.first! : .name(copy.name)
            groups[id, default: []].append(copy)
        }

        // Members, from each remote's own item IDs.
        var movieByCopy: [CopyID: MergedMovie] = [:]
        for movie in movies { for copy in movie.copies { movieByCopy[copy.id] = movie } }
        var showByCopy: [CopyID: MergedShow] = [:]
        for show in shows { for copy in show.copies { showByCopy[copy.id] = show } }
        var moviesByTMDBCollection: [String: [MergedMovie]] = [:]
        for movie in movies { for id in movie.tmdbCollectionIDs { moviesByTMDBCollection[id, default: []].append(movie) } }

        var result: [MergedCollection] = groups.map { id, copies in
            let tmdb = copies.lazy.compactMap { cleaned($0.tmdbID) }.first
            var members: [MergedMovie] = []
            var series: [MergedShow] = []
            for copy in copies {
                for item in copy.memberItemIDs {
                    let copyID = CopyID(remoteID: copy.remoteID, itemID: item)
                    if let movie = movieByCopy[copyID] { members.append(movie) }
                    if let show = showByCopy[copyID] { series.append(show) }
                }
            }
            if let tmdb { members += moviesByTMDBCollection[tmdb] ?? [] }
            return MergedCollection(
                id: id,
                name: copies[0].name,
                sortName: copies[0].sortName,
                tmdbID: tmdb,
                copies: copies,
                movieIDs: ordered(members),
                showIDs: ordered(series)
            )
        }

        // Collections only films know of.
        for (tmdb, members) in moviesByTMDBCollection where groups[.tmdb(tmdb)] == nil {
            let ids = ordered(members)
            guard ids.count >= unnamedMinimum else { continue }
            result.append(MergedCollection(
                id: .tmdb(tmdb), name: nil, sortName: "", tmdbID: tmdb, copies: [], movieIDs: ids, showIDs: []
            ))
        }

        // Named ones by name; the nameless ones last.
        return result.sorted { ($0.name == nil ? 1 : 0, $0.sortName, $0.id) < ($1.name == nil ? 1 : 0, $1.sortName, $1.id) }
    }

    private static func ordered(_ movies: [MergedMovie]) -> [MovieID] {
        var seen: Set<MovieID> = []
        return movies
            .filter { seen.insert($0.id).inserted }
            .sorted {
                let a = $0.metadata.releaseDate ?? $0.year.flatMap(Self.startOfYear) ?? .distantFuture
                let b = $1.metadata.releaseDate ?? $1.year.flatMap(Self.startOfYear) ?? .distantFuture
                return (a, $0.sortTitle, $0.id) < (b, $1.sortTitle, $1.id)
            }
            .map(\.id)
    }

    private static func ordered(_ shows: [MergedShow]) -> [ShowID] {
        var seen: Set<ShowID> = []
        return shows
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.sortTitle, $0.id) < ($1.sortTitle, $1.id) }
            .map(\.id)
    }

    private static func startOfYear(_ year: Int) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: 1, day: 1))
    }

    private static func cleaned(_ id: String?) -> String? {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        return id
    }
}
