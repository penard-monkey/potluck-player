// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import WatchHistory

/// Favourites, as the screens use them. They belong to the app: nothing is
/// read from a server's own favourites or written to one.
extension AppModel {
    func favourite(for ids: [FavouriteID]) -> Favourite? {
        FavouritesStore.resolve(ids.compactMap { favouriteEntries[$0] })
    }

    func isFavourite(_ movie: MergedMovie) -> Bool {
        favourite(for: movie.favouriteIDs)?.isFavourite == true
    }

    func isFavourite(_ show: MergedShow) -> Bool {
        favourite(for: show.favouriteIDs)?.isFavourite == true
    }

    func setFavourite(_ isFavourite: Bool, for movie: MergedMovie) {
        Task {
            await favourites.setFavourite(isFavourite, for: movie)
            await syncHistory()
        }
    }

    func setFavourite(_ isFavourite: Bool, for show: MergedShow) {
        Task {
            await favourites.setFavourite(isFavourite, for: show)
            await syncHistory()
        }
    }

    /// The favourite films in the library, most recently added first.
    var favouriteFilms: [LibraryEntry] {
        entries
            .compactMap { entry in favourite(for: entry.movie.favouriteIDs).flatMap(\.addedAt).map { (entry, $0) } }
            .sorted { ($0.1, $0.0.id) > ($1.1, $1.0.id) }
            .map(\.0)
    }

    /// The favourite shows in the library, most recently added first.
    var favouriteShows: [ShowEntry] {
        showEntries
            .compactMap { entry in favourite(for: entry.show.favouriteIDs).flatMap(\.addedAt).map { (entry, $0) } }
            .sorted { ($0.1, $0.0.id) > ($1.1, $1.0.id) }
            .map(\.0)
    }
}
