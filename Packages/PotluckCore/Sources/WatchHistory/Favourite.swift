// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging

/// Names a favourite: a film or a show, by one of its catalog IDs.
///
/// Written `film/tmdb:10378` or `show/tmdb:1399`. The kind comes first
/// because a film's ID and a show's can be spelled the same: TMDB numbers
/// films and shows separately.
public struct FavouriteID: RawRepresentable, Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static func film(_ id: MovieID) -> FavouriteID {
        FavouriteID(rawValue: "film/\(id.rawValue)")
    }

    public static func show(_ id: ShowID) -> FavouriteID {
        FavouriteID(rawValue: "show/\(id.rawValue)")
    }

    /// The film this names, or nil for a show.
    public var movieID: MovieID? {
        rawValue.hasPrefix("film/") ? MovieID(rawValue: String(rawValue.dropFirst(5))) : nil
    }

    /// The show this names, or nil for a film.
    public var showID: ShowID? {
        rawValue.hasPrefix("show/") ? ShowID(rawValue: String(rawValue.dropFirst(5))) : nil
    }

    public var description: String { rawValue }

    public static func < (lhs: FavouriteID, rhs: FavouriteID) -> Bool {
        (lhs.rawValue.count, lhs.rawValue) < (rhs.rawValue.count, rhs.rawValue)
    }
}

/// That a film or a show is one of the person's favourites, or stopped
/// being one.
///
/// Favourites belong to the app: none is read from a server and none is
/// written to one. Taking a title out of favourites keeps its entry, with
/// `isFavourite` false, so the change reaches the person's other devices
/// and is not undone by an older copy of the favourite arriving from one
/// of them.
public struct Favourite: Codable, Sendable, Hashable, Identifiable {
    public var id: FavouriteID
    public var isFavourite: Bool
    /// When this last changed, on whichever device changed it. For a
    /// favourite, when it was added.
    public var updatedAt: Date

    public init(id: FavouriteID, isFavourite: Bool = true, updatedAt: Date) {
        self.id = id
        self.isFavourite = isFavourite
        self.updatedAt = updatedAt
    }

    /// When the title was made a favourite; nil when it is not one now.
    public var addedAt: Date? { isFavourite ? updatedAt : nil }

    /// Settles two versions of the same favourite: the most recent change
    /// wins. Two changes stamped with the very same time are settled the
    /// same way on every device: the favourite over its removal.
    public static func winner(_ a: Favourite, _ b: Favourite) -> Favourite {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        if a.isFavourite != b.isFavourite { return a.isFavourite ? a : b }
        return a.id <= b.id ? a : b
    }
}

extension MergedMovie {
    /// Every name the film's favourite may be kept under, the one a new
    /// favourite is saved under first.
    public var favouriteIDs: [FavouriteID] { allIDs.map(FavouriteID.film) }
}

extension MergedShow {
    /// Every name the show's favourite may be kept under, the one a new
    /// favourite is saved under first.
    public var favouriteIDs: [FavouriteID] { allIDs.map(FavouriteID.show) }
}
