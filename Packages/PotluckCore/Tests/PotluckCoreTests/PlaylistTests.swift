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
@testable import WatchHistory

/// A stand-in for iCloud's playlists zone: one shared set of records that
/// several stores sync with, as several devices would.
actor FakePlaylistsCloud: PlaylistsSync {
    private(set) var playlists: [PlaylistID: Playlist] = [:]
    private(set) var items: [PlaylistItem.Key: PlaylistItem] = [:]
    private var failing = false

    struct Unavailable: Error {}

    func setFailing(_ failing: Bool) { self.failing = failing }

    func fetchChanges() async throws -> PlaylistChanges {
        if failing { throw Unavailable() }
        return PlaylistChanges(playlists: Array(playlists.values), items: Array(items.values))
    }

    func upload(_ changes: PlaylistChanges) async throws {
        if failing { throw Unavailable() }
        for playlist in changes.playlists { playlists[playlist.id] = playlist }
        for item in changes.items { items[item.id] = item }
    }
}

/// A clock tests move by hand.
final class PlaylistClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) { self.date = date }

    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval = 1) { lock.withLock { date += seconds } }
}

@Suite struct PlaylistStoreTests {
    typealias F = Fixtures
    let film = PlaylistItemID.film(.tmdb("10378"))
    let other = PlaylistItemID.film(.tmdb("45745"))
    let third = PlaylistItemID.film(.tmdb("10379"))

    private func store(_ clock: PlaylistClock, file: URL? = nil, sync: (any PlaylistsSync)? = nil) -> PlaylistsStore {
        PlaylistsStore(file: file, sync: sync, now: { clock.now })
    }

    // MARK: Names

    @Test func itemNamesSayTheirKindAndReadBack() {
        let show = ShowID.tmdb("1399")
        let number = EpisodeNumber(season: 2, episode: 3)
        #expect(PlaylistItemID.film(.tmdb("1399")) != PlaylistItemID.show(show))
        #expect(PlaylistItemID.film(.tmdb("1399")).kind == .film(.tmdb("1399")))
        #expect(PlaylistItemID.show(show).kind == .show(show))
        #expect(PlaylistItemID.season(2, of: show).rawValue == "season/tmdb:1399/s2")
        #expect(PlaylistItemID.season(2, of: show).kind == .season(2, of: show))
        #expect(PlaylistItemID.episode(number, of: show).rawValue == "episode/tmdb:1399/s2e3")
        #expect(PlaylistItemID.episode(number, of: show).kind == .episode(number, of: show))
        #expect(PlaylistItemID.episode(number, of: show).showID == show)
        #expect(PlaylistItemID(rawValue: "album/x").kind == nil)
        #expect(PlaylistItemID(rawValue: "season/tmdb:1399/x").kind == nil)
    }

    // MARK: Making and changing

    @Test func playlistsAreMadeRenamedReorderedAndDeleted() async {
        let clock = PlaylistClock(Date(timeIntervalSince1970: 1_800_000_000))
        let store = store(clock)
        let night = await store.create(named: "Night")
        let day = await store.create(named: "Day")
        #expect(await store.snapshot.playlists.map(\.name) == ["Night", "Day"])

        await store.rename(day, to: "Morning")
        await store.reorderPlaylists([day, night])
        #expect(await store.snapshot.playlists.map(\.name) == ["Morning", "Night"])

        await store.delete(day)
        #expect(await store.snapshot.playlists.map(\.id) == [night])
        // The deletion is kept, so it syncs.
        #expect(await store.allPlaylists.first { $0.id == day }?.isDeleted == true)
    }

    @Test func aTitleIsInAPlaylistOnceUnderAnyOfItsNames() async {
        let clock = PlaylistClock(Date(timeIntervalSince1970: 1_800_000_000))
        let store = store(clock)
        let night = await store.create(named: "Night")
        let byIMDb = PlaylistItemID.film(.imdb("tt1254207"))
        await store.add([film, byIMDb], to: night)
        await store.add([byIMDb, film], to: night)
        #expect(await store.snapshot.items(in: night) == [film])

        await store.add([other], to: night)
        await store.remove([byIMDb, film], from: night)
        #expect(await store.snapshot.items(in: night) == [other])
        // Taken out, it can come back, at the end.
        clock.advance()
        await store.add([film], to: night)
        #expect(await store.snapshot.items(in: night) == [other, film])
    }

    @Test func movingAnItemChangesOnlyThatItem() async {
        let clock = PlaylistClock(Date(timeIntervalSince1970: 1_800_000_000))
        let store = store(clock)
        let night = await store.create(named: "Night")
        await store.add([film], to: night)
        await store.add([other], to: night)
        await store.add([third], to: night)
        let before = await store.allItems
        clock.advance()

        await store.reorder([third, film, other], in: night)
        #expect(await store.snapshot.items(in: night) == [third, film, other])
        let changed = Set(await store.allItems).subtracting(before)
        #expect(changed.map(\.item) == [third])
    }

    @Test func positionsKeepTheLongestRunAndRenumberWhenThereIsNoRoom() {
        #expect(PlaylistsStore.positions(for: ["c", "a", "b"], current: ["a": 1, "b": 2, "c": 3]) == [0, 1, 2])
        #expect(PlaylistsStore.positions(for: ["a", "c", "b"], current: ["a": 1, "b": 2, "c": 3]) == [1, 3, 4])
        #expect(PlaylistsStore.positions(for: ["b", "c", "a"], current: ["a": 1, "b": 2, "c": 3]) == [2, 3, 4])
        #expect(PlaylistsStore.positions(for: ["a", "d", "b", "c"], current: ["a": 1, "b": 2, "c": 3, "d": 4]) == [1, 1.5, 2, 3])
        let tight = PlaylistsStore.positions(for: ["a", "d", "b", "c"], current: ["a": 1, "b": 1 + 1e-12, "c": 2, "d": 3])
        #expect(tight == [1, 2, 3, 4])
    }

    @Test func playlistsAreKeptOnTheDevice() async throws {
        let clock = PlaylistClock(Date(timeIntervalSince1970: 1_800_000_000))
        let file = F.temporaryDirectory().appending(path: "playlists.json")
        let first = store(clock, file: file)
        let night = await first.create(named: "Night")
        await first.add([film], to: night)

        let again = store(clock, file: file)
        #expect(await again.snapshot == first.snapshot)
    }

    @Test func aFileWithFieldsAddedLaterStillReads() async throws {
        let file = F.temporaryDirectory().appending(path: "playlists.json")
        let json = """
        {"version":1,"playlists":[{"id":"p1","name":"Night","position":1,"isDeleted":false,"updatedAt":0,"colour":"red"}],
         "items":[{"playlist":"p1","item":"film/tmdb:1","position":1,"isRemoved":false,"updatedAt":0,"note":"x"}],
         "pendingPlaylists":[],"pendingItems":[],"later":true}
        """
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: file)
        let store = PlaylistsStore(file: file)
        #expect(await store.snapshot.playlists.map(\.name) == ["Night"])
        #expect(await store.snapshot.items(in: PlaylistID(rawValue: "p1")) == [.film(.tmdb("1"))])
    }

    // MARK: Syncing

    @Test func twoDevicesAddingToOnePlaylistBothKeepWhatTheyAdded() async throws {
        let clock = PlaylistClock(Date(timeIntervalSince1970: 1_800_000_000))
        let cloud = FakePlaylistsCloud()
        let mac = store(clock, sync: cloud)
        let ipad = store(clock, sync: cloud)
        let night = await mac.create(named: "Night")
        await mac.add([film], to: night)
        try await mac.synchronize()
        try await ipad.synchronize()

        clock.advance()
        await mac.add([other], to: night)
        clock.advance()
        await ipad.add([third], to: night)
        try await mac.synchronize()
        try await ipad.synchronize()
        try await mac.synchronize()

        #expect(Set(await mac.snapshot.items(in: night)) == [film, other, third])
        #expect(await mac.snapshot == ipad.snapshot)
    }

    @Test func renamesRemovalsMovesAndDeletionsSyncAndTheLatestChangeWins() async throws {
        let clock = PlaylistClock(Date(timeIntervalSince1970: 1_800_000_000))
        let cloud = FakePlaylistsCloud()
        let mac = store(clock, sync: cloud)
        let ipad = store(clock, sync: cloud)
        let night = await mac.create(named: "Night")
        let day = await mac.create(named: "Day")
        await mac.add([film], to: night)
        await mac.add([other], to: night)
        try await mac.synchronize()
        try await ipad.synchronize()

        clock.advance()
        await ipad.rename(night, to: "Late")
        await ipad.reorder([other, film], in: night)
        await ipad.delete(day)
        clock.advance()
        await mac.rename(night, to: "Later")
        await mac.remove([film], from: night)
        try await ipad.synchronize()
        try await mac.synchronize()
        try await ipad.synchronize()

        for device in [mac, ipad] {
            let snapshot = await device.snapshot
            #expect(snapshot.playlists.map(\.name) == ["Later"])
            #expect(snapshot.items(in: night) == [other])
        }
    }

    @Test func aFailedSyncKeepsChangesForTheNextOne() async throws {
        let clock = PlaylistClock(Date(timeIntervalSince1970: 1_800_000_000))
        let cloud = FakePlaylistsCloud()
        let mac = store(clock, sync: cloud)
        await cloud.setFailing(true)
        let night = await mac.create(named: "Night")
        await mac.add([film], to: night)
        await #expect(throws: FakePlaylistsCloud.Unavailable.self) { try await mac.synchronize() }
        #expect(await cloud.items.isEmpty)

        await cloud.setFailing(false)
        try await mac.synchronize()
        #expect(await cloud.playlists[night]?.name == "Night")
        #expect(await cloud.items.values.map(\.item) == [film])
    }

    @Test func anOlderVersionArrivingDoesNotUndoAChange() async {
        let clock = PlaylistClock(Date(timeIntervalSince1970: 1_800_000_000))
        let store = store(clock)
        let night = await store.create(named: "Night")
        await store.add([film], to: night)
        let old = await store.allItems[0]
        clock.advance()
        await store.remove([film], from: night)
        await store.merge(PlaylistChanges(items: [old]))
        #expect(await store.snapshot.items(in: night).isEmpty)
    }
}

@Suite struct PlaybackQueueTests {
    typealias F = Fixtures
    let seen = Date(timeIntervalSince1970: 1000)

    let films = MovieMerger.merge([
        F.catalog(F.a, [F.copy(F.a, "a1", "Big Buck Bunny", tmdb: "10378"), F.copy(F.a, "a2", "Sintel", tmdb: "45745")]),
        F.catalog(F.b, [F.copy(F.b, "b1", "Elephants Dream", tmdb: "9761")]),
    ])

    /// A show on a with season 1 (1, 2, 3, the last two in one file) and
    /// specials, and season 2 (1, 2) on b.
    var show: MergedShow {
        ShowMerger.merge([
            F.catalog(F.a, shows: [F.show(F.a, "s", tmdb: "1001", episodes: [1], [
                F.episode(F.a, "s-s1e2", 1, 2, last: 3),
                F.episode(F.a, "s-s0e1", 0, 1),
            ])]),
            F.catalog(F.b, shows: [F.show(F.b, "t", tmdb: "1001", season: 2, episodes: [1, 2])]),
        ])[0]
    }

    func catalog(bOnline: Bool = true) -> PlaylistCatalog {
        let health: HealthSnapshot = [F.a: F.online(10), F.b: bOnline ? F.online(20) : .offline(lastSeen: seen)]
        return PlaylistCatalog(
            films: films.map { LibraryEntry(movie: $0, health: health) },
            shows: [ShowEntry(show: show, health: health)]
        )
    }

    func ids(_ entries: [PlaylistEntry]) -> [String] { entries.map(\.id.rawValue) }

    @Test func rowsAreLookedUpUnderAnyIDAndEachTitleIsShownOnce() {
        let rows = catalog().rows(for: [
            .film(.tmdb("10378")), .film(.tmdb("10378")), .film(.tmdb("1")),
            .season(2, of: .tmdb("1001")), .episode(EpisodeNumber(season: 1, episode: 2), of: .tmdb("1001")),
        ])
        #expect(rows.count == 4)
        #expect(rows[1] == .missing(.film(.tmdb("1"))))
        #expect(!rows[1].isPlayable)
        guard case let .season(season, _, _) = rows[2] else { Issue.record("not a season"); return }
        #expect(season.number == 2)
    }

    @Test func aShowPlaysItsEpisodesInOrderWithoutSpecialsThenTheNextItem() {
        let catalog = catalog()
        let queue = PlaybackQueue(rows: catalog.rows(for: [
            .show(.tmdb("1001")), .film(.tmdb("10378")), .episode(EpisodeNumber(season: 2, episode: 1), of: .tmdb("1001")),
        ]))
        // The episode already in the show plays once.
        #expect(ids(queue.entries) == [
            "tmdb:1001/s1e1", "tmdb:1001/s1e2", "tmdb:1001/s1e3", "tmdb:1001/s2e1", "tmdb:1001/s2e2", "tmdb:10378",
        ])
    }

    @Test func aSeasonOfSpecialsPlaysItsSpecials() {
        let queue = PlaybackQueue(rows: catalog().rows(for: [.season(0, of: .tmdb("1001"))]))
        #expect(ids(queue.entries) == ["tmdb:1001/s0e1"])
    }

    @Test func anEpisodeInAFilePlayedAlreadyIsPassedOver() {
        let queue = PlaybackQueue(rows: catalog().rows(for: [.season(1, of: .tmdb("1001"))]))
        // s1e2's file holds s1e3 too.
        let covered = Set(["tmdb:1001/s1e2", "tmdb:1001/s1e3"].map(MovieID.init(rawValue:)))
        let step = queue.step(after: 1, covered: covered)
        #expect(step.next == nil)
        #expect(step.skipped.isEmpty)
    }

    @Test func entriesWithNothingOnlineAreSteppedOver() {
        let online = catalog()
        let queue = PlaybackQueue(rows: online.rows(for: [
            .film(.tmdb("10378")), .film(.tmdb("9761")), .season(2, of: .tmdb("1001")), .film(.tmdb("45745")),
        ]))
        let offline = catalog(bOnline: false)
        let step = queue.step(after: 0, current: offline.current)
        #expect(step.next == 4)
        #expect(ids(step.skipped) == ["tmdb:9761", "tmdb:1001/s2e1", "tmdb:1001/s2e2"])
        #expect(step.entry?.id == MovieID.tmdb("45745"))

        let end = queue.step(after: 4, current: offline.current)
        #expect(end.next == nil && end.skipped.isEmpty)

        let first = queue.step(after: nil, current: offline.current)
        #expect(first.next == 0)
    }

    @Test func whenNothingThatFollowsCanBePlayedTheStepSaysSo() {
        let queue = PlaybackQueue(rows: catalog().rows(for: [.film(.tmdb("10378")), .film(.tmdb("9761"))]))
        let step = queue.step(after: 0, current: catalog(bOnline: false).current)
        #expect(step.next == nil)
        #expect(ids(step.skipped) == ["tmdb:9761"])
    }

    @Test func shuffleIsStableForASeedAndKeepsEveryEntryOnce() {
        let rows = catalog().rows(for: [.show(.tmdb("1001")), .film(.tmdb("10378")), .film(.tmdb("45745")), .film(.tmdb("9761"))])
        let inOrder = PlaybackQueue(rows: rows)
        let one = PlaybackQueue(rows: rows, shuffledWith: 42)
        let again = PlaybackQueue(rows: rows, shuffledWith: 42)
        let other = PlaybackQueue(rows: rows, shuffledWith: 7)
        #expect(one == again)
        #expect(Set(ids(one.entries)) == Set(ids(inOrder.entries)))
        #expect(one.entries.count == inOrder.entries.count)
        #expect(ids(one.entries) != ids(inOrder.entries) || ids(other.entries) != ids(inOrder.entries))
        #expect(ids(one.entries) != ids(other.entries))
    }

    // MARK: Next and Previous

    @Test func aShowsQueueIsItsRegularEpisodesAcrossSeasons() {
        let show = catalog().show(.tmdb("1001"))!
        let queue = PlaybackQueue(show: show)
        #expect(ids(queue.entries) == ["tmdb:1001/s1e1", "tmdb:1001/s1e2", "tmdb:1001/s1e3", "tmdb:1001/s2e1", "tmdb:1001/s2e2"])
        // The same steps as the countdown into the next episode.
        let step = queue.step(after: 2)
        #expect(step.entry?.id.rawValue == "tmdb:1001/s2e1")
        // A special is not in it.
        let special = show.episode(EpisodeNumber(season: 0, episode: 1))!
        #expect(queue.index(of: .episode(special, of: show)) == nil)
    }

    @Test func aCollectionsQueueIsItsFilmsInTheCollectionsOrder() {
        let entries = catalog().rows(for: [.film(.tmdb("9761")), .film(.tmdb("10378"))]).compactMap { row -> LibraryEntry? in
            if case let .film(entry, _) = row { entry } else { nil }
        }
        let collection = LibraryIndex(
            movies: entries, shows: [],
            collections: [MergedCollection(
                id: CollectionID(rawValue: "c"), name: "Open Movies", sortName: "Open Movies", tmdbID: nil,
                copies: [], movieIDs: entries.map(\.id), showIDs: []
            )]
        ).collections[0]
        let queue = PlaybackQueue(collection: collection)
        #expect(ids(queue.entries) == ["tmdb:9761", "tmdb:10378"])
        #expect(queue.index(of: queue.entries[1]) == 1)
    }

    @Test func previousRestartsPastFiveSecondsElseGoesBack() {
        let queue = PlaybackQueue(rows: catalog().rows(for: [.film(.tmdb("10378")), .film(.tmdb("9761")), .film(.tmdb("45745"))]))
        #expect(queue.back(from: 2, at: .seconds(6)) == .restart)
        guard case let .entry(index, entry) = queue.back(from: 2, at: .seconds(4)) else {
            Issue.record("did not go back"); return
        }
        #expect(index == 1 && entry.id == .tmdb("9761"))
        // At the first entry near its start, nothing.
        #expect(queue.back(from: 0, at: .seconds(2)) == .none(skipped: []))
        #expect(!queue.hasEntry(before: 0))
        #expect(queue.hasEntry(before: 1))
        #expect(queue.back(from: 0, at: .seconds(30)) == .restart)
    }

    @Test func previousStepsOverWhatCannotBePlayed() {
        let online = catalog()
        let queue = PlaybackQueue(rows: online.rows(for: [.film(.tmdb("10378")), .film(.tmdb("9761")), .film(.tmdb("45745"))]))
        let offline = catalog(bOnline: false)
        guard case let .entry(index, _) = queue.back(from: 2, at: .zero, current: offline.current) else {
            Issue.record("did not go back"); return
        }
        #expect(index == 0)
        #expect(ids(queue.step(before: 2, current: offline.current).skipped) == ["tmdb:9761"])
        // Nothing before can be played: says what there is.
        #expect(queue.back(from: 1, at: .zero, current: catalog(bOnline: false).current) != .restart)
        let alone = PlaybackQueue(rows: online.rows(for: [.film(.tmdb("9761")), .film(.tmdb("10378"))]))
        #expect(alone.back(from: 1, at: .zero, current: offline.current) == .none(skipped: [offline.current(alone.entries[0])!]))
    }

    @Test func previousPassesOverTheOtherEpisodesOfTheFilePlaying() {
        let queue = PlaybackQueue(show: catalog().show(.tmdb("1001"))!)
        // Playing s1e3 from the file that holds s1e2 and s1e3.
        let playing = Set(["tmdb:1001/s1e2", "tmdb:1001/s1e3"].map(MovieID.init(rawValue:)))
        guard case let .entry(index, _) = queue.back(from: 2, at: .zero, playing: playing) else {
            Issue.record("did not go back"); return
        }
        #expect(index == 0)
        #expect(queue.hasEntry(before: 2, playing: playing))
        #expect(!queue.hasEntry(before: 2, playing: playing.union([.init(rawValue: "tmdb:1001/s1e1")])))
    }

    @Test func nextIsOfferedWhileAnythingFollows() {
        let queue = PlaybackQueue(show: catalog().show(.tmdb("1001"))!)
        #expect(queue.hasEntry(after: 3))
        #expect(!queue.hasEntry(after: 4))
        let covered = Set(["tmdb:1001/s2e2"].map(MovieID.init(rawValue:)))
        #expect(!queue.hasEntry(after: 3, covered: covered))
        // Nothing online after it still counts: Next then says so.
        #expect(queue.hasEntry(after: 2))
    }

    @Test func previousGoesBackInTheShuffledOrder() {
        let rows = catalog().rows(for: [.film(.tmdb("10378")), .film(.tmdb("45745")), .film(.tmdb("9761")), .show(.tmdb("1001"))])
        let queue = PlaybackQueue(rows: rows, shuffledWith: 42)
        let again = PlaybackQueue(rows: rows, shuffledWith: 42)
        for index in 1 ..< queue.entries.count {
            guard case let .entry(back, entry) = queue.back(from: index, at: .zero) else {
                Issue.record("did not go back"); return
            }
            #expect(back == index - 1)
            #expect(entry.id == again.entries[index - 1].id)
        }
    }

    @Test func theSeededGeneratorIsTheSameEverywhere() {
        var generator = SeededGenerator(seed: 1)
        #expect(generator.next() == 0x910A_2DEC_8902_5CC1)
    }
}

/// Playing a playlist from one of its rows on, and a show's episodes in it.
@Suite struct PlaylistFromARowTests {
    typealias F = Fixtures
    private let base = PlaybackQueueTests()

    private let bunny = PlaylistItemID.film(.tmdb("10378"))
    private let elephants = PlaylistItemID.film(.tmdb("9761"))
    private let sintel = PlaylistItemID.film(.tmdb("45745"))
    private let show = PlaylistItemID.show(.tmdb("1001"))

    private func episode(_ season: Int, _ number: Int) -> PlaylistItemID {
        .episode(EpisodeNumber(season: season, episode: number), of: .tmdb("1001"))
    }

    private func ids(_ entries: some Sequence<PlaylistEntry>) -> [String] {
        entries.map { $0.id.rawValue.replacingOccurrences(of: "tmdb:", with: "") }
    }

    private func start(
        _ items: [PlaylistItemID], from item: PlaylistItemID, episode: String? = nil, bOnline: Bool = true
    ) -> PlaybackQueue.Start? {
        let catalog = base.catalog(bOnline: bOnline)
        return PlaybackQueue.start(
            in: catalog.rows(for: items), from: item, episode: episode.map(MovieID.init(rawValue:)), current: catalog.current
        )
    }

    @Test func aFilmPlaysFromItsRowWithTheRestAroundIt() throws {
        let start = try #require(start([bunny, elephants, sintel], from: elephants))
        #expect(ids(start.queue.entries) == ["10378", "9761", "45745"])
        #expect(start.index == 1)
        #expect(start.entry.id == .tmdb("9761"))
        // Previous goes to what is above the row.
        guard case let .entry(above, _) = start.queue.back(from: start.index, at: .zero) else { Issue.record("did not go back"); return }
        #expect(above == 0)
    }

    @Test func aShowStartsAtItsFirstEpisodeAndASeasonAtItsOwn() throws {
        let whole = try #require(start([bunny, show, sintel], from: show))
        #expect(whole.index == 1)
        #expect(whole.entry.id.rawValue == "tmdb:1001/s1e1")
        let item = PlaylistItemID.season(2, of: .tmdb("1001"))
        let season = try #require(start([bunny, item, sintel], from: item))
        #expect(season.entry.id.rawValue == "tmdb:1001/s2e1")
        #expect(ids(season.queue.entries.dropFirst(season.index)) == ["1001/s2e1", "1001/s2e2", "45745"])
    }

    @Test func anEpisodeOfAShowsRowGoesOnThroughTheShowAndThenThePlaylist() throws {
        let start = try #require(start([bunny, show, sintel], from: show, episode: "tmdb:1001/s2e1"))
        #expect(ids(start.queue.entries.dropFirst(start.index)) == ["1001/s2e1", "1001/s2e2", "45745"])
        let own = try #require(self.start([bunny, episode(1, 2), sintel], from: episode(1, 2)))
        #expect(ids(own.queue.entries.dropFirst(own.index)) == ["1001/s1e2", "45745"])
    }

    @Test func whatCannotBePlayedAtTheStartOfARowIsPassedOver() throws {
        // Season 2 is on the server that is off, and so is its row; the
        // show's row starts further on when its first ones are gone.
        let season = PlaylistItemID.season(2, of: .tmdb("1001"))
        #expect(start([season, bunny], from: season, bOnline: false) == nil)
        let online = base.catalog()
        let rows = online.rows(for: [bunny, show])
        let start = try #require(PlaybackQueue.start(in: rows, from: show) { entry in
            entry.id.rawValue == "tmdb:1001/s1e1" ? nil : entry
        })
        #expect(start.entry.id.rawValue == "tmdb:1001/s1e2")
        #expect(start.index == 2)
        // An episode asked for by itself is never swapped for another.
        #expect(self.start([show], from: show, episode: "tmdb:1001/s2e1", bOnline: false) == nil)
    }

    @Test func aRowThatRepeatsSomethingAbovePlaysWhatIsBelowIt() throws {
        let items = [show, bunny, episode(1, 2), sintel]
        let later = try #require(start(items, from: episode(1, 2)))
        #expect(ids(later.queue.entries) == ["1001/s1e1", "1001/s1e3", "1001/s2e1", "1001/s2e2", "10378", "1001/s1e2", "45745"])
        #expect(later.index == 5)
        // From the first one, it is in its first place, and not again.
        let first = try #require(start(items, from: show, episode: "tmdb:1001/s1e2"))
        #expect(ids(first.queue.entries) == ids(PlaybackQueue(rows: base.catalog().rows(for: items)).entries))
        #expect(first.index == 1)
        // Which of the two plays shows in what follows.
        #expect(!first.queue.continues(from: first.index, as: later.queue, from: later.index))
        #expect(later.queue.continues(from: later.index, as: later.queue, from: later.index))
    }

    @Test func whatIsBelowPlaysEvenWhenItIsAlsoAbove() throws {
        let start = try #require(start([show, bunny, sintel, episode(1, 2)], from: sintel))
        #expect(ids(start.queue.entries.dropFirst(start.index)) == ["45745", "1001/s1e2"])
        #expect(Set(ids(start.queue.entries)).count == start.queue.entries.count)
    }

    @Test func theLastRowHasNothingAfterIt() throws {
        let start = try #require(start([bunny, elephants, sintel], from: sintel))
        #expect(start.index == 2)
        #expect(!start.queue.hasEntry(after: start.index))
    }

    @Test func nothingStartsFromARowThatCannotBePlayedOrIsGone() {
        #expect(start([bunny, elephants], from: elephants, bOnline: false) == nil)
        #expect(start([bunny], from: sintel) == nil)
        let gone = PlaylistItemID.film(.tmdb("1"))
        #expect(start([bunny, gone], from: gone) == nil)
    }

    @Test func theOrderIsMadeAgainFromTheRowUnlessTheRowIsGone() {
        let rows = base.catalog().rows(for: [show, bunny, episode(1, 2), sintel])
        #expect(PlaybackQueue(rows: rows, from: episode(1, 2)) == PlaybackQueue.start(in: rows, from: episode(1, 2))?.queue)
        #expect(PlaybackQueue(rows: rows, from: elephants) == PlaybackQueue(rows: rows))
        #expect(PlaybackQueue(rows: rows, from: nil) == PlaybackQueue(rows: rows))
    }

    // MARK: Shuffled from a row

    private func shuffled(
        _ items: [PlaylistItemID], from item: PlaylistItemID, episode: String? = nil, seed: UInt64 = 7, bOnline: Bool = true
    ) -> PlaybackQueue.Start? {
        let catalog = base.catalog(bOnline: bOnline)
        return PlaybackQueue.start(
            in: catalog.rows(for: items), from: item, episode: episode.map(MovieID.init(rawValue:)), shuffledWith: seed,
            current: catalog.current
        )
    }

    @Test func shuffledFromARowPlaysItFirstAndNothingFromAbove() throws {
        for seed in UInt64(0) ..< 20 {
            let start = try #require(shuffled([bunny, elephants, sintel, show], from: elephants, seed: seed))
            #expect(start.index == 0)
            #expect(start.entry.id == .tmdb("9761"))
            #expect(ids(start.queue.entries).first == "9761")
            #expect(ids(start.queue.entries).sorted() == [
                "1001/s1e1", "1001/s1e2", "1001/s1e3", "1001/s2e1", "1001/s2e2", "45745", "9761",
            ])
            // Previous stops at it.
            #expect(start.queue.back(from: 0, at: .zero) == .none(skipped: []))
        }
        let orders = (UInt64(0) ..< 20).compactMap { shuffled([bunny, elephants, sintel, show], from: elephants, seed: $0) }
        #expect(Set(orders.map { ids($0.queue.entries) }).count > 1)
    }

    @Test func aShowShuffledFromItsRowStartsAtItsFirstEpisodeThatPlays() throws {
        let whole = try #require(shuffled([bunny, show, sintel], from: show))
        #expect(ids(whole.queue.entries).first == "1001/s1e1")
        #expect(Set(ids(whole.queue.entries)) == ["1001/s1e1", "1001/s1e2", "1001/s1e3", "1001/s2e1", "1001/s2e2", "45745"])
        // One that cannot be played before it is not after it.
        let rows = base.catalog().rows(for: [bunny, show, sintel])
        let later = try #require(PlaybackQueue.start(in: rows, from: show, shuffledWith: 7) { entry in
            entry.id.rawValue == "tmdb:1001/s1e1" ? nil : entry
        })
        #expect(ids(later.queue.entries).first == "1001/s1e2")
        #expect(Set(ids(later.queue.entries)) == ["1001/s1e2", "1001/s1e3", "1001/s2e1", "1001/s2e2", "45745"])
        let season = PlaylistItemID.season(2, of: .tmdb("1001"))
        #expect(Set(ids(try #require(shuffled([bunny, season, sintel], from: season)).queue.entries)) == ["1001/s2e1", "1001/s2e2", "45745"])
        // From one of its episodes, those before it are above.
        let own = try #require(shuffled([bunny, show, sintel], from: show, episode: "tmdb:1001/s2e1"))
        #expect(ids(own.queue.entries).first == "1001/s2e1")
        #expect(Set(ids(own.queue.entries)) == ["1001/s2e1", "1001/s2e2", "45745"])
    }

    @Test func shuffledFromARowEachTitleBelowPlaysOnce() throws {
        // Above and below too: it is below, so it plays.
        let start = try #require(shuffled([show, bunny, sintel, episode(1, 2)], from: bunny))
        #expect(ids(start.queue.entries).first == "10378")
        #expect(ids(start.queue.entries).sorted() == ["10378", "1001/s1e2", "45745"].sorted())
        // The one it starts with does not come again further down.
        let first = try #require(shuffled([episode(1, 2), bunny, show], from: episode(1, 2)))
        #expect(ids(first.queue.entries).count(where: { $0 == "1001/s1e2" }) == 1)
        #expect(first.queue.entries.count == 6)
        // The later row of a repeat: only what is below that one.
        let later = try #require(shuffled([show, bunny, episode(1, 2), sintel], from: episode(1, 2)))
        #expect(ids(later.queue.entries) == ["1001/s1e2", "45745"])
    }

    @Test func theLastRowShuffledPlaysAlone() throws {
        let start = try #require(shuffled([bunny, elephants, sintel], from: sintel))
        #expect(ids(start.queue.entries) == ["45745"])
    }

    @Test func nothingIsShuffledFromARowThatCannotBePlayedOrIsGone() {
        #expect(shuffled([bunny, elephants], from: elephants, bOnline: false) == nil)
        #expect(shuffled([bunny], from: sintel) == nil)
    }

    @Test func theSameSeedFromTheSameRowGivesTheSameOrder() throws {
        let items = [bunny, show, elephants, sintel]
        let start = try #require(shuffled(items, from: show, seed: 42))
        #expect(shuffled(items, from: show, seed: 42) == start)
        // As it is made again after a relaunch, with a server off by then.
        let rows = base.catalog(bOnline: false).rows(for: items)
        let again = try #require(PlaybackQueue(rows: rows, from: show, startingWith: start.entry.id, shuffledWith: 42))
        #expect(ids(again.entries) == ids(start.queue.entries))
        #expect(PlaybackQueue(rows: rows, from: episode(1, 1), startingWith: start.entry.id, shuffledWith: 42) == nil)
    }

    @Test func aShowsEpisodesInAPlaylistAreListedOnceInItsOrder() {
        let rows = base.catalog().rows(for: [
            bunny, episode(2, 1), .season(1, of: .tmdb("1001")), sintel, episode(1, 2), episode(0, 1),
        ])
        let episodes = rows.episodes(of: .tmdb("1001"))
        #expect(episodes.map(\.id.rawValue) == [
            "tmdb:1001/s2e1", "tmdb:1001/s1e1", "tmdb:1001/s1e2", "tmdb:1001/s1e3", "tmdb:1001/s0e1",
        ])
        #expect(episodes[2].item == .season(1, of: .tmdb("1001")))
        #expect(rows.episodes(of: .tmdb("9")).isEmpty)
        #expect(base.catalog().rows(for: [show]).episodes(of: .tmdb("1001")).count == 5)
    }
}
