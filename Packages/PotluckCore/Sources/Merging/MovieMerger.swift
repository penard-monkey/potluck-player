// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes

/// Merges the remotes' catalogs into one list of films.
///
/// **Matching.** Two copies are the same film when they share a TMDB ID or
/// an IMDb ID. One shared ID is enough, so a copy that only has a TMDB ID
/// still joins one that has both. Matching carries through a chain: when A
/// and B share a TMDB ID and B and C share an IMDb ID, all three are one
/// film.
///
/// **Films with no TMDB or IMDb ID** are never merged with anything, not
/// even with a copy of the same title and year on another remote. Each such
/// copy is its own entry, identified by its remote and item. Titles are not
/// used for matching because a wrong match would play the wrong film and mix
/// two films' watch history, and a missing match only shows the film twice.
/// The cure is on the server: identify the film there, and it merges at the
/// next refresh.
public enum MovieMerger {
    public static func merge(_ catalogs: [RemoteCatalog]) -> [MergedMovie] {
        let copies = catalogs
            .flatMap(\.movies)
            .sorted { ($0.remoteID, $0.itemID) < ($1.remoteID, $1.itemID) }

        // Group copies that share an ID. `group[i]` points towards the first
        // copy of the group that copy `i` belongs to.
        var group = Array(copies.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while group[index] != index { index = group[index] }
            return index
        }
        var firstCopy: [MovieID: Int] = [:]
        for (index, copy) in copies.enumerated() {
            for id in sharedIDs(of: copy) {
                if let other = firstCopy[id] {
                    let (a, b) = (root(other), root(index))
                    group[max(a, b)] = min(a, b)
                } else {
                    firstCopy[id] = index
                }
            }
        }

        let grouped = Dictionary(grouping: copies.indices, by: root)
        return grouped.values
            .map { movie(from: $0.sorted().map { copies[$0] }) }
            .sorted { ($0.sortTitle, $0.year ?? 0, $0.id) < ($1.sortTitle, $1.year ?? 0, $1.id) }
    }

    /// The IDs a copy can be matched on.
    static func sharedIDs(of copy: MovieCopy) -> [MovieID] {
        sharedIDs(tmdbID: copy.tmdbID, imdbID: copy.imdbID)
    }

    /// The IDs a film with these TMDB and IMDb IDs is matched on, the TMDB
    /// one first. Empty when it has neither.
    public static func sharedIDs(tmdbID: String?, imdbID: String?) -> [MovieID] {
        var ids: [MovieID] = []
        if let tmdb = cleaned(tmdbID) { ids.append(.tmdb(tmdb)) }
        if let imdb = cleaned(imdbID) { ids.append(.imdb(imdb)) }
        return ids
    }

    private static func cleaned(_ id: String?) -> String? {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        return id
    }

    private static func movie(from copies: [MovieCopy]) -> MergedMovie {
        let shared = Set(copies.flatMap(sharedIDs))
        let tmdb = shared.filter { $0.rawValue.hasPrefix("tmdb:") }.sorted()
        let imdb = shared.filter { $0.rawValue.hasPrefix("imdb:") }.sorted()
        let allIDs = shared.isEmpty ? [MovieID.unmatched(copies[0].id)] : tmdb + imdb

        // Title and the rest come from the first copy; details it lacks come
        // from the first copy that has them.
        let first = copies[0]
        return MergedMovie(
            id: allIDs[0],
            allIDs: allIDs,
            title: first.title,
            sortTitle: first.sortTitle,
            year: copies.lazy.compactMap(\.year).first,
            runtime: copies.lazy.compactMap(\.runtime).first,
            overview: copies.lazy.compactMap(\.overview).first,
            copies: copies
        )
    }
}
