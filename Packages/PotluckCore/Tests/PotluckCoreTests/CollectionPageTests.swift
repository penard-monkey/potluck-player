// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Downloads
import Foundation
import HealthChecks
import Merging
import Remotes
import Search
import Testing
import WatchHistory

/// A collection's page: the film to play next, the summary, the downloads
/// and finding it by name.
@Suite struct CollectionPageTests {
    typealias F = Fixtures

    /// Three films in a collection on server a, the third on b too, and
    /// one more on b alone with no length.
    private static func collection(aOnline: Bool = true, bOnline: Bool = true, downloaded: Set<MovieID> = []) -> LibraryIndex.Collection {
        index(aOnline: aOnline, bOnline: bOnline, downloaded: downloaded).collections[0]
    }

    private static func index(aOnline: Bool = true, bOnline: Bool = true, downloaded: Set<MovieID> = []) -> LibraryIndex {
        func film(_ remote: RemoteID, _ number: Int, runtime: TimeInterval? = 600) -> MovieCopy {
            var copy = F.copy(remote, "\(remote)-\(number)", "Part \(number)", year: 2000 + number, tmdb: "\(number)", imdb: "tt\(number)", runtime: runtime)
            copy.sources = [MovieCopy.Source(id: "s\(number)", container: "mkv", sizeInBytes: 40_000_000, video: VideoInfo(width: 3840, height: 2160))]
            return copy
        }
        let catalogs = [
            RemoteCatalog(
                remoteID: F.a, movies: [film(F.a, 3), film(F.a, 1), film(F.a, 2)],
                collections: [
                    CollectionCopy(remoteID: F.a, itemID: "box", name: "The Saga", tmdbID: "100", memberItemIDs: ["\(F.a)-1", "\(F.a)-2", "\(F.a)-3"]),
                ],
                fetchedAt: Date(timeIntervalSince1970: 0)
            ),
            RemoteCatalog(
                remoteID: F.b, movies: [film(F.b, 3), film(F.b, 4, runtime: nil)],
                collections: [
                    CollectionCopy(remoteID: F.b, itemID: "box", name: "Saga", tmdbID: "100", overview: "Four parts.", memberItemIDs: ["\(F.b)-3", "\(F.b)-4"]),
                ],
                fetchedAt: Date(timeIntervalSince1970: 0)
            ),
        ]
        let health: HealthSnapshot = [
            F.a: aOnline ? F.online(5) : .offline(lastSeen: nil), F.b: bOnline ? F.online(20) : .offline(lastSeen: nil),
        ]
        let movies = MovieMerger.merge(catalogs)
        return LibraryIndex(
            movies: movies.map { LibraryEntry(movie: $0, health: health, downloaded: downloaded) }, shows: [],
            collections: CollectionMerger.merge(catalogs, movies: movies, shows: [])
        )
    }

    private static func entry(_ number: Int, position: TimeInterval = 0, played: Bool = false, at seconds: TimeInterval = 0) -> WatchEntry {
        WatchEntry(id: .tmdb("\(number)"), position: position, duration: 600, isPlayed: played, updatedAt: Date(timeIntervalSince1970: seconds))
    }

    private static func summary(_ entries: [WatchEntry], of collection: LibraryIndex.Collection = collection()) -> CollectionSummary {
        CollectionSummary(of: collection.movies) { movie in entries.first { movie.allIDs.contains($0.id) } }
    }

    // MARK: The film to play next

    @Test func nothingWatchedStartsWithTheFirstFilm() {
        let summary = Self.summary([])
        #expect(summary.next?.film.id == .tmdb("1"))
        #expect(summary.next?.number == 1)
        #expect(summary.next?.kind == .play)
        #expect(!summary.isWatched)
    }

    @Test func nextIsTheFirstFilmNotWatchedInTheCollectionsOrder() {
        // The third was watched on its own: the second is still next.
        let summary = Self.summary([Self.entry(1, played: true, at: 1), Self.entry(3, played: true, at: 9)])
        #expect(summary.next?.number == 2)
        #expect(summary.next?.kind == .play)
        #expect(summary.watchedCount == 2)
    }

    @Test func aFilmStoppedPartwayComesFirstTheLatestOfSeveral() {
        let summary = Self.summary([
            Self.entry(2, position: 60, at: 5), Self.entry(3, position: 90, at: 8), Self.entry(4, position: 30, at: 2),
        ])
        #expect(summary.next?.number == 3)
        #expect(summary.next?.kind == .resume)
        #expect(summary.next?.position == 90)
    }

    @Test func allWatchedStartsOver() {
        let summary = Self.summary((1 ... 4).map { Self.entry($0, played: true, at: Double($0)) })
        #expect(summary.isWatched)
        #expect(summary.next?.number == 1)
        #expect(summary.next?.kind == .again)
        #expect(summary.next?.position == 0)
    }

    @Test func aWatchedFilmStoppedPartwayAgainIsResumed() {
        let all = Self.summary((1 ... 4).map { Self.entry($0, position: $0 == 2 ? 50 : 0, played: true, at: Double($0)) })
        #expect(all.isWatched)
        #expect(all.watchedCount == 4)
        #expect(all.next?.number == 2)
        #expect(all.next?.kind == .resume)
        #expect(all.next?.position == 50)
        // Also before a film not watched yet, and the latest of several.
        let some = Self.summary([
            Self.entry(1, position: 20, played: true, at: 3), Self.entry(2, position: 40, at: 5), Self.entry(3, position: 60, played: true, at: 9),
        ])
        #expect(some.next?.number == 3)
        #expect(some.next?.kind == .resume)
        #expect(some.watchedCount == 2)
    }

    @Test func nextIsGivenThoughNoServerHoldingItIsOnline() {
        let summary = Self.summary([], of: Self.collection(aOnline: false))
        #expect(summary.next?.number == 1)
        #expect(summary.next?.film.isPlayable == false)
        #expect(summary.playableCount == 2)
        // Unless it is on the device.
        let kept = Self.summary([], of: Self.collection(aOnline: false, downloaded: [.tmdb("1")]))
        #expect(kept.next?.film.isPlayable == true)
        #expect(kept.playableCount == 3)
    }

    @Test func theSummaryCountsFilmsAndTheirLength() {
        let summary = Self.summary([])
        #expect(summary.filmCount == 4)
        #expect(summary.totalRuntime == 1800)
        #expect(summary.unknownRuntimes == 1)
        let none = CollectionSummary(of: []) { _ in nil }
        #expect(none.next == nil)
        #expect(!none.isWatched)
    }

    @Test func theStoreFindsHistoryUnderAnyOfAFilmsIDs() async {
        let store = WatchHistoryStore(file: nil)
        await store.setPlayed(true, for: .imdb("tt1"))
        await store.record(position: 100, duration: 600, for: .imdb("tt3"))
        let summary = await store.summary(of: Self.collection())
        #expect(summary.watchedCount == 1)
        #expect(summary.next?.number == 3)
        #expect(summary.next?.position == 100)
    }

    // MARK: Shuffle

    @Test func aShuffleHoldsEveryFilmOnceAndRepeatsForItsSeed() {
        let collection = Self.collection()
        let shuffled = PlaybackQueue(collection: collection, shuffledWith: 7)
        #expect(shuffled == PlaybackQueue(collection: collection, shuffledWith: 7))
        #expect(Set(shuffled.entries.map(\.id)) == Set(collection.movies.map(\.id)))
        #expect(shuffled.entries.count == 4)
        #expect((0 ..< 20).contains { PlaybackQueue(collection: collection, shuffledWith: $0) != PlaybackQueue(collection: collection) })
    }

    // MARK: Downloads

    @Test func downloadingAllIsEveryFilmInOrder() {
        let batch = FilmBatch(Self.collection().movies, at: .p720, existing: [])
        #expect(batch.downloads.map(\.item) == (1 ... 4).map { .film(.tmdb("\($0)")) })
        #expect(batch.downloads.map(\.addedAt) == batch.downloads.map(\.addedAt).sorted())
        #expect(batch.downloads.allSatisfy { $0.quality == .p720 && $0.state == .queued })
        #expect(batch.count == 4)
        // Ten minutes at 3 Mbps is far more than the 40 MB file; the film
        // with no length counts its file.
        #expect(batch.estimatedBytes == 4 * 40_000_000)
        #expect(batch.waitingCount == 0)
        #expect(batch.exceeds(available: 1000))
    }

    @Test func filmsDownloadedOrOnTheirWayAreSkippedAndOfflineOnesWait() {
        let films = Self.collection(aOnline: false).movies
        let first = FilmBatch(films, at: .p1080, existing: [])
        var done = first.downloads[0]
        done.state = .done
        let again = FilmBatch(films, at: .p480, existing: [done, first.downloads[2]])
        #expect(again.downloads.map(\.item) == [.film(.tmdb("2")), .film(.tmdb("4"))])
        #expect(again.alreadyThere == 2)
        // The second film is on server a alone, which is offline.
        #expect(again.waitingCount == 1)

        let state = EpisodeDownloadState(of: films, in: [done, first.downloads[2]])
        #expect(state.episodes == 4)
        #expect(state.downloaded == 1)
        #expect(state.active == 1)
        #expect(!state.isComplete)
    }

    // MARK: Name and overview

    @Test func theOverviewComesFromTheServerThatHasOne() {
        #expect(Self.collection().collection.overview == "Four parts.")
    }

    @Test func aCollectionIsFoundByTheWordsOfItsName() {
        let catalog = SearchCatalog(Self.index())
        #expect(catalog.collections(named: "saga the").count == 1)
        #expect(catalog.collections(named: "SAG").count == 1)
        #expect(catalog.collections(named: "saga two").isEmpty)
        #expect(catalog.collections(named: "  ").isEmpty)
    }
}
