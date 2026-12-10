// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import Search

/// The grid's search and order, through the core's `SearchCatalog`.
extension AppModel {
    /// The app's own history and favourites, as queries read them.
    var queryContext: QueryContext {
        QueryContext(history: watchEntries, favourites: favouriteEntries, randomSeed: randomSeed)
    }

    func sort(for section: LibrarySection) -> LibrarySort {
        sorts[section] ?? LibrarySort()
    }

    /// The films the words find, in the films' order. Every film until the
    /// catalog has been made ready.
    func films(matching text: String) -> [LibraryEntry] {
        guard let searchCatalog else { return entries }
        return searchCatalog.movies(LibraryQuery(text: text, sort: sort(for: LibrarySection.films)), context: queryContext)
    }

    /// The shows the words find, in the shows' order.
    func shows(matching text: String) -> [ShowEntry] {
        guard let searchCatalog else { return showEntries }
        return searchCatalog.shows(LibraryQuery(text: text, sort: sort(for: LibrarySection.shows)), context: queryContext)
    }

    // MARK: Kept between launches

    private static let sortsKey = "librarySorts"

    static func savedSorts() -> [LibrarySection: LibrarySort] {
        guard let data = UserDefaults.standard.data(forKey: sortsKey),
              let saved = try? JSONDecoder().decode([String: LibrarySort].self, from: data)
        else { return [:] }
        return Dictionary(uniqueKeysWithValues: saved.compactMap { key, sort in
            LibrarySection(rawValue: key).map { ($0, sort) }
        })
    }

    static func saveSorts(_ sorts: [LibrarySection: LibrarySort]) {
        let byName = Dictionary(uniqueKeysWithValues: sorts.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(byName) {
            UserDefaults.standard.set(data, forKey: sortsKey)
        }
    }
}

extension LibrarySort.Field {
    /// The name in the Sort menu.
    var label: String {
        switch self {
        case .name: "Name"
        case .releaseDate: "Release Date"
        case .dateAdded: "Date Added"
        case .communityRating: "Community Rating"
        case .criticRating: "Critic Rating"
        case .ageRating: "Age Rating"
        case .runtime: "Runtime"
        case .datePlayed: "Date Played"
        case .playCount: "Play Count"
        case .random: "Random"
        }
    }

    /// The two directions in the Sort menu, ascending first.
    var directionLabels: (ascending: String, descending: String) {
        switch self {
        case .name: ("A to Z", "Z to A")
        case .releaseDate, .dateAdded, .datePlayed: ("Oldest First", "Newest First")
        case .communityRating, .criticRating: ("Lowest First", "Highest First")
        case .ageRating: ("Youngest Audience First", "Oldest Audience First")
        case .runtime: ("Shortest First", "Longest First")
        case .playCount: ("Fewest First", "Most First")
        case .random: ("Ascending", "Descending")
        }
    }
}
