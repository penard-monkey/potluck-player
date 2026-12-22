// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import WatchHistory

/// A film or a show in an answer.
public enum LibraryItem: Identifiable, Sendable, Equatable {
    case movie(LibraryEntry)
    case show(ShowEntry)

    public enum ID: Hashable, Sendable {
        case movie(MovieID)
        case show(ShowID)
    }

    public var id: ID {
        switch self {
        case let .movie(entry): .movie(entry.id)
        case let .show(entry): .show(entry.id)
        }
    }

    public var movie: LibraryEntry? {
        if case let .movie(entry) = self { return entry }
        return nil
    }

    public var show: ShowEntry? {
        if case let .show(entry) = self { return entry }
        return nil
    }

    public var title: String {
        switch self {
        case let .movie(entry): entry.movie.title
        case let .show(entry): entry.show.title
        }
    }
}

/// What a query needs from the app's own stores: the watch history and the
/// favourites. A plain value, taken when the query runs.
public struct QueryContext: Sendable {
    /// The app's history, by ID. A title's entry is looked up under every
    /// ID it is known by and settled by `WatchEntry.winner`.
    public var history: [MovieID: WatchEntry]
    /// Every favourite and removal of one, by the name it is kept under.
    /// A title's is looked up under every name it may be kept under and
    /// settled by `FavouritesStore.resolve`.
    public var favourites: [FavouriteID: Favourite]
    /// What `LibrarySort.Field.random` shuffles by. The same seed gives the
    /// same order; pick a new one per session.
    public var randomSeed: UInt64

    public init(
        history: [MovieID: WatchEntry] = [:],
        favourites: [FavouriteID: Favourite] = [:],
        randomSeed: UInt64 = 0
    ) {
        self.history = history
        self.favourites = favourites
        self.randomSeed = randomSeed
    }

    public init(
        history: [WatchEntry],
        favourites: [Favourite] = [],
        randomSeed: UInt64 = 0
    ) {
        self.init(
            history: Dictionary(history.map { ($0.id, $0) }, uniquingKeysWith: WatchEntry.winner),
            favourites: Dictionary(favourites.map { ($0.id, $0) }, uniquingKeysWith: Favourite.winner),
            randomSeed: randomSeed
        )
    }

    func entry(for ids: [MovieID]) -> WatchEntry? {
        var best: WatchEntry?
        for id in ids {
            guard let entry = history[id] else { continue }
            best = best.map { WatchEntry.winner($0, entry) } ?? entry
        }
        return best
    }
}

/// The merged catalog made ready for queries: every title's text folded
/// once, and the values filters and sorting read worked out once. Build it
/// again when the `LibraryIndex` changes; a query is then quick.
public struct SearchCatalog: Sendable {
    public let index: LibraryIndex
    let titles: [Title]

    public init(_ index: LibraryIndex) {
        self.index = index
        var movieCollections: [MovieID: [CollectionID]] = [:]
        var showCollections: [ShowID: [CollectionID]] = [:]
        var collectionNames: [CollectionID: String] = [:]
        for entry in index.collections {
            collectionNames[entry.id] = entry.collection.name
            for movie in entry.collection.movieIDs { movieCollections[movie, default: []].append(entry.id) }
            for show in entry.collection.showIDs { showCollections[show, default: []].append(entry.id) }
        }
        var titles: [Title] = []
        titles.reserveCapacity(index.movies.count + index.shows.count)
        for entry in index.movies {
            let ids = movieCollections[entry.id] ?? []
            titles.append(Title(movie: entry, collections: ids, names: ids.compactMap { collectionNames[$0] }))
        }
        for entry in index.shows {
            let ids = showCollections[entry.id] ?? []
            titles.append(Title(show: entry, collections: ids, names: ids.compactMap { collectionNames[$0] }))
        }
        // Every title's place in name order, so sorting compares numbers.
        let byName = titles.indices.sorted {
            (titles[$0].sortKey, titles[$0].stableID) < (titles[$1].sortKey, titles[$1].stableID)
        }
        for (rank, position) in byName.enumerated() { titles[position].nameRank = rank }
        self.titles = titles
    }

    /// The titles the query keeps, in its order. With words to find, titles
    /// found by their name come first, then those found by a person, then
    /// the rest (genre, studio, collection, tag, overview), each group in
    /// the query's order.
    public func run(_ query: LibraryQuery, context: QueryContext = QueryContext()) -> [LibraryItem] {
        let words = SearchText.words(query.text)
        let filter = PreparedFilters(query.filters)
        let field = query.sort.field
        var kept: [SortKey] = []
        for (position, title) in titles.enumerated() {
            guard filter.keeps(title, context: context) else { continue }
            var relevance = 0
            if !words.isEmpty {
                guard let found = title.relevance(of: words) else { continue }
                relevance = found
            }
            let value = field == .name ? Double(title.nameRank) : title.value(for: field, context: context)
            kept.append(SortKey(relevance: relevance, value: value, nameRank: title.nameRank, position: position))
        }
        let ascending = query.sort.ascending
        kept.sort { a, b in
            if a.relevance != b.relevance { return a.relevance < b.relevance }
            switch (a.value, b.value) {
            case let (x?, y?) where x != y: return ascending ? x < y : x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.nameRank < b.nameRank
            }
        }
        return kept.map { titles[$0.position].item }
    }

    /// The collections whose name holds every word of `text`, in the
    /// index's order (by name). None without words, and none that no server
    /// named or that has nothing in it now.
    public func collections(named text: String) -> [LibraryIndex.Collection] {
        let words = SearchText.words(text)
        guard !words.isEmpty else { return [] }
        return index.collections.filter { entry in
            guard let name = entry.collection.name, !entry.movies.isEmpty || !entry.shows.isEmpty else { return false }
            let text = SearchText(name)
            return words.allSatisfy(text.contains)
        }
    }

    /// The films the query keeps, ignoring its `kinds`.
    public func movies(_ query: LibraryQuery, context: QueryContext = QueryContext()) -> [LibraryEntry] {
        var query = query
        query.filters.kinds = .films
        return run(query, context: context).compactMap(\.movie)
    }

    /// The shows the query keeps, ignoring its `kinds`.
    public func shows(_ query: LibraryQuery, context: QueryContext = QueryContext()) -> [ShowEntry] {
        var query = query
        query.filters.kinds = .shows
        return run(query, context: context).compactMap(\.show)
    }

    /// What one kept title is sorted by. Missing values (nil) go last;
    /// equal ones go in name order.
    private struct SortKey {
        var relevance: Int
        var value: Double?
        var nameRank: Int
        var position: Int
    }
}

// MARK: Filters

/// The filters with their names folded once per query.
private struct PreparedFilters {
    let filters: LibraryFilters
    let genres: Set<MatchName>
    let excludedGenres: Set<MatchName>
    let ageRatings: Set<String>
    let person: MatchName?
    let studio: MatchName?

    init(_ filters: LibraryFilters) {
        self.filters = filters
        genres = Set(filters.genres.map { MatchName($0) })
        excludedGenres = Set(filters.excludedGenres.map { MatchName($0) })
        ageRatings = Set(filters.ageRatings.map { $0.uppercased().trimmingCharacters(in: .whitespaces) })
        person = filters.person.map { MatchName($0.name) }
        studio = filters.studio.map { MatchName($0) }
    }

    func keeps(_ title: Title, context: QueryContext) -> Bool {
        switch filters.kinds {
        case .films: guard !title.isShow else { return false }
        case .shows: guard title.isShow else { return false }
        case .both: break
        }
        if !genres.isEmpty, genres.isDisjoint(with: title.genres) { return false }
        if !excludedGenres.isEmpty, !excludedGenres.isDisjoint(with: title.genres) { return false }
        if let years = filters.years, !years.isOpen {
            guard let year = title.year, years.contains(year) else { return false }
        }
        if let released = filters.released, !released.isOpen {
            guard let date = title.released, released.contains(date) else { return false }
        }
        if let minimum = filters.minCommunityRating {
            guard let score = title.communityRating, score >= minimum else { return false }
        }
        if let minimum = filters.minCriticRating {
            guard let score = title.criticRating, score >= minimum else { return false }
        }
        if !ageRatings.isEmpty {
            guard let rating = title.ageRating, ageRatings.contains(rating) else { return false }
        }
        if let runtime = filters.runtime, !runtime.isOpen {
            guard let length = title.runtime, runtime.contains(length) else { return false }
        }
        if filters.availability == .onlineNow, !title.isPlayable { return false }
        if filters.only4K, !title.has4K { return false }
        if filters.onlyHDR, !title.hasHDR { return false }
        if let person {
            let kind = filters.person?.kind
            guard title.people.contains(where: { $0.name == person && (kind == nil || $0.kind == kind) })
            else { return false }
        }
        if let studio, !title.studios.contains(studio) { return false }
        if let collection = filters.collection, !title.collections.contains(collection) { return false }
        if filters.favouritesOnly, !title.isFavourite(in: context) { return false }
        if !filters.watchStates.isEmpty, !filters.watchStates.contains(title.watch(in: context).state) {
            return false
        }
        return true
    }
}

// MARK: A title made ready

/// One film or show with what queries read, worked out once. A class, so
/// a query passes titles around without copying them.
final class Title: @unchecked Sendable {
    // Never changed after `SearchCatalog.init` has finished.
    let item: LibraryItem
    let isShow: Bool
    /// The ID as text, for the last tie-break and for shuffling.
    let stableID: String
    let sortKey: String
    /// The place in name order among every title of the catalog.
    fileprivate(set) var nameRank = 0

    // Text
    let titles: SearchText
    let compactTitles: SearchText
    let peopleText: SearchText
    let otherText: SearchText

    // Values
    let genres: Set<MatchName>
    let studios: Set<MatchName>
    let people: [(name: MatchName, kind: PersonKind)]
    let collections: [CollectionID]
    let year: Int?
    let released: Date?
    let dateAdded: Date?
    let communityRating: Double?
    let criticRating: Double?
    /// Upper-cased.
    let ageRating: String?
    let minimumAge: Int?
    let runtime: TimeInterval?
    let has4K: Bool
    let hasHDR: Bool
    let isPlayable: Bool

    // What history and favourites are looked up under
    let movieIDs: [MovieID]
    let showIDs: [ShowID]
    /// For a show, every regular episode's IDs, in order.
    let episodeIDs: [[MovieID]]

    convenience init(movie entry: LibraryEntry, collections: [CollectionID], names: [String]) {
        let movie = entry.movie
        let video = movie.video
        self.init(
            item: .movie(entry),
            stableID: "m" + movie.id.rawValue,
            title: movie.title,
            sortTitle: movie.sortTitle,
            year: movie.year,
            overview: movie.overview,
            metadata: movie.metadata,
            runtime: movie.runtime,
            collections: collections,
            collectionNames: names,
            has4K: video.has4K,
            hasHDR: video.hasHDR,
            isPlayable: entry.isPlayable,
            movieIDs: movie.allIDs,
            showIDs: [],
            episodeIDs: []
        )
    }

    convenience init(show entry: ShowEntry, collections: [CollectionID], names: [String]) {
        let show = entry.show
        let sources = (show.episodes + show.unnumbered).flatMap(\.copies).flatMap(\.sources)
        let video = VideoSummary(sources)
        self.init(
            item: .show(entry),
            stableID: "s" + show.id.rawValue,
            title: show.title,
            sortTitle: show.sortTitle,
            year: show.year,
            overview: show.overview,
            metadata: show.metadata,
            runtime: show.runtime,
            collections: collections,
            collectionNames: names,
            has4K: video.has4K,
            hasHDR: video.hasHDR,
            isPlayable: entry.isPlayable,
            movieIDs: [],
            showIDs: show.allIDs,
            episodeIDs: entry.regularEpisodes.map(\.episode.allIDs)
        )
    }

    private init(
        item: LibraryItem,
        stableID: String,
        title: String,
        sortTitle: String,
        year: Int?,
        overview: String?,
        metadata: MergedMetadata,
        runtime: TimeInterval?,
        collections: [CollectionID],
        collectionNames: [String],
        has4K: Bool,
        hasHDR: Bool,
        isPlayable: Bool,
        movieIDs: [MovieID],
        showIDs: [ShowID],
        episodeIDs: [[MovieID]]
    ) {
        self.item = item
        if case .show = item { isShow = true } else { isShow = false }
        self.stableID = stableID
        sortKey = SortTitle.make(sortTitle.isEmpty ? title : sortTitle)

        titles = SearchText(joining: [title, sortTitle] + metadata.originalTitles)
        compactTitles = titles.compact
        peopleText = SearchText(joining: metadata.people.map(\.name))
        otherText = SearchText(
            joining: metadata.genres + metadata.studios + collectionNames + metadata.tags + [overview ?? ""]
        )

        genres = Set(metadata.genres.map { MatchName($0) })
        studios = Set(metadata.studios.map { MatchName($0) })
        people = metadata.people.map { (MatchName($0.name), $0.kind) }
        self.collections = collections
        released = metadata.releaseDate ?? year.flatMap(Self.firstOfJanuary)
        self.year = metadata.releaseDate.map(Self.year) ?? year
        dateAdded = metadata.dateAdded
        communityRating = metadata.communityRating
        criticRating = metadata.criticRating
        ageRating = metadata.officialRating.map { $0.uppercased().trimmingCharacters(in: .whitespaces) }
        minimumAge = metadata.officialRating.flatMap(AgeRating.minimumAge)
        self.runtime = runtime
        self.has4K = has4K
        self.hasHDR = hasHDR
        self.isPlayable = isPlayable
        self.movieIDs = movieIDs
        self.showIDs = showIDs
        self.episodeIDs = episodeIDs
    }

    // MARK: Text

    /// How well the words are found: 0 the name starts with them, 1 every
    /// word starts a word of the name, 2 found inside the name, 3 a person,
    /// 4 the rest. Nil when a word is found nowhere. A title counts by the
    /// weakest place any of its words was found in.
    func relevance(of words: [[UInt8]]) -> Int? {
        var worst = 0
        var allStartWords = true
        for word in words {
            if titles.contains(word) || compactTitles.contains(word) {
                if allStartWords, !titles.containsWordStart(word), !compactTitles.hasPrefix(word) {
                    allStartWords = false
                }
                continue
            }
            if peopleText.contains(word) {
                worst = max(worst, 3)
            } else if otherText.contains(word) {
                worst = 4
            } else {
                return nil
            }
        }
        guard worst == 0 else { return worst }
        let phrase = Array(words.joined(separator: [0x20]))
        if titles.hasPrefix(phrase) || compactTitles.hasPrefix(Array(words.joined())) { return 0 }
        return allStartWords ? 1 : 2
    }

    // MARK: History and favourites

    struct Watch {
        var state: LibraryFilters.WatchState
        var lastPlayed: Date?
        var playCount: Int
    }

    func watch(in context: QueryContext) -> Watch {
        if !isShow {
            guard let entry = context.entry(for: movieIDs), entry.isPlayed || entry.position > 0 else {
                return Watch(state: .unwatched, lastPlayed: nil, playCount: 0)
            }
            return Watch(
                state: entry.isPlayed ? .watched : .inProgress,
                lastPlayed: entry.updatedAt,
                playCount: entry.isPlayed ? 1 : 0
            )
        }
        var played = 0
        var started = false
        var last: Date?
        for ids in episodeIDs {
            guard let entry = context.entry(for: ids), entry.isPlayed || entry.position > 0 else { continue }
            started = true
            if entry.isPlayed { played += 1 }
            if last.map({ entry.updatedAt > $0 }) ?? true { last = entry.updatedAt }
        }
        let state: LibraryFilters.WatchState =
            !episodeIDs.isEmpty && played == episodeIDs.count ? .watched : (started ? .inProgress : .unwatched)
        return Watch(state: state, lastPlayed: last, playCount: played)
    }

    func isFavourite(in context: QueryContext) -> Bool {
        let names = isShow ? showIDs.map(FavouriteID.show) : movieIDs.map(FavouriteID.film)
        return FavouritesStore.resolve(names.compactMap { context.favourites[$0] })?.isFavourite == true
    }

    // MARK: Sorting

    /// The value sorted by; nil when the title has none.
    func value(for field: LibrarySort.Field, context: QueryContext) -> Double? {
        switch field {
        case .name: Double(nameRank)
        case .releaseDate: released?.timeIntervalSinceReferenceDate
        case .dateAdded: dateAdded?.timeIntervalSinceReferenceDate
        case .communityRating: communityRating
        case .criticRating: criticRating
        case .ageRating: minimumAge.map(Double.init)
        case .runtime: runtime
        case .datePlayed: watch(in: context).lastPlayed?.timeIntervalSinceReferenceDate
        case .playCount: Double(watch(in: context).playCount)
        case .random: Double(Self.shuffle(stableID, seed: context.randomSeed) >> 11)
        }
    }

    /// A number for the title that depends only on its ID and the seed: the
    /// same on every run, unlike Swift's own hashing.
    static func shuffle(_ id: String, seed: UInt64) -> UInt64 {
        // FNV-1a over the ID, then SplitMix64 with the seed.
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100_0000_01B3
        }
        var z = hash &+ seed &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static func firstOfJanuary(_ year: Int) -> Date? {
        utc.date(from: DateComponents(year: year, month: 1, day: 1))
    }

    private static func year(_ date: Date) -> Int {
        utc.component(.year, from: date)
    }
}
