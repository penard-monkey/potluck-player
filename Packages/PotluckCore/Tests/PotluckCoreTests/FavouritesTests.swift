// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import Testing
import WatchHistory

/// A stand-in for iCloud's favourites: one shared set that several stores
/// sync with, as several devices would.
actor FakeFavouritesCloud: FavouritesSync {
    private(set) var favourites: [FavouriteID: Favourite] = [:]
    private(set) var uploads = 0
    private var failing = false

    struct Unavailable: Error {}

    func setFailing(_ failing: Bool) { self.failing = failing }

    func fetchChanges() async throws -> [Favourite] {
        if failing { throw Unavailable() }
        return Array(favourites.values)
    }

    func upload(_ favourites: [Favourite]) async throws {
        if failing { throw Unavailable() }
        uploads += 1
        for favourite in favourites { self.favourites[favourite.id] = favourite }
    }
}

@Suite struct FavouritesTests {
    typealias F = Fixtures
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Big Buck Bunny, known by its TMDB and IMDb IDs.
    let bunny = MovieMerger.merge([
        F.catalog(F.a, [F.copy(F.a, "a1", "Big Buck Bunny", tmdb: "10378", imdb: "tt1254207")]),
    ])[0]

    /// The same film on a server that only knows its IMDb ID.
    let bunnyByIMDb = MovieMerger.merge([
        F.catalog(F.b, [F.copy(F.b, "b1", "Big Buck Bunny", imdb: "tt1254207")]),
    ])[0]

    let sintel = MovieMerger.merge([F.catalog(F.a, [F.copy(F.a, "a2", "Sintel", tmdb: "45745")])])[0]

    // MARK: Names

    @Test func aFilmAndAShowWithTheSameNumberAreDifferentFavourites() {
        let film = FavouriteID.film(.tmdb("1399"))
        let show = FavouriteID.show(.tmdb("1399"))
        #expect(film != show)
        #expect(film.movieID == .tmdb("1399"))
        #expect(film.showID == nil)
        #expect(show.showID == .tmdb("1399"))
        #expect(show.movieID == nil)
    }

    // MARK: Precedence

    @Test func theMostRecentChangeWins() {
        let id = FavouriteID.film(.tmdb("10378"))
        let added = Favourite(id: id, isFavourite: true, updatedAt: t0)
        let removed = Favourite(id: id, isFavourite: false, updatedAt: t0 + 5)
        #expect(Favourite.winner(added, removed) == removed)
        #expect(Favourite.winner(removed, added) == removed)

        let addedAgain = Favourite(id: id, isFavourite: true, updatedAt: t0 + 10)
        #expect(Favourite.winner(removed, addedAgain) == addedAgain)
        #expect(Favourite.winner(addedAgain, removed) == addedAgain)
    }

    @Test func changesAtTheSameInstantAreSettledTheSameWayOnEveryDevice() {
        let id = FavouriteID.film(.tmdb("10378"))
        let added = Favourite(id: id, isFavourite: true, updatedAt: t0)
        let removed = Favourite(id: id, isFavourite: false, updatedAt: t0)
        #expect(Favourite.winner(added, removed) == added)
        #expect(Favourite.winner(removed, added) == added)
    }

    // MARK: The store

    @Test func addingAndRemovingAFavourite() async {
        let clock = TestClock()
        let store = FavouritesStore(file: nil, now: { clock.now })
        #expect(await !store.isFavourite(bunny))

        await store.setFavourite(true, for: bunny)
        #expect(await store.isFavourite(bunny))
        #expect(await !store.isFavourite(sintel))
        #expect(await store.favourites.map(\.id) == [.film(.tmdb("10378"))])
        #expect(await store.favourites.first?.addedAt == clock.now)

        clock.advance(60)
        await store.setFavourite(false, for: bunny)
        #expect(await !store.isFavourite(bunny))
        #expect(await store.favourites.isEmpty)
        // Kept as a removal, so the change syncs.
        #expect(await store.all.map(\.isFavourite) == [false])
    }

    @Test func theFavouritesAreListedMostRecentlyAddedFirst() async {
        let clock = TestClock()
        let store = FavouritesStore(file: nil, now: { clock.now })
        await store.setFavourite(true, for: bunny)
        clock.advance(10)
        await store.setFavourite(true, for: sintel)
        #expect(await store.favourites.map(\.id) == [.film(.tmdb("45745")), .film(.tmdb("10378"))])
    }

    @Test func aFavouriteIsFoundUnderAnyOfTheTitlesIDs() async {
        let clock = TestClock()
        let store = FavouritesStore(file: nil, now: { clock.now })

        // Made a favourite while only the IMDb ID was known...
        await store.setFavourite(true, for: bunnyByIMDb)
        #expect(bunnyByIMDb.id == .imdb("tt1254207"))
        // ...and still one once a server knows its TMDB ID too.
        #expect(await store.isFavourite(bunny))

        // Taken away under the TMDB ID: gone under the IMDb ID as well.
        clock.advance(10)
        await store.setFavourite(false, for: bunny)
        #expect(await !store.isFavourite(bunny))
        #expect(await !store.isFavourite(bunnyByIMDb))
        #expect(await store.favourites.isEmpty)
    }

    @Test func showsAreFavouritesOfTheirOwn() async {
        let show = ShowMerger.merge([F.catalog(F.a, shows: [F.show(F.a, "s1", tmdb: "10378", episodes: [1])])])[0]
        let store = FavouritesStore(file: nil, now: { t0 })
        await store.setFavourite(true, for: show)
        #expect(await store.isFavourite(show))
        // The film with the same TMDB number is not.
        #expect(await !store.isFavourite(bunny))
    }

    @Test func favouritesAreKeptOnTheDevice() async throws {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "favourites.json")
        let clock = TestClock()

        let first = FavouritesStore(file: file, now: { clock.now })
        await first.setFavourite(true, for: bunny)
        await first.setFavourite(true, for: sintel)
        clock.advance(5)
        await first.setFavourite(false, for: sintel)

        let again = FavouritesStore(file: file, now: { clock.now })
        #expect(await again.isFavourite(bunny))
        #expect(await !again.isFavourite(sintel))
        #expect(await again.all == first.all)
    }

    @Test func listenersHearOfEachChange() async {
        let store = FavouritesStore(file: nil, now: { t0 })
        var updates = await store.updates().makeAsyncIterator()
        #expect(await updates.next() == [])
        await store.setFavourite(true, for: bunny)
        #expect(await updates.next()?.map(\.id) == [.film(.tmdb("10378"))])
    }

    // MARK: Syncing

    @Test func aFavouriteReachesTheOtherDevice() async throws {
        let cloud = FakeFavouritesCloud()
        let clock = TestClock()
        let mac = FavouritesStore(file: nil, sync: cloud, now: { clock.now })
        let iPad = FavouritesStore(file: nil, sync: cloud, now: { clock.now })

        await mac.setFavourite(true, for: bunny)
        try await mac.synchronize()
        try await iPad.synchronize()
        #expect(await iPad.isFavourite(bunny))

        // A removal travels the same way.
        clock.advance(30)
        await iPad.setFavourite(false, for: bunny)
        try await iPad.synchronize()
        try await mac.synchronize()
        #expect(await !mac.isFavourite(bunny))
        #expect(await cloud.favourites[.film(.tmdb("10378"))]?.isFavourite == false)
    }

    @Test func anOlderFavouriteDoesNotUndoARemoval() async {
        let store = FavouritesStore(file: nil, now: { t0 })
        await store.setFavourite(false, for: bunny)
        let stale = Favourite(id: .film(.tmdb("10378")), isFavourite: true, updatedAt: t0 - 60)
        #expect(await store.merge([stale]).isEmpty)
        #expect(await !store.isFavourite(bunny))

        let fresh = Favourite(id: .film(.tmdb("10378")), isFavourite: true, updatedAt: t0 + 60)
        #expect(await store.merge([fresh]) == [fresh])
        #expect(await store.isFavourite(bunny))
    }

    @Test func twoDevicesEndUpWithTheSameFavouritesWhicheverSyncsFirst() async throws {
        for iPadSyncsFirst in [true, false] {
            let cloud = FakeFavouritesCloud()
            let clock = TestClock()
            let mac = FavouritesStore(file: nil, sync: cloud, now: { clock.now })
            let iPad = FavouritesStore(file: nil, sync: cloud, now: { clock.now })

            // Both had Big Buck Bunny as a favourite.
            await mac.setFavourite(true, for: bunny)
            try await mac.synchronize()
            try await iPad.synchronize()

            // Out of touch, the Mac adds Sintel and the iPad later takes
            // Big Buck Bunny away, then the Mac adds it again, last.
            clock.advance(10)
            await mac.setFavourite(true, for: sintel)
            clock.advance(10)
            await iPad.setFavourite(false, for: bunny)
            clock.advance(10)
            await mac.setFavourite(true, for: bunny)

            let order = iPadSyncsFirst ? [iPad, mac, iPad] : [mac, iPad, mac]
            for device in order { try await device.synchronize() }

            for device in [mac, iPad] {
                #expect(await device.isFavourite(bunny))
                #expect(await device.isFavourite(sintel))
            }
            #expect(await mac.all == iPad.all)
        }
    }

    @Test func aFailedUploadIsSentAtTheNextSync() async throws {
        let cloud = FakeFavouritesCloud()
        let store = FavouritesStore(file: nil, sync: cloud, now: { t0 })
        await store.setFavourite(true, for: bunny)

        await cloud.setFailing(true)
        await #expect(throws: FakeFavouritesCloud.Unavailable.self) { try await store.synchronize() }
        #expect(await cloud.favourites.isEmpty)

        await cloud.setFailing(false)
        try await store.synchronize()
        #expect(await cloud.favourites[.film(.tmdb("10378"))]?.isFavourite == true)

        // Nothing left to send.
        try await store.synchronize()
        #expect(await cloud.uploads == 1)
    }
}
