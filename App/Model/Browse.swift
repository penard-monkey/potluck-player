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
import WatchHistory

/// A film or a show, as screens name it: SwiftUI has a `LibraryItem` of
/// its own.
typealias CatalogItem = LibraryItem

/// The places at the root of the app on the Mac, iPad and iPhone: tabs on
/// the iPhone, a sidebar on the Mac and the iPad.
enum AppTab: String, CaseIterable, Hashable {
    case home, films, shows, genres, collections, playlists, search
    /// Not on the Apple TV, which has no downloads.
    case downloads

    /// Those the tab bar of an iPhone or a narrow iPad window leaves out.
    static let inSidebarOnly: Set<AppTab> = [.genres, .collections, .playlists, .downloads]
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

    /// The collections a search finds by name, unless its filters are on:
    /// they are about films and shows.
    func collections(foundBy text: String) -> [LibraryIndex.Collection] {
        guard filters(for: .search).count(countingKinds: true) == 0 else { return [] }
        return searchCatalog?.collections(named: text) ?? []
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

// MARK: What every platform's browsing screens say

extension LibraryIndex.Genre {
    /// `12 films, 3 shows`.
    var countLine: String {
        var parts: [String] = []
        if movieCount > 0 { parts.append(movieCount == 1 ? "1 film" : "\(movieCount) films") }
        if showCount > 0 { parts.append(showCount == 1 ? "1 show" : "\(showCount) shows") }
        return parts.joined(separator: ", ")
    }
}

/// What a person is credited in, by kind of part.
struct PersonCredits {
    struct Credit {
        let item: CatalogItem
        /// The character, or the year with the job.
        let caption: String?
    }

    struct Group {
        let kind: PersonKind
        let items: [Credit]
    }

    let groups: [Group]

    init(name: String, in index: LibraryIndex) {
        let target = MatchName(name)
        var kinds: Set<PersonKind> = []
        for metadata in index.movies.map(\.movie.metadata) + index.shows.map(\.show.metadata) {
            for person in metadata.people where MatchName(person.name) == target {
                kinds.insert(person.kind)
            }
        }
        let known: [PersonKind] = [.actor, .guestStar, .director, .writer, .producer, .composer]
        let ordered = known.filter(kinds.contains) + kinds.subtracting(known).sorted()
        groups = ordered.map { kind in
            let movies = index.movies(with: name, as: kind).map { entry in
                (item: CatalogItem.movie(entry), date: entry.movie.releaseDay, metadata: entry.movie.metadata,
                 year: entry.movie.year)
            }
            let shows = index.shows(with: name, as: kind).map { entry in
                (item: CatalogItem.show(entry), date: entry.show.metadata.releaseDate ?? entry.show.year.map { Date.firstDay(of: $0) },
                 metadata: entry.show.metadata, year: entry.show.year)
            }
            let items = (movies + shows)
                .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
                .map { credit in
                    let role = credit.metadata.people
                        .first { MatchName($0.name) == target && $0.kind == kind }?.role
                        .flatMap { $0.isEmpty ? nil : $0 }
                    let year = credit.year.map { String($0) }
                    let caption = [year, role].compactMap(\.self).joined(separator: " · ")
                    return Credit(item: credit.item, caption: caption.isEmpty ? nil : caption)
                }
            return Group(kind: kind, items: items)
        }
        .filter { !$0.items.isEmpty }
    }

    /// `Actor in 4 films and 2 shows`.
    var summary: String {
        let titles = Set(groups.flatMap { $0.items.map(\.item.id) })
        let films = titles.count { if case .movie = $0 { true } else { false } }
        let shows = titles.count - films
        var parts: [String] = []
        if films > 0 { parts.append(films == 1 ? "1 film" : "\(films) films") }
        if shows > 0 { parts.append(shows == 1 ? "1 show" : "\(shows) shows") }
        let roles = groups.map(\.kind.singular).joined(separator: ", ")
        guard !parts.isEmpty else { return "" }
        return "\(roles) · \(parts.joined(separator: " and ")) on your servers"
    }
}

extension PersonKind {
    /// A person page's heading for the part.
    var heading: String {
        switch self {
        case .actor: "Acting"
        case .guestStar: "Guest Appearances"
        case .director: "Directing"
        case .writer: "Writing"
        case .producer: "Producing"
        case .composer: "Music"
        default: rawValue
        }
    }

    /// `Director`, `Actor`.
    var singular: String {
        switch self {
        case .guestStar: "Guest Star"
        default: rawValue
        }
    }
}

extension MergedMovie {
    /// The release date, else the 1st of January of its year.
    var releaseDay: Date? {
        metadata.releaseDate ?? year.map { Date.firstDay(of: $0) }
    }
}

extension Date {
    /// The 1st of January of a year, in UTC.
    static func firstDay(of year: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? .distantPast
    }
}

extension LibraryIndex.Collection {
    /// `3 films`, `2 films and a show`.
    var countLine: String {
        var parts: [String] = []
        if !movies.isEmpty { parts.append(movies.count == 1 ? "1 film" : "\(movies.count) films") }
        if !shows.isEmpty { parts.append(shows.count == 1 ? "1 show" : "\(shows.count) shows") }
        return parts.joined(separator: ", ")
    }

    /// Under its name on its page: the films' count and length, how many
    /// were watched, and the shows'.
    func factsLine(_ summary: CollectionSummary) -> String {
        (summary.facts + (shows.isEmpty ? [] : [shows.count == 1 ? "1 show" : "\(shows.count) shows"]))
            .joined(separator: " · ")
    }
}

extension ShowEntry {
    /// The newest episode and when it came: `S2 E5 · 3 days ago`.
    var newestEpisodeLine: String? {
        let newest = episodes
            .compactMap { entry in entry.episode.dateAdded.map { (entry.episode, $0) } }
            .max { $0.1 < $1.1 }
        guard let (episode, date) = newest else { return nil }
        return "\(episode.shortLabel) · \(date.formattedAsAgo)"
    }
}

extension AppModel {
    /// The collections a show is in.
    func collections(containing show: MergedShow) -> [LibraryIndex.Collection] {
        let ids = Set(show.allIDs)
        return index?.collections.filter { $0.collection.showIDs.contains(where: ids.contains) } ?? []
    }

    /// The collections a film is in, under any of its IDs.
    func collections(containing movie: MergedMovie) -> [LibraryIndex.Collection] {
        let ids = Set(movie.allIDs)
        return index?.collections.filter { $0.collection.movieIDs.contains(where: ids.contains) } ?? []
    }
}
