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
@testable import Search
import Testing
import WatchHistory

/// A small made-up library: four films and two shows on two remotes, a
/// online and b offline.
enum SearchFixtures {
    typealias F = Fixtures

    static func day(_ text: String) -> Date {
        try! Date("\(text)T00:00:00Z", strategy: .iso8601)
    }

    static func source(width: Int, range: String = "SDR", rangeType: String = "SDR") -> MovieCopy.Source {
        MovieCopy.Source(id: UUID().uuidString, video: VideoInfo(width: width, height: width * 9 / 16, range: range, rangeType: rangeType))
    }

    static let matrix = MovieCopy(
        remoteID: F.a, itemID: "matrix", title: "The Matrix", sortTitle: "matrix", year: 1999, tmdbID: "603",
        runtime: 136 * 60, overview: "A hacker learns what the world really is.",
        sources: [source(width: 3840, range: "HDR", rangeType: "HDR10")], tmdbCollectionID: "2344",
        metadata: CatalogMetadata(
            genres: ["Action", "Science Fiction"],
            people: [
                PersonCredit(name: "Keanu Reeves", kind: .actor, role: "Neo"),
                PersonCredit(name: "Lana Wachowski", kind: .director),
            ],
            studios: ["Warner Bros. Pictures"], tags: ["cyberpunk"], officialRating: "R",
            communityRating: 8.2, criticRating: 83, dateAdded: day("2024-01-10"), releaseDate: day("1999-03-31")
        )
    )

    static let amelie = MovieCopy(
        remoteID: F.b, itemID: "amelie", title: "Amélie", year: 2001, tmdbID: "194", runtime: 122 * 60,
        sources: [source(width: 1920)],
        metadata: CatalogMetadata(
            originalTitle: "Le Fabuleux Destin d'Amélie Poulain",
            genres: ["Comedy", "Romance"], people: [PersonCredit(name: "Audrey Tautou", kind: .actor)],
            studios: ["UGC"], officialRating: "FR-12", communityRating: 7.9,
            dateAdded: day("2024-03-01"), releaseDate: day("2001-04-25")
        )
    )

    static let spiderMan = MovieCopy(
        remoteID: F.a, itemID: "spider", title: "Spider-Man", sortTitle: "spider-man", year: 2002, tmdbID: "557",
        runtime: 121 * 60, overview: "Bitten by a radioactive spider.", sources: [source(width: 1920, range: "HDR", rangeType: "DOVI")],
        metadata: CatalogMetadata(
            genres: ["Action", "Adventure"],
            people: [PersonCredit(name: "Tobey Maguire", kind: .actor), PersonCredit(name: "Sam Raimi", kind: .director)],
            studios: ["Columbia Pictures"], officialRating: "PG-13", communityRating: 6.9, criticRating: 90,
            dateAdded: day("2023-05-05"), releaseDate: day("2002-05-01")
        )
    )

    /// A film with almost nothing known.
    static let keanu = MovieCopy(
        remoteID: F.a, itemID: "keanu", title: "Keanu", year: 2016, tmdbID: "342",
        metadata: CatalogMetadata(genres: ["comedy"], people: [PersonCredit(name: "Keegan-Michael Key", kind: .actor)])
    )

    static func episode(_ remote: RemoteID, _ item: String, _ season: Int, _ number: Int, width: Int = 1920) -> EpisodeCopy {
        EpisodeCopy(
            remoteID: remote, itemID: item, title: "Episode \(number)", season: season, episode: number,
            sources: [source(width: width)]
        )
    }

    static let exampleShow = ShowCopy(
        remoteID: F.a, itemID: "show1", title: "Example Show", year: 2019, tmdbID: "1", runtime: 50 * 60,
        episodes: [
            episode(F.a, "e0", 0, 1),
            episode(F.a, "e11", 1, 1), episode(F.a, "e12", 1, 2),
            episode(F.a, "e21", 2, 1, width: 3840), episode(F.a, "e22", 2, 2),
        ],
        metadata: CatalogMetadata(
            genres: ["Drama", "Science Fiction"], people: [PersonCredit(name: "Ana Example", kind: .actor)],
            studios: ["HBO"], officialRating: "TV-MA", communityRating: 8.5,
            dateAdded: day("2024-02-01"), releaseDate: day("2019-06-01")
        )
    )

    static let otherShow = ShowCopy(
        remoteID: F.b, itemID: "show2", title: "Other Show", year: 2010, tmdbID: "2", runtime: 22 * 60,
        episodes: [episode(F.b, "o11", 1, 1)],
        metadata: CatalogMetadata(
            genres: ["Comedy"], studios: ["hbo"], officialRating: "TV-PG", communityRating: 7.0, criticRating: 60,
            dateAdded: day("2022-01-01"), releaseDate: day("2010-09-01")
        )
    )

    static let collection = CollectionCopy(
        remoteID: F.a, itemID: "box1", name: "The Matrix Collection", tmdbID: "2344", memberItemIDs: ["matrix"]
    )

    static let health: HealthSnapshot = [F.a: .online(responseTime: .milliseconds(5)), F.b: .offline(lastSeen: nil)]

    static func index(movies: [MovieCopy], shows: [ShowCopy] = [], collections: [CollectionCopy] = []) -> LibraryIndex {
        let remotes = Set(movies.map(\.remoteID) + shows.map(\.remoteID) + collections.map(\.remoteID))
        let catalogs = remotes.sorted().map { remote in
            RemoteCatalog(
                remoteID: remote,
                movies: movies.filter { $0.remoteID == remote },
                shows: shows.filter { $0.remoteID == remote },
                collections: collections.filter { $0.remoteID == remote },
                fetchedAt: Date(timeIntervalSince1970: 0)
            )
        }
        let merged = MovieMerger.merge(catalogs)
        let mergedShows = ShowMerger.merge(catalogs)
        return LibraryIndex(
            movies: merged.map { LibraryEntry(movie: $0, health: health) },
            shows: mergedShows.map { ShowEntry(show: $0, health: health) },
            collections: CollectionMerger.merge(catalogs, movies: merged, shows: mergedShows)
        )
    }

    static let library = SearchCatalog(index(
        movies: [matrix, amelie, spiderMan, keanu],
        shows: [exampleShow, otherShow],
        collections: [collection]
    ))
}

@Suite struct SearchTextTests {
    typealias S = SearchFixtures

    func titles(_ text: String, _ filters: LibraryFilters = LibraryFilters()) -> [String] {
        S.library.run(LibraryQuery(text: text, filters: filters)).map(\.title)
    }

    @Test func emptyTextFindsEverythingByName() {
        #expect(titles("") == ["Amélie", "Example Show", "Keanu", "The Matrix", "Other Show", "Spider-Man"])
        #expect(titles("   ") == titles(""))
    }

    @Test func caseAndAccentsAreSetAside() {
        #expect(titles("amelie") == ["Amélie"])
        #expect(titles("AMÉLIE") == ["Amélie"])
        #expect(titles("Ａｍｅｌｉｅ") == ["Amélie"])
    }

    @Test func punctuationAndSpacesDoNotMatter() {
        #expect(titles("spider man") == ["Spider-Man"])
        #expect(titles("spiderman") == ["Spider-Man"])
        #expect(titles("spider-man") == ["Spider-Man"])
    }

    @Test func findsByOriginalTitlePeopleGenresStudiosCollectionsTagsAndOverview() {
        #expect(titles("fabuleux destin") == ["Amélie"])
        #expect(titles("tautou") == ["Amélie"])
        #expect(titles("wachowski") == ["The Matrix"])
        #expect(titles("romance") == ["Amélie"])
        #expect(titles("warner") == ["The Matrix"])
        #expect(titles("collection") == ["The Matrix"])
        #expect(titles("cyberpunk") == ["The Matrix"])
        #expect(titles("radioactive") == ["Spider-Man"])
        #expect(titles("ana example") == ["Example Show"])
    }

    @Test func everyWordMustBeFoundAnywhere() {
        #expect(titles("matrix keanu") == ["The Matrix"])
        #expect(titles("keanu matrix") == ["The Matrix"])
        #expect(titles("matrix tobey").isEmpty)
        #expect(titles("science fiction") == ["Example Show", "The Matrix"])
        // A word is not found across two names.
        #expect(titles("reeves lana").count == 1)
        #expect(titles("reeveslana").isEmpty)
    }

    @Test func titlesComeFirstThenPeopleThenTheRest() {
        // Keanu is in one title and is one actor's first name.
        #expect(titles("keanu") == ["Keanu", "The Matrix"])

        let red = SearchCatalog(SearchFixtures.index(movies: [
            Fixtures.copy(Fixtures.a, "1", "Green", tmdb: "1"),
            MovieCopy(remoteID: Fixtures.a, itemID: "2", title: "Blue", tmdbID: "2",
                      metadata: CatalogMetadata(people: [PersonCredit(name: "Robert Redford", kind: .actor)])),
            MovieCopy(remoteID: Fixtures.a, itemID: "3", title: "Yellow", tmdbID: "3", overview: "A red balloon."),
            Fixtures.copy(Fixtures.a, "4", "Big Red One", tmdb: "4"),
            Fixtures.copy(Fixtures.a, "5", "Fired Up", tmdb: "5"),
            Fixtures.copy(Fixtures.a, "6", "Redemption", tmdb: "6"),
            Fixtures.copy(Fixtures.a, "7", "Red", tmdb: "7"),
        ]))
        let found = red.run(LibraryQuery(text: "red")).map(\.title)
        // Starts with it, starts a word, inside a word, a person, the overview.
        #expect(found == ["Red", "Redemption", "Big Red One", "Fired Up", "Blue", "Yellow"])
    }

    @Test func aSortStillAppliesWithinEachGroup() {
        let query = LibraryQuery(text: "action", sort: LibrarySort(.releaseDate))
        #expect(S.library.run(query).map(\.title) == ["Spider-Man", "The Matrix"])
    }
}

@Suite struct SearchFilterTests {
    typealias S = SearchFixtures

    func titles(_ filters: LibraryFilters, _ context: QueryContext = QueryContext()) -> [String] {
        S.library.run(LibraryQuery(filters: filters), context: context).map(\.title)
    }

    @Test func filmsShowsOrBoth() {
        #expect(titles(LibraryFilters(kinds: .films)) == ["Amélie", "Keanu", "The Matrix", "Spider-Man"])
        #expect(titles(LibraryFilters(kinds: .shows)) == ["Example Show", "Other Show"])
        #expect(S.library.movies(LibraryQuery()).count == 4)
        #expect(S.library.shows(LibraryQuery()).count == 2)
    }

    @Test func genresAnyOfAndExcluded() {
        #expect(titles(LibraryFilters(genres: ["COMEDY"])) == ["Amélie", "Keanu", "Other Show"])
        #expect(titles(LibraryFilters(genres: ["romance", "adventure"])) == ["Amélie", "Spider-Man"])
        #expect(titles(LibraryFilters(genres: ["Action"], excludedGenres: ["science fiction"])) == ["Spider-Man"])
        #expect(titles(LibraryFilters(excludedGenres: ["comedy", "drama"])) == ["The Matrix", "Spider-Man"])
    }

    @Test func yearsAndReleaseDates() {
        #expect(titles(LibraryFilters(years: Bounds(2000 ... 2010))) == ["Amélie", "Other Show", "Spider-Man"])
        #expect(titles(LibraryFilters(years: Bounds(2016, nil))) == ["Example Show", "Keanu"])
        let spring2001 = Bounds(S.day("2001-01-01"), S.day("2002-12-31"))
        #expect(titles(LibraryFilters(released: spring2001)) == ["Amélie", "Spider-Man"])
        // Keanu has only a year, which counts from its 1st of January.
        #expect(titles(LibraryFilters(released: Bounds(S.day("2016-01-01"), S.day("2016-01-01")))) == ["Keanu"])
    }

    @Test func scoresKeepOnlyTitlesThatHaveOne() {
        #expect(titles(LibraryFilters(minCommunityRating: 8)) == ["Example Show", "The Matrix"])
        #expect(titles(LibraryFilters(minCriticRating: 0)) == ["The Matrix", "Other Show", "Spider-Man"])
        #expect(titles(LibraryFilters(minCriticRating: 85)) == ["Spider-Man"])
    }

    @Test func ageRatings() {
        #expect(titles(LibraryFilters(ageRatings: ["r", "tv-ma"])) == ["Example Show", "The Matrix"])
        #expect(titles(LibraryFilters(ageRatings: ["PG-13"])) == ["Spider-Man"])
    }

    @Test func runtime() {
        #expect(titles(LibraryFilters(runtime: Bounds(120 * 60, 125 * 60))) == ["Amélie", "Spider-Man"])
        // A show's runtime is an episode's.
        #expect(titles(LibraryFilters(runtime: Bounds(nil, 60 * 60))) == ["Example Show", "Other Show"])
    }

    @Test func onlineNow4KAndHDR() {
        #expect(titles(LibraryFilters(availability: .onlineNow)) == ["Example Show", "Keanu", "The Matrix", "Spider-Man"])
        // A show counts its episodes' files.
        #expect(titles(LibraryFilters(only4K: true)) == ["Example Show", "The Matrix"])
        #expect(titles(LibraryFilters(onlyHDR: true)) == ["The Matrix", "Spider-Man"])
        #expect(titles(LibraryFilters(only4K: true, onlyHDR: true)) == ["The Matrix"])
    }

    @Test func personStudioAndCollection() {
        #expect(titles(LibraryFilters(person: .init(name: "keanu reeves"))) == ["The Matrix"])
        #expect(titles(LibraryFilters(person: .init(name: "Keanu Reeves", kind: .director))).isEmpty)
        #expect(titles(LibraryFilters(person: .init(name: "Sam Raimi", kind: .director))) == ["Spider-Man"])
        #expect(titles(LibraryFilters(studio: "HBO")) == ["Example Show", "Other Show"])
        #expect(titles(LibraryFilters(collection: .tmdb("2344"))) == ["The Matrix"])
    }

    @Test func favourites() {
        let now = S.day("2025-01-01")
        let context = QueryContext(history: [], favourites: [
            Favourite(id: .film(.tmdb("557")), updatedAt: now),
            Favourite(id: .show(.tmdb("2")), updatedAt: now),
            Favourite(id: .film(.tmdb("603")), updatedAt: now),
            // Taken out again later: no longer a favourite.
            Favourite(id: .film(.tmdb("603")), isFavourite: false, updatedAt: now.addingTimeInterval(60)),
        ])
        #expect(titles(LibraryFilters(favouritesOnly: true), context) == ["Other Show", "Spider-Man"])
        #expect(titles(LibraryFilters(favouritesOnly: true)).isEmpty)
    }

    @Test func watchedUnwatchedAndInProgressFromTheAppsHistory() {
        let now = S.day("2025-01-01")
        let show = ShowID.tmdb("1")
        let context = QueryContext(history: [
            WatchEntry(id: .tmdb("603"), position: 0, isPlayed: true, updatedAt: now),
            WatchEntry(id: .tmdb("557"), position: 600, updatedAt: now),
            // Put back to unplayed: counts as never watched.
            WatchEntry(id: .tmdb("194"), position: 0, isPlayed: false, updatedAt: now),
            // Every regular episode of the show; the special does not count.
            WatchEntry(id: .episode(EpisodeNumber(season: 1, episode: 1), of: show), position: 0, isPlayed: true, updatedAt: now),
            WatchEntry(id: .episode(EpisodeNumber(season: 1, episode: 2), of: show), position: 0, isPlayed: true, updatedAt: now),
            WatchEntry(id: .episode(EpisodeNumber(season: 2, episode: 1), of: show), position: 0, isPlayed: true, updatedAt: now),
            WatchEntry(id: .episode(EpisodeNumber(season: 2, episode: 2), of: show), position: 0, isPlayed: true, updatedAt: now),
        ])
        #expect(titles(LibraryFilters(watchStates: [.watched]), context) == ["Example Show", "The Matrix"])
        #expect(titles(LibraryFilters(watchStates: [.inProgress]), context) == ["Spider-Man"])
        #expect(titles(LibraryFilters(watchStates: [.unwatched]), context) == ["Amélie", "Keanu", "Other Show"])
        #expect(titles(LibraryFilters(watchStates: [.unwatched, .inProgress]), context).count == 4)

        // One episode watched: the show is in progress.
        let partly = QueryContext(history: [
            WatchEntry(id: .episode(EpisodeNumber(season: 1, episode: 1), of: show), position: 0, isPlayed: true, updatedAt: now),
        ])
        #expect(titles(LibraryFilters(kinds: .shows, watchStates: [.inProgress]), partly) == ["Example Show"])
    }

    @Test func historyIsFoundUnderAnyIDAndSettledByTheUsualRule() {
        let film = MovieCopy(remoteID: Fixtures.a, itemID: "x", title: "Two IDs", tmdbID: "9", imdbID: "tt9")
        let catalog = SearchCatalog(SearchFixtures.index(movies: [film]))
        let now = S.day("2025-01-01")
        // The app's own entry beats a newer imported one.
        let context = QueryContext(history: [
            WatchEntry(id: .imdb("tt9"), position: 0, isPlayed: true, updatedAt: now, origin: .app),
            WatchEntry(id: .tmdb("9"), position: 30, updatedAt: now.addingTimeInterval(60), origin: .imported),
        ])
        let watched = catalog.run(LibraryQuery(filters: LibraryFilters(watchStates: [.watched])), context: context)
        #expect(watched.map(\.title) == ["Two IDs"])
    }

    @Test func everyFilterTogether() {
        var filters = LibraryFilters(kinds: .films, genres: ["action"], years: Bounds(1990, 2005), minCommunityRating: 6)
        filters.availability = .onlineNow
        filters.onlyHDR = true
        #expect(titles(filters) == ["The Matrix", "Spider-Man"])
        filters.minCriticRating = 85
        #expect(titles(filters) == ["Spider-Man"])
    }
}

@Suite struct SearchSortTests {
    typealias S = SearchFixtures

    func titles(_ sort: LibrarySort, kinds: LibraryFilters.Kinds = .films, _ context: QueryContext = QueryContext()) -> [String] {
        S.library.run(LibraryQuery(filters: LibraryFilters(kinds: kinds), sort: sort), context: context).map(\.title)
    }

    @Test func byNameUsesTheSortTitle() {
        #expect(titles(LibrarySort(.name)) == ["Amélie", "Keanu", "The Matrix", "Spider-Man"])
        #expect(titles(LibrarySort(.name, ascending: false)) == ["Spider-Man", "The Matrix", "Keanu", "Amélie"])
    }

    @Test func numbersInNamesSortByValue() {
        let catalog = SearchCatalog(S.index(movies: [
            Fixtures.copy(Fixtures.a, "1", "10 Things", tmdb: "1"),
            Fixtures.copy(Fixtures.a, "2", "2 Fast", tmdb: "2"),
            Fixtures.copy(Fixtures.a, "3", "Élan", tmdb: "3"),
            Fixtures.copy(Fixtures.a, "4", "Echo", tmdb: "4"),
        ]))
        #expect(catalog.run(LibraryQuery()).map(\.title) == ["2 Fast", "10 Things", "Echo", "Élan"])
    }

    @Test func byDatesAndScoresWithMissingValuesLast() {
        // Keanu has no release date but a year; nothing else is missing.
        #expect(titles(LibrarySort(.releaseDate)) == ["Keanu", "Spider-Man", "Amélie", "The Matrix"])
        #expect(titles(LibrarySort(.releaseDate, ascending: true)) == ["The Matrix", "Amélie", "Spider-Man", "Keanu"])
        // Keanu has no date added, no scores, no rating and no runtime: last
        // whichever the direction.
        #expect(titles(LibrarySort(.dateAdded)) == ["Amélie", "The Matrix", "Spider-Man", "Keanu"])
        #expect(titles(LibrarySort(.dateAdded, ascending: true)) == ["Spider-Man", "The Matrix", "Amélie", "Keanu"])
        #expect(titles(LibrarySort(.communityRating)) == ["The Matrix", "Amélie", "Spider-Man", "Keanu"])
        #expect(titles(LibrarySort(.communityRating, ascending: true)) == ["Spider-Man", "Amélie", "The Matrix", "Keanu"])
        // Two titles with no critics' score: last, in name order.
        #expect(titles(LibrarySort(.criticRating)) == ["Spider-Man", "The Matrix", "Amélie", "Keanu"])
        #expect(titles(LibrarySort(.criticRating, ascending: true)) == ["The Matrix", "Spider-Man", "Amélie", "Keanu"])
        #expect(titles(LibrarySort(.runtime)) == ["Spider-Man", "Amélie", "The Matrix", "Keanu"])
        #expect(titles(LibrarySort(.runtime, ascending: false)) == ["The Matrix", "Amélie", "Spider-Man", "Keanu"])
    }

    @Test func byAgeRatingAcrossCountries() {
        // FR-12 < PG-13 < R; TV-PG < FR-12 and TV-MA == R.
        #expect(titles(LibrarySort(.ageRating)) == ["Amélie", "Spider-Man", "The Matrix", "Keanu"])
        #expect(titles(LibrarySort(.ageRating, ascending: false)) == ["The Matrix", "Spider-Man", "Amélie", "Keanu"])
        #expect(titles(LibrarySort(.ageRating), kinds: .both) == [
            "Other Show", "Amélie", "Spider-Man", "Example Show", "The Matrix", "Keanu",
        ])
    }

    @Test func equalValuesAreInNameOrder() {
        let catalog = SearchCatalog(S.index(movies: [
            MovieCopy(remoteID: Fixtures.a, itemID: "1", title: "B", tmdbID: "1", metadata: CatalogMetadata(communityRating: 7)),
            MovieCopy(remoteID: Fixtures.a, itemID: "2", title: "A", tmdbID: "2", metadata: CatalogMetadata(communityRating: 7)),
            MovieCopy(remoteID: Fixtures.a, itemID: "3", title: "C", tmdbID: "3", metadata: CatalogMetadata(communityRating: 7)),
        ]))
        for ascending in [true, false] {
            let query = LibraryQuery(sort: LibrarySort(.communityRating, ascending: ascending))
            #expect(catalog.run(query).map(\.title) == ["A", "B", "C"])
        }
    }

    @Test func byDatePlayedAndPlayCountFromTheAppsHistory() {
        let show = ShowID.tmdb("1")
        let context = QueryContext(history: [
            WatchEntry(id: .tmdb("603"), position: 0, isPlayed: true, updatedAt: S.day("2025-01-01")),
            WatchEntry(id: .tmdb("557"), position: 600, updatedAt: S.day("2025-03-01")),
            WatchEntry(id: .episode(EpisodeNumber(season: 1, episode: 1), of: show), position: 0, isPlayed: true, updatedAt: S.day("2025-02-01")),
            WatchEntry(id: .episode(EpisodeNumber(season: 1, episode: 2), of: show), position: 0, isPlayed: true, updatedAt: S.day("2025-02-02")),
        ])
        #expect(titles(LibrarySort(.datePlayed), kinds: .both, context) == [
            "Spider-Man", "Example Show", "The Matrix", "Amélie", "Keanu", "Other Show",
        ])
        #expect(titles(LibrarySort(.datePlayed, ascending: true), kinds: .both, context).prefix(3) == [
            "The Matrix", "Example Show", "Spider-Man",
        ])
        // Two episodes played, one film; a film started counts 0.
        #expect(titles(LibrarySort(.playCount), kinds: .both, context).prefix(2) == ["Example Show", "The Matrix"])
    }

    @Test func randomIsStableForASeedAndChangesWithIt() {
        let films = (1 ... 40).map { Fixtures.copy(Fixtures.a, "\($0)", "Film \($0)", tmdb: "\($0)") }
        let catalog = SearchCatalog(S.index(movies: films))
        let query = LibraryQuery(sort: LibrarySort(.random))
        let first = catalog.run(query, context: QueryContext(randomSeed: 7)).map(\.title)
        let again = catalog.run(query, context: QueryContext(randomSeed: 7)).map(\.title)
        let other = catalog.run(query, context: QueryContext(randomSeed: 8)).map(\.title)
        let byName = catalog.run(LibraryQuery()).map(\.title)
        #expect(first == again)
        #expect(first != other)
        #expect(first != byName)
        #expect(Set(first) == Set(byName))
        // The same numbers on every run, not Swift's per-process hashing.
        #expect(Title.shuffle("m tmdb:1", seed: 7) == Title.shuffle("m tmdb:1", seed: 7))
    }

    @Test func fieldsStartInTheirUsualDirection() {
        #expect(LibrarySort(.name).ascending)
        #expect(!LibrarySort(.dateAdded).ascending)
        #expect(!LibrarySort(.communityRating).ascending)
        #expect(LibrarySort(.runtime).ascending)
        #expect(LibrarySort(.dateAdded, ascending: true).ascending)
    }
}

@Suite struct SearchQueryValueTests {
    @Test func aQueryRoundTripsThroughJSON() throws {
        var query = LibraryQuery(text: "keanu", sort: LibrarySort(.dateAdded))
        query.filters = LibraryFilters(
            kinds: .films, genres: ["Action"], excludedGenres: ["Horror"], years: Bounds(1990, 2000),
            released: Bounds(Date(timeIntervalSince1970: 0), nil), minCommunityRating: 7, minCriticRating: 50,
            ageRatings: ["R"], runtime: Bounds(nil, 7200), watchStates: [.unwatched, .inProgress],
            favouritesOnly: true, availability: .onlineNow, only4K: true, onlyHDR: true,
            person: .init(name: "Keanu Reeves", kind: .actor), studio: "Warner", collection: .tmdb("2344")
        )
        let data = try JSONEncoder().encode(query)
        #expect(try JSONDecoder().decode(LibraryQuery.self, from: data) == query)
    }

    @Test func aSavedQueryMissingFieldsReadsAsUnset() throws {
        let empty = try JSONDecoder().decode(LibraryQuery.self, from: Data("{}".utf8))
        #expect(empty == LibraryQuery())
        let partial = try JSONDecoder().decode(LibraryQuery.self, from: Data(#"{"filters":{"only4K":true}}"#.utf8))
        #expect(partial.filters.only4K)
        #expect(partial.filters.kinds == .both)
    }

    @Test func ageRatingsReadAsTheYoungestAge() {
        #expect(AgeRating.minimumAge("G") == 0)
        #expect(AgeRating.minimumAge("tv-y7") == 7)
        #expect(AgeRating.minimumAge("PG-13") == 13)
        #expect(AgeRating.minimumAge("US-PG-13") == 13)
        #expect(AgeRating.minimumAge("TV-MA") == 17)
        #expect(AgeRating.minimumAge("FSK-16") == 16)
        #expect(AgeRating.minimumAge("DE-16") == 16)
        #expect(AgeRating.minimumAge("12A") == 12)
        #expect(AgeRating.minimumAge("GB-15") == 15)
        #expect(AgeRating.minimumAge("NR") == nil)
        #expect(AgeRating.minimumAge("Not Rated") == nil)
        #expect(AgeRating.minimumAge("Approved") == nil)
    }

    @Test func searchTextFoldsAndSplits() {
        #expect(SearchText.normalized("  Le Fabuleux Destin d'Amélie  ") == "le fabuleux destin d amelie")
        #expect(SearchText.normalized("Spider-Man: No Way Home") == "spider man no way home")
        #expect(SearchText.words("Ｓｐｉｄｅｒ--MAN").map { String(decoding: $0, as: UTF8.self) } == ["spider", "man"])
        #expect(SortTitle.make("2 Fast") < SortTitle.make("10 Things"))
    }
}
