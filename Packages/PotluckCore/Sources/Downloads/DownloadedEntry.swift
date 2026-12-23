// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import Remotes
import WatchHistory

extension Download {
    /// The film or episode as something to play when the library no longer
    /// has it, made from what the download kept. Nil until it is finished.
    ///
    /// It is playable only because it is downloaded: no server holds it, so
    /// playback never goes to one. Its history ID is the one it was
    /// downloaded under, as for `watchIDs`. An episode comes in a show of
    /// its own that has nothing else, so nothing follows it.
    ///
    /// `episodeTitle` is the episode's name; the download's detail is used
    /// when it is not given.
    public func entryOnItsOwn(episodeTitle: String? = nil) -> PlaylistEntry? {
        guard isDone else { return nil }
        // Names the file for the playback's session, which has no
        // connection to tell a server with.
        let copyID = copyID ?? CopyID(remoteID: RemoteID(rawValue: "download"), itemID: id.uuidString)
        let downloaded = Set(historyIDs)

        switch item {
        case let .film(filmID):
            let copy = MovieCopy(remoteID: copyID.remoteID, itemID: copyID.itemID, title: title, runtime: runtime)
            let film = MergedMovie(
                id: filmID, allIDs: [filmID], title: title, sortTitle: title, year: nil, runtime: runtime, overview: nil,
                copies: [copy]
            )
            return .film(LibraryEntry(movie: film, health: [:], downloaded: downloaded))

        case let .episode(episodeID, show):
            let named = episodeID.episode
            let showID = named?.show ?? show
            let name = episodeTitle ?? detail ?? title
            // Every episode in the file, so that all of them are watched
            // once it has been.
            let numbers = historyIDs.compactMap { $0.episode?.number }.sorted()
            let copy = EpisodeCopy(
                remoteID: copyID.remoteID, itemID: copyID.itemID, title: name, season: numbers.first?.season,
                episode: numbers.first?.episode, lastEpisode: numbers.last?.episode, runtime: runtime
            )
            let episode = MergedEpisode(
                id: episodeID, allIDs: [episodeID], number: named?.number, title: name, runtime: runtime, overview: nil,
                copies: [copy]
            )
            let merged = MergedShow(
                id: showID, allIDs: [showID], title: title, sortTitle: title, year: nil, overview: nil,
                copies: [ShowCopy(remoteID: copyID.remoteID, itemID: copyID.itemID, title: title, episodes: [copy])],
                seasons: named.map { [MergedSeason(number: $0.number.season, episodes: [episode])] } ?? [],
                unnumbered: named == nil ? [episode] : []
            )
            let entry = ShowEntry(show: merged, health: [:], downloaded: downloaded)
            return entry.episode(for: episodeID).map { .episode($0, of: entry) }
        }
    }
}
