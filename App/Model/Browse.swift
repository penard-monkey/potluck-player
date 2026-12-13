// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import HealthChecks
import Merging
import Remotes
import Search

/// A film or a show, as screens name it: SwiftUI has a `LibraryItem` of
/// its own.
typealias CatalogItem = LibraryItem

/// The places at the root of the app on the Mac, iPad and iPhone: tabs on
/// the iPhone, a sidebar on the Mac and the iPad.
enum AppTab: String, CaseIterable, Hashable {
    case home, films, shows, genres, collections, search
    /// Not on the Apple TV, which has no downloads.
    case downloads
}

/// Grids that keep their own filters and order between launches.
enum BrowseScope: String, Codable, CaseIterable {
    case films, shows, search

    var section: LibrarySection? {
        switch self {
        case .films: .films
        case .shows: .shows
        case .search: nil
        }
    }
}

/// What the home screen and the browsing screens show, worked out once per
/// catalog away from the main thread.
struct BrowseSnapshot: Sendable {
    /// A genre's row on the home screen: its best-rated titles.
    struct GenreRow: Sendable, Identifiable {
        let genre: LibraryIndex.Genre
        let items: [LibraryItem]
        var id: MatchName { genre.id }
    }

    /// How many titles a home row holds before "See All".
    static let rowLength = 20
    /// How many genres get a row of their own on the home screen.
    static let genreRows = 8
    /// The fewest titles a genre needs for a row of its own.
    static let fewestInGenreRow = 3

    var recentlyAddedFilms: [LibraryEntry] = []
    var newEpisodes: [ShowEntry] = []
    /// Every genre, the most titles first.
    var genresByCount: [LibraryIndex.Genre] = []
    var genreRows: [GenreRow] = []
    /// Collections with something in them, by name.
    var collections: [LibraryIndex.Collection] = []
    /// What the filters offer: the studios, age ratings and years the
    /// catalog has.
    var studios: [String] = []
    var ageRatings: [String] = []
    var years: ClosedRange<Int>?

    init() {}

    init(_ catalog: SearchCatalog) {
        let index = catalog.index
        recentlyAddedFilms = index.recentlyAddedMovies(limit: 60)
        newEpisodes = index.showsWithNewEpisodes(limit: 60)
        genresByCount = index.genres.sorted { ($0.count, $1.id) > ($1.count, $0.id) }
        genreRows = genresByCount
            .filter { $0.count >= Self.fewestInGenreRow }
            .prefix(Self.genreRows)
            .map { genre in
                let query = LibraryQuery(
                    filters: LibraryFilters(genres: [genre.name]),
                    sort: LibrarySort(.communityRating)
                )
                return GenreRow(genre: genre, items: Array(catalog.run(query).prefix(Self.rowLength)))
            }
        collections = index.collections
            .filter { $0.movies.count + $0.shows.count > 0 }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }

        var studioNames: [MatchName: String] = [:]
        var ratings: Set<String> = []
        var allYears: [Int] = []
        for metadata in index.movies.map(\.movie.metadata) + index.shows.map(\.show.metadata) {
            for studio in metadata.studios where studioNames[MatchName(studio)] == nil {
                studioNames[MatchName(studio)] = studio
            }
            if let rating = metadata.officialRating { ratings.insert(rating) }
        }
        allYears = index.movies.compactMap(\.movie.year) + index.shows.compactMap(\.show.year)
        studios = studioNames.values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        ageRatings = ratings.sorted {
            (AgeRating.minimumAge($0) ?? 99, $0) < (AgeRating.minimumAge($1) ?? 99, $1)
        }
        if let first = allYears.min(), let last = allYears.max() { years = first ... last }
    }
}

extension LibraryIndex.Collection {
    /// The collection's name. One no server made is named after its first
    /// film, as Jellyfin names the collections it makes.
    var displayName: String {
        if let name = collection.name { return name }
        if let first = movies.first?.movie.title ?? shows.first?.show.title { return "\(first) Collection" }
        return "Collection"
    }
}

extension LibraryItem {
    var route: Route {
        switch self {
        case let .movie(entry): .title(entry.id)
        case let .show(entry): .show(entry.id)
        }
    }
}

extension LibraryFilters {
    /// How many filters are set, for the Filters button. The kinds count
    /// only where the screen offers them.
    func count(countingKinds: Bool) -> Int {
        var count = 0
        if countingKinds, kinds != .both { count += 1 }
        if !genres.isEmpty { count += 1 }
        if !excludedGenres.isEmpty { count += 1 }
        if years.map({ !$0.isOpen }) ?? false { count += 1 }
        if released.map({ !$0.isOpen }) ?? false { count += 1 }
        if minCommunityRating != nil { count += 1 }
        if minCriticRating != nil { count += 1 }
        if !ageRatings.isEmpty { count += 1 }
        if runtime.map({ !$0.isOpen }) ?? false { count += 1 }
        if !watchStates.isEmpty { count += 1 }
        if favouritesOnly { count += 1 }
        if availability != .everything { count += 1 }
        if only4K { count += 1 }
        if onlyHDR { count += 1 }
        if person != nil { count += 1 }
        if studio != nil { count += 1 }
        if collection != nil { count += 1 }
        return count
    }
}

extension AppModel {
    var index: LibraryIndex? { searchCatalog?.index }

    // MARK: Grids with filters

    func filters(for scope: BrowseScope) -> LibraryFilters {
        browseFilters[scope] ?? LibraryFilters()
    }

    func sort(for scope: BrowseScope) -> LibrarySort {
        switch scope {
        case .films: sort(for: LibrarySection.films)
        case .shows: sort(for: LibrarySection.shows)
        case .search: searchSort
        }
    }

    func setSort(_ sort: LibrarySort, for scope: BrowseScope) {
        switch scope {
        case .films: sorts[.films] = sort
        case .shows: sorts[.shows] = sort
        case .search: searchSort = sort
        }
    }

    /// The titles a grid shows: its words, its saved filters and its order.
    func items(in scope: BrowseScope, text: String) -> [LibraryItem] {
        var query = LibraryQuery(text: text, filters: filters(for: scope), sort: sort(for: scope))
        switch scope {
        case .films: query.filters.kinds = .films
        case .shows: query.filters.kinds = .shows
        case .search: break
        }
        guard let searchCatalog else {
            switch scope {
            case .films: return entries.map(LibraryItem.movie)
            case .shows: return showEntries.map(LibraryItem.show)
            case .search: return []
            }
        }
        return searchCatalog.run(query, context: queryContext)
    }

    /// Any query, with the app's history and favourites.
    func run(_ query: LibraryQuery) -> [LibraryItem] {
        searchCatalog?.run(query, context: queryContext) ?? []
    }

    // MARK: Pictures

    /// A person's picture, from every server that has one.
    func personImageSources(_ copies: [PersonCopy], maxHeight: Int = 360) -> [PosterLoader.Source] {
        copies.compactMap { copy in
            guard let remote = remote(copy.remoteID),
                  let url = copy.imageURL(on: remote, at: address(of: remote.id), maxHeight: maxHeight)
            else { return nil }
            return PosterLoader.Source(url: url, isOnline: health(of: copy.remoteID).isOnline)
        }
    }

    /// A collection's poster from the servers that made it, else its first
    /// member's.
    func posterSources(for collection: LibraryIndex.Collection) -> [PosterLoader.Source] {
        let own: [PosterLoader.Source] = collection.collection.copies.compactMap { copy in
            guard let remote = remote(copy.remoteID),
                  let url = copy.posterURL(on: remote, at: address(of: remote.id), maxHeight: 540)
            else { return nil }
            return PosterLoader.Source(url: url, isOnline: health(of: copy.remoteID).isOnline)
        }
        if !own.isEmpty { return own }
        if let first = collection.movies.first { return posterSources(for: first) }
        if let first = collection.shows.first { return posterSources(for: first) }
        return []
    }

    // MARK: Kept between launches

    private static let filtersKey = "browseFilters"
    private static let searchSortKey = "searchSort"

    static func savedFilters() -> [BrowseScope: LibraryFilters] {
        guard let data = UserDefaults.standard.data(forKey: filtersKey),
              let saved = try? JSONDecoder().decode([String: LibraryFilters].self, from: data)
        else { return [:] }
        return Dictionary(uniqueKeysWithValues: saved.compactMap { key, filters in
            BrowseScope(rawValue: key).map { ($0, filters) }
        })
    }

    static func saveFilters(_ filters: [BrowseScope: LibraryFilters]) {
        let byName = Dictionary(uniqueKeysWithValues: filters.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(byName) {
            UserDefaults.standard.set(data, forKey: filtersKey)
        }
    }

    static func savedSearchSort() -> LibrarySort {
        guard let data = UserDefaults.standard.data(forKey: searchSortKey),
              let sort = try? JSONDecoder().decode(LibrarySort.self, from: data)
        else { return LibrarySort() }
        return sort
    }

    static func saveSearchSort(_ sort: LibrarySort) {
        if let data = try? JSONEncoder().encode(sort) {
            UserDefaults.standard.set(data, forKey: searchSortKey)
        }
    }
}
