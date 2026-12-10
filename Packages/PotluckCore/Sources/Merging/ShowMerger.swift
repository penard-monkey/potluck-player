// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes

/// Merges the remotes' catalogs into one list of shows.
///
/// **Shows** match like films: two series are the same show when they share
/// a TMDB, TVDB or IMDb ID. One shared ID is enough, and matching carries
/// through a chain. A series with none of the three is never merged with
/// anything, not even on the same title and year.
///
/// **Episodes** match within a merged show by season and episode number,
/// not by the episode's own IDs, which are often missing. A file holding
/// several episodes (S01E01–E02) is a copy of each of them. An episode
/// whose season or episode number the server does not know is never
/// matched; it is listed on its own.
///
/// Servers that number a show differently (aired against DVD order, or
/// absolute numbering) pair the wrong episodes. That is accepted for now.
public enum ShowMerger {
    public static func merge(_ catalogs: [RemoteCatalog]) -> [MergedShow] {
        let copies = catalogs
            .flatMap(\.shows)
            .filter { !$0.episodes.isEmpty }
            .sorted { ($0.remoteID, $0.itemID) < ($1.remoteID, $1.itemID) }

        return Chaining.groups(count: copies.count) { sharedIDs(of: copies[$0]) }
            .map { show(from: $0.map { copies[$0] }) }
            .sorted { ($0.sortTitle, $0.year ?? 0, $0.id) < ($1.sortTitle, $1.year ?? 0, $1.id) }
    }

    static func sharedIDs(of copy: ShowCopy) -> [ShowID] {
        sharedIDs(tmdbID: copy.tmdbID, tvdbID: copy.tvdbID, imdbID: copy.imdbID)
    }

    /// The IDs a show with these TMDB, TVDB and IMDb IDs is matched on, in
    /// that order. Empty when it has none.
    public static func sharedIDs(tmdbID: String?, tvdbID: String?, imdbID: String?) -> [ShowID] {
        var ids: [ShowID] = []
        if let tmdb = cleaned(tmdbID) { ids.append(.tmdb(tmdb)) }
        if let tvdb = cleaned(tvdbID) { ids.append(.tvdb(tvdb)) }
        if let imdb = cleaned(imdbID) { ids.append(.imdb(imdb)) }
        return ids
    }

    private static func cleaned(_ id: String?) -> String? {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        return id
    }

    private static func show(from copies: [ShowCopy]) -> MergedShow {
        let shared = Set(copies.flatMap(sharedIDs))
        var allIDs: [ShowID] = []
        for prefix in ["tmdb:", "tvdb:", "imdb:"] {
            allIDs += shared.filter { $0.rawValue.hasPrefix(prefix) }.sorted()
        }
        if allIDs.isEmpty { allIDs = [.unmatched(copies[0].id)] }

        var numbered: [EpisodeNumber: [EpisodeCopy]] = [:]
        var unnumbered: [MergedEpisode] = []
        for file in copies.flatMap(\.episodes) {
            let numbers = file.numbers
            if numbers.isEmpty {
                let id = MovieID.unmatched(file.id)
                unnumbered.append(MergedEpisode(
                    id: id, allIDs: [id], number: nil,
                    title: file.title, runtime: file.runtime, overview: file.overview, copies: [file],
                    dateAdded: file.dateAdded
                ))
            }
            for number in numbers { numbered[number, default: []].append(file) }
        }

        let episodes = numbered.map { number, files in
            // The episode's own file says more about it than one it shares.
            let own = files.filter { !$0.holdsSeveral }
            let described = own.isEmpty ? files : own
            return MergedEpisode(
                id: .episode(number, of: allIDs[0]),
                allIDs: allIDs.map { .episode(number, of: $0) },
                number: number,
                title: described[0].title,
                runtime: described.lazy.compactMap(\.runtime).first,
                overview: described.lazy.compactMap(\.overview).first,
                copies: files,
                dateAdded: files.compactMap(\.dateAdded).min()
            )
        }
        let seasons = Dictionary(grouping: episodes) { $0.number?.season ?? 0 }
            .map { MergedSeason(number: $0.key, episodes: $0.value.sorted { ($0.number?.episode ?? 0) < ($1.number?.episode ?? 0) }) }
            .sorted { $0.number < $1.number }

        // Title and the rest come from the first copy; details it lacks come
        // from the first copy that has them.
        let first = copies[0]
        return MergedShow(
            id: allIDs[0],
            allIDs: allIDs,
            title: first.title,
            sortTitle: first.sortTitle,
            year: copies.lazy.compactMap(\.year).first,
            overview: copies.lazy.compactMap(\.overview).first,
            copies: copies,
            seasons: seasons,
            unnumbered: unnumbered,
            runtime: copies.lazy.compactMap(\.runtime).first,
            metadata: .merge(copies.map { ($0.remoteID, $0.metadata) })
        )
    }
}
