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
import Testing

@Suite struct MetadataTests {
    typealias F = Fixtures

    static func day(_ text: String) -> Date {
        try! Date("\(text)T00:00:00Z", strategy: .iso8601)
    }

    static func film(
        _ remote: RemoteID,
        _ item: String,
        _ title: String,
        tmdb: String? = nil,
        year: Int? = nil,
        collection: String? = nil,
        _ metadata: CatalogMetadata = CatalogMetadata()
    ) -> MovieCopy {
        MovieCopy(remoteID: remote, itemID: item, title: title, year: year, tmdbID: tmdb, tmdbCollectionID: collection, metadata: metadata)
    }

    static func merged(_ copies: [MovieCopy]) -> MergedMovie {
        let catalogs = Dictionary(grouping: copies, by: \.remoteID).map { F.catalog($0.key, $0.value) }
        return MovieMerger.merge(catalogs)[0]
    }

    // MARK: Merge rules

    @Test func genresAndStudiosAreAUnionMatchedWithoutCaseOrAccents() {
        let movie = Self.merged([
            Self.film(F.a, "a1", "Film", tmdb: "1", CatalogMetadata(genres: ["Sci-Fi", "Drama"], studios: ["Studio One"])),
            Self.film(F.b, "b1", "Film", tmdb: "1", CatalogMetadata(genres: ["drama", "sci-fi ", "Comédie"], studios: ["STUDIO  ONE", "Two"])),
            Self.film(F.c, "c1", "Film", tmdb: "1", CatalogMetadata(genres: ["Comedie"])),
        ])
        // The first spelling met is kept, in the order first seen.
        #expect(movie.metadata.genres == ["Sci-Fi", "Drama", "Comédie"])
        #expect(movie.metadata.studios == ["Studio One", "Two"])
        #expect(movie.metadata.hasGenre("SCI-FI"))
        #expect(movie.metadata.hasGenre("comedie"))
    }

    @Test func peopleMatchByNameAndKindAndKeepEveryServersID() {
        let movie = Self.merged([
            Self.film(F.a, "a1", "Film", tmdb: "1", CatalogMetadata(people: [
                PersonCredit(name: "Ana Example", kind: .actor, role: "Hero", personID: "pa1"),
                PersonCredit(name: "Ana Example", kind: .director, personID: "pa1"),
                PersonCredit(name: "Ben Sample", kind: .actor, role: nil, personID: "pa2", imageTag: "ta2"),
            ])),
            Self.film(F.b, "b1", "Film", tmdb: "1", CatalogMetadata(people: [
                PersonCredit(name: "ana example", kind: .actor, role: "Hero (voice)", personID: "pb1", imageTag: "tb1"),
                PersonCredit(name: "Ben Sample", kind: .actor, role: "Sidekick", personID: "pb2"),
                PersonCredit(name: "Cleo Third", kind: .writer, personID: "pb3"),
            ])),
        ])
        let people = movie.metadata.people
        #expect(people.map(\.name) == ["Ana Example", "Ana Example", "Ben Sample", "Cleo Third"])
        #expect(people.map(\.kind) == [.actor, .director, .actor, .writer])
        // The first role given is kept; a copy with none takes a later one.
        #expect(people[0].role == "Hero")
        #expect(people[2].role == "Sidekick")
        // Each remote's person, the one with a picture first.
        #expect(people[0].copies == [
            PersonCopy(remoteID: F.b, personID: "pb1", imageTag: "tb1"),
            PersonCopy(remoteID: F.a, personID: "pa1", imageTag: nil),
        ])
        #expect(people[2].copies.map(\.remoteID) == [F.a, F.b])
        #expect(movie.metadata.people(.actor).count == 2)
        #expect(movie.metadata.credits("ANA EXAMPLE", as: .director))
        #expect(!movie.metadata.credits("Cleo Third", as: .actor))
    }

    @Test func theAgeRatingIsTheOneMostCopiesGive() {
        #expect(MergedMetadata.merge([
            (F.a, CatalogMetadata(officialRating: "PG-13")),
            (F.b, CatalogMetadata(officialRating: "R")),
            (F.c, CatalogMetadata(officialRating: "r")),
        ]).officialRating == "R")
        // On a tie, the first copy's.
        #expect(MergedMetadata.merge([
            (F.a, CatalogMetadata(officialRating: "PG-13")),
            (F.b, CatalogMetadata(officialRating: "R")),
        ]).officialRating == "PG-13")
        // "Not rated" loses to any rating, and stays when nothing else is given.
        #expect(MergedMetadata.merge([
            (F.a, CatalogMetadata(officialRating: "NR")),
            (F.b, CatalogMetadata(officialRating: "Not Rated")),
            (F.c, CatalogMetadata(officialRating: "TV-14")),
        ]).officialRating == "TV-14")
        #expect(MergedMetadata.merge([(F.a, CatalogMetadata(officialRating: "NR")), (F.b, CatalogMetadata())]).officialRating == "NR")
    }

    @Test func scoresAreTheAverageOfTheCopiesThatHaveOne() {
        let merged = MergedMetadata.merge([
            (F.a, CatalogMetadata(communityRating: 7, criticRating: 80)),
            (F.b, CatalogMetadata(communityRating: 8)),
            (F.c, CatalogMetadata()),
        ])
        #expect(merged.communityRating == 7.5)
        #expect(merged.criticRating == 80)
        #expect(MergedMetadata.merge([(F.a, CatalogMetadata())]).communityRating == nil)
    }

    @Test func dateAddedIsTheEarliestAndReleaseDateTheOneMostCopiesGive() {
        let merged = MergedMetadata.merge([
            (F.a, CatalogMetadata(dateAdded: Self.day("2026-03-01"), releaseDate: Self.day("2001-05-04"))),
            (F.b, CatalogMetadata(dateAdded: Self.day("2025-01-01"), releaseDate: Self.day("2001-05-04").addingTimeInterval(5 * 3600))),
            (F.c, CatalogMetadata(dateAdded: Self.day("2026-12-01"), releaseDate: Self.day("2000-01-01"))),
        ])
        #expect(merged.dateAdded == Self.day("2025-01-01"))
        // Two copies give the same day, at different hours.
        #expect(merged.releaseDate == Self.day("2001-05-04"))
        // No day given more than another: the earliest.
        let split = MergedMetadata.merge([
            (F.a, CatalogMetadata(releaseDate: Self.day("2001-05-04"))),
            (F.b, CatalogMetadata(releaseDate: Self.day("2001-05-01"))),
        ])
        #expect(split.releaseDate == Self.day("2001-05-01"))
    }

    @Test func aFilmsPictureIsTheBestOfItsFiles() {
        var copy = Self.film(F.a, "a1", "Film", tmdb: "1")
        copy.sources = [
            .init(id: "s1", video: VideoInfo(width: 1920, height: 800, range: "SDR", rangeType: "SDR")),
            .init(id: "s2", video: VideoInfo(width: 3840, height: 1600, range: "HDR", rangeType: "DOVIWithHDR10")),
        ]
        let video = Self.merged([copy, Self.film(F.b, "b1", "Film", tmdb: "1")]).video
        #expect(video.width == 3840)
        #expect(video.hasHDR)
        #expect(video.has4K)
        #expect(VideoInfo(rangeType: "HLG").isHDR)
        #expect(!VideoInfo(range: "SDR", rangeType: "SDR").isHDR)
        #expect(!VideoInfo(width: 1920, height: 1080).is4K)
    }

    @Test func aShowsEpisodesCountFromTheirFirstFile() {
        func episode(_ remote: RemoteID, _ item: String, _ number: Int, added: String) -> EpisodeCopy {
            EpisodeCopy(remoteID: remote, itemID: item, title: "E\(number)", season: 1, episode: number, dateAdded: Self.day(added))
        }
        let shows = ShowMerger.merge([
            RemoteCatalog(remoteID: F.a, movies: [], shows: [ShowCopy(
                remoteID: F.a, itemID: "sa", title: "Show", tmdbID: "9", runtime: 1800,
                episodes: [episode(F.a, "a1", 1, added: "2026-01-01"), episode(F.a, "a2", 2, added: "2026-02-01")],
                metadata: CatalogMetadata(genres: ["Drama"], dateAdded: Self.day("2026-01-01"))
            )], fetchedAt: .distantPast),
            RemoteCatalog(remoteID: F.b, movies: [], shows: [ShowCopy(
                remoteID: F.b, itemID: "sb", title: "Show", tmdbID: "9",
                // Episode 2 arriving here later is not new; episode 3 is.
                episodes: [episode(F.b, "b2", 2, added: "2026-06-01"), episode(F.b, "b3", 3, added: "2026-05-01")],
                metadata: CatalogMetadata(genres: ["Mystery"], dateAdded: Self.day("2026-05-01"))
            )], fetchedAt: .distantPast),
        ])
        let show = shows[0]
        #expect(show.metadata.genres == ["Drama", "Mystery"])
        #expect(show.metadata.dateAdded == Self.day("2026-01-01"))
        #expect(show.runtime == 1800)
        #expect(show.episode(EpisodeNumber(season: 1, episode: 2))?.dateAdded == Self.day("2026-02-01"))
        #expect(show.latestEpisodeAdded == Self.day("2026-05-01"))
    }

    // MARK: Collections

    @Test func collectionsMatchByTMDBIDElseByName() {
        let catalogs = [
            RemoteCatalog(
                remoteID: F.a,
                movies: [Self.film(F.a, "a1", "Part One", tmdb: "1", year: 2001), Self.film(F.a, "a2", "Part Two", tmdb: "2", year: 2003)],
                collections: [
                    CollectionCopy(remoteID: F.a, itemID: "ca", name: "The Saga", tmdbID: "100", memberItemIDs: ["a2", "a1"]),
                    CollectionCopy(remoteID: F.a, itemID: "cx", name: "Favourites", memberItemIDs: ["a1"]),
                ],
                fetchedAt: .distantPast
            ),
            RemoteCatalog(
                remoteID: F.b,
                // Part Three is on a server with no collection, but carries
                // the collection's TMDB ID.
                movies: [Self.film(F.b, "b1", "Part One", tmdb: "1", year: 2001),
                         Self.film(F.b, "b3", "Part Three", tmdb: "3", year: 2005, collection: "100")],
                collections: [
                    // No TMDB ID, but the same name as one that has it.
                    CollectionCopy(remoteID: F.b, itemID: "cb", name: "the saga", memberItemIDs: ["b1"]),
                    CollectionCopy(remoteID: F.b, itemID: "cy", name: "favourites", memberItemIDs: []),
                ],
                fetchedAt: .distantPast
            ),
        ]
        let movies = MovieMerger.merge(catalogs)
        let collections = CollectionMerger.merge(catalogs, movies: movies, shows: [])
        #expect(collections.map(\.id) == [.name("Favourites"), .tmdb("100")])
        let saga = collections[1]
        #expect(saga.name == "The Saga")
        #expect(saga.copies.map(\.itemID) == ["ca", "cb"])
        // Members are merged films, by year.
        #expect(saga.movieIDs == [.tmdb("1"), .tmdb("2"), .tmdb("3")])
        #expect(collections[0].copies.count == 2)
        #expect(collections[0].movieIDs == [.tmdb("1")])
    }

    @Test func filmsSharingACollectionNoServerMadeMakeAnUnnamedOne() {
        let catalogs = [F.catalog(F.a, [
            Self.film(F.a, "a1", "One", tmdb: "1", year: 1990, collection: "200"),
            Self.film(F.a, "a2", "Two", tmdb: "2", year: 1992, collection: "200"),
            Self.film(F.a, "a3", "Alone", tmdb: "3", collection: "300"),
        ])]
        let collections = CollectionMerger.merge(catalogs, movies: MovieMerger.merge(catalogs), shows: [])
        #expect(collections.count == 1)
        #expect(collections[0].name == nil)
        #expect(collections[0].id == .tmdb("200"))
        #expect(collections[0].movieIDs == [.tmdb("1"), .tmdb("2")])
    }

    // MARK: The index

    @Test func theIndexGroupsByGenrePersonAndDateAdded() {
        let catalogs = [
            F.catalog(F.a, [
                Self.film(F.a, "a1", "Alpha", tmdb: "1", year: 2001, CatalogMetadata(
                    genres: ["Drama"], people: [PersonCredit(name: "Ana Example", kind: .actor, personID: "p1")],
                    dateAdded: Self.day("2026-01-01")
                )),
                Self.film(F.a, "a2", "Beta", tmdb: "2", year: 2010, CatalogMetadata(
                    genres: ["drama", "Comedy"], people: [PersonCredit(name: "Ana Example", kind: .director, personID: "p1", imageTag: "t1")],
                    dateAdded: Self.day("2026-03-01")
                )),
                Self.film(F.a, "a3", "Gamma", tmdb: "3"),
            ]),
            F.catalog(F.b, [
                Self.film(F.b, "b1", "Alpha", tmdb: "1", CatalogMetadata(dateAdded: Self.day("2026-06-01"))),
            ]),
        ]
        let movies = MovieMerger.merge(catalogs)
        let index = LibraryIndex(
            movies: movies.map { LibraryEntry(movie: $0, health: [:]) }, shows: [],
            collections: CollectionMerger.merge(catalogs, movies: movies, shows: [])
        )
        #expect(index.genres.map(\.name) == ["Comedy", "Drama"])
        #expect(index.genres.map(\.movieCount) == [1, 2])
        #expect(index.movies(inGenre: "DRAMA").map(\.movie.title) == ["Alpha", "Beta"])
        // Newest first, as any kind or as one.
        #expect(index.movies(with: "ana example").map(\.movie.title) == ["Beta", "Alpha"])
        #expect(index.movies(with: "Ana Example", as: .actor).map(\.movie.title) == ["Alpha"])
        #expect(index.copies(of: "Ana Example") == [
            PersonCopy(remoteID: F.a, personID: "p1", imageTag: "t1"),
            PersonCopy(remoteID: F.a, personID: "p1", imageTag: nil),
        ])
        // Alpha arrived on b later, which does not make it new.
        #expect(index.recentlyAddedMovies().map(\.movie.title) == ["Beta", "Alpha"])
        #expect(index.recentlyAddedMovies(limit: 1).map(\.movie.title) == ["Beta"])
    }

    // MARK: The cache

    @Test func metadataSurvivesTheCache() async throws {
        let directory = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var film = Self.film(F.a, "a1", "Film", tmdb: "1", collection: "100", CatalogMetadata(
            genres: ["Drama"], people: [PersonCredit(name: "Ana", kind: .actor, role: "Hero", personID: "p", imageTag: "t")],
            studios: ["S"], tags: ["t"], officialRating: "R", communityRating: 7.1, criticRating: 90,
            dateAdded: Self.day("2026-01-01"), releaseDate: Self.day("2001-01-01")
        ))
        film.sources = [.init(id: "s", video: VideoInfo(width: 3840, height: 2160, range: "HDR", rangeType: "HDR10"))]
        let catalog = RemoteCatalog(
            remoteID: F.a, movies: [film],
            collections: [CollectionCopy(remoteID: F.a, itemID: "c", name: "Saga", tmdbID: "100", memberItemIDs: ["a1"])],
            fetchedAt: .distantPast
        )
        try await CatalogCache(directory: directory).save(catalog)
        #expect(await CatalogCache(directory: directory).catalogs == [catalog])
    }

    @Test func aCacheOfTheOldFormatIsNotRead() async throws {
        let directory = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A file as version 1 wrote it: films with no metadata.
        let old = """
        {"version":1,"catalog":{"remoteID":"server-a-user","fetchedAt":0,"shows":[],
        "movies":[{"id":{"remoteID":"server-a-user","itemID":"a1"},"title":"Film","sortTitle":"film","sources":[]}]}}
        """
        try Data(old.utf8).write(to: directory.appending(path: "server-a-user.json"))
        #expect(await CatalogCache(directory: directory).catalogs.isEmpty)
    }
}
