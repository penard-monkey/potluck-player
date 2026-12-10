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
import Testing
import WatchHistory

/// Queries against a made-up library of 5,000 titles (4,000 films on three
/// remotes, 1,000 shows of 20 episodes), with as much metadata as a real
/// one. Prints how long each takes; `swift test -c release --filter
/// SearchPerformance` gives the numbers an app build would see.
@Suite struct SearchPerformanceTests {
    static let words = """
    river night last house storm city girl war king dark love road star blood summer dream ghost iron winter \
    secret island empire shadow fire glass moon silent golden wild lost broken heart little ocean stone
    """.split(separator: " ").map(String.init)
    static let genres = ["Action", "Adventure", "Animation", "Comedy", "Crime", "Documentary", "Drama", "Family",
                         "Fantasy", "History", "Horror", "Music", "Mystery", "Romance", "Science Fiction", "Thriller",
                         "War", "Western"]
    static let ratings = ["G", "PG", "PG-13", "R", "NC-17", "TV-PG", "TV-14", "TV-MA", "NR", "FSK-16"]

    static func library() -> SearchCatalog {
        var seed: UInt64 = 42
        func next() -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(truncatingIfNeeded: seed >> 33)
        }
        func pick<T>(_ list: [T]) -> T { list[next() % list.count] }
        func phrase(_ count: Int) -> String { (0 ..< count).map { _ in pick(words) }.joined(separator: " ") }
        func metadata() -> CatalogMetadata {
            CatalogMetadata(
                originalTitle: next() % 5 == 0 ? phrase(3) : nil,
                genres: (0 ..< 3).map { _ in pick(genres) },
                people: (0 ..< 15).map { n in
                    PersonCredit(name: "\(pick(words).capitalized) \(pick(words).capitalized)son", kind: n < 12 ? .actor : .director)
                },
                studios: ["\(pick(words).capitalized) Pictures"],
                tags: [pick(words)],
                officialRating: pick(ratings),
                communityRating: next() % 10 == 0 ? nil : Double(next() % 100) / 10,
                criticRating: next() % 3 == 0 ? nil : Double(next() % 100),
                dateAdded: Date(timeIntervalSince1970: Double(1_600_000_000 + next() % 100_000_000)),
                releaseDate: Date(timeIntervalSince1970: Double(next() % 1_700_000_000))
            )
        }
        let remotes = [Fixtures.a, Fixtures.b, Fixtures.c]
        var movies: [RemoteID: [MovieCopy]] = [:]
        for n in 0 ..< 4000 {
            let remote = remotes[n % 3]
            let width = [1920, 3840, 1280][next() % 3]
            movies[remote, default: []].append(MovieCopy(
                remoteID: remote, itemID: "m\(n)", title: phrase(1 + next() % 4).capitalized, year: 1950 + next() % 75,
                tmdbID: "\(n)", runtime: Double(80 + next() % 100) * 60, overview: phrase(60),
                sources: [MovieCopy.Source(id: "s\(n)", video: VideoInfo(width: width, height: width / 2, range: next() % 4 == 0 ? "HDR" : "SDR"))],
                metadata: metadata()
            ))
        }
        var shows: [RemoteID: [ShowCopy]] = [:]
        for n in 0 ..< 1000 {
            let remote = remotes[n % 3]
            shows[remote, default: []].append(ShowCopy(
                remoteID: remote, itemID: "s\(n)", title: phrase(1 + next() % 3).capitalized, year: 1990 + next() % 35,
                tmdbID: "\(n)", overview: phrase(50), runtime: Double(20 + next() % 40) * 60,
                episodes: (0 ..< 20).map { e in
                    EpisodeCopy(remoteID: remote, itemID: "s\(n)e\(e)", title: phrase(2), season: 1 + e / 10, episode: 1 + e % 10,
                                sources: [MovieCopy.Source(id: "s\(n)e\(e)", video: VideoInfo(width: 1920, height: 1080))])
                },
                metadata: metadata()
            ))
        }
        let catalogs = remotes.map {
            RemoteCatalog(remoteID: $0, movies: movies[$0] ?? [], shows: shows[$0] ?? [], fetchedAt: Date(timeIntervalSince1970: 0))
        }
        let health: HealthSnapshot = [Fixtures.a: .online(responseTime: .milliseconds(5)), Fixtures.b: .offline(lastSeen: nil),
                                      Fixtures.c: .online(responseTime: .milliseconds(9))]
        let mergedMovies = MovieMerger.merge(catalogs)
        let mergedShows = ShowMerger.merge(catalogs)
        let index = LibraryIndex(
            movies: mergedMovies.map { LibraryEntry(movie: $0, health: health) },
            shows: mergedShows.map { ShowEntry(show: $0, health: health) },
            collections: CollectionMerger.merge(catalogs, movies: mergedMovies, shows: mergedShows)
        )
        return SearchCatalog(index)
    }

    static func milliseconds(_ work: () -> Void) -> Double {
        let clock = ContinuousClock()
        let elapsed = clock.measure(work)
        return Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000
    }

    @Test func queriesOnFiveThousandTitles() {
        var catalog: SearchCatalog!
        let build = Self.milliseconds { catalog = Self.library() }
        print("Search: made-up library and its catalog built in \(Int(build)) ms")
        let prepare = Self.milliseconds { _ = SearchCatalog(catalog.index) }
        print("Search: SearchCatalog of \(catalog.index.movies.count + catalog.index.shows.count) titles prepared in \(String(format: "%.1f", prepare)) ms")

        // A history of 2,000 films and 5,000 episodes.
        var history: [WatchEntry] = []
        for (n, entry) in catalog.index.movies.prefix(2000).enumerated() {
            history.append(WatchEntry(id: entry.id, position: n % 3 == 0 ? 600 : 0, isPlayed: n % 3 != 0, updatedAt: Date(timeIntervalSince1970: Double(n))))
        }
        for show in catalog.index.shows.prefix(500) {
            for episode in show.episodes.prefix(10) {
                history.append(WatchEntry(id: episode.id, position: 0, isPlayed: true, updatedAt: Date(timeIntervalSince1970: 5)))
            }
        }
        let context = QueryContext(history: history, randomSeed: 3)

        let queries: [(String, LibraryQuery)] = [
            ("everything by name", LibraryQuery()),
            ("one word", LibraryQuery(text: "storm")),
            ("two letters", LibraryQuery(text: "ri")),
            ("three words", LibraryQuery(text: "dark river son")),
            ("nothing found", LibraryQuery(text: "zzzz")),
            ("genre + score + online, by date added", LibraryQuery(
                filters: LibraryFilters(genres: ["Drama", "Thriller"], minCommunityRating: 6, availability: .onlineNow),
                sort: LibrarySort(.dateAdded)
            )),
            ("unwatched films, by community score", LibraryQuery(
                filters: LibraryFilters(kinds: .films, watchStates: [.unwatched]), sort: LibrarySort(.communityRating)
            )),
            ("everything by date played", LibraryQuery(sort: LibrarySort(.datePlayed))),
            ("everything at random", LibraryQuery(sort: LibrarySort(.random))),
            ("words + every filter", LibraryQuery(
                text: "night",
                filters: LibraryFilters(
                    kinds: .both, genres: ["Drama"], excludedGenres: ["Horror"], years: Bounds(1960, 2020),
                    minCommunityRating: 3, ageRatings: ["R", "TV-MA", "PG-13"], runtime: Bounds(nil, 200 * 60),
                    watchStates: [.unwatched, .inProgress], availability: .onlineNow
                ),
                sort: LibrarySort(.releaseDate)
            )),
        ]
        var slowest = 0.0
        for (name, query) in queries {
            var count = 0
            // The best of five, so a busy moment on the machine does not count.
            let time = (0 ..< 5).map { _ in Self.milliseconds { count = catalog.run(query, context: context).count } }.min()!
            slowest = max(slowest, time)
            print("Search: \(name): \(count) titles in \(String(format: "%.1f", time)) ms")
        }
        // Generous, for a debug build on a busy shared machine; the target
        // is well under 50 ms in the app's build.
        #expect(slowest < 500)
    }
}
