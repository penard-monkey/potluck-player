// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

@testable import CatalogCache
import Foundation
import HealthChecks
import Merging
import Remotes
import Testing
@testable import WatchHistory

@Suite struct EpisodeHistoryTests {
    typealias F = Fixtures

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func id(_ season: Int, _ episode: Int, of show: ShowID = .tmdb("1001")) -> MovieID {
        .episode(EpisodeNumber(season: season, episode: episode), of: show)
    }

    @Test func anEpisodeCountsAsWatchedAtNineTenths() async {
        let history = WatchHistoryStore(file: nil, now: { t0 })
        let partway = await history.record(position: 1079, duration: 1200, for: id(1, 3))
        #expect(partway.id.rawValue == "tmdb:1001/s1e3")
        #expect(!partway.isPlayed)
        #expect(partway.position == 1079)

        let watched = await history.record(position: 1080, duration: 1200, for: id(1, 3))
        #expect(watched.isPlayed)
        #expect(watched.position == 0)
        // Each episode has an entry of its own.
        #expect(await history.entry(for: [id(1, 4)]) == nil)
    }

    @Test func anEpisodesEntryIsFoundUnderEveryIDOfItsShow() async throws {
        // Watched when the only server knew the show by its TVDB ID; later
        // another server brings the TMDB ID, which becomes the show's.
        let history = WatchHistoryStore(file: nil, now: { t0 })
        await history.record(position: 400, duration: 1200, for: id(1, 1, of: .tvdb("5001")))

        let show = ShowMerger.merge([
            F.catalog(F.a, shows: [F.show(F.a, "a1", tvdb: "5001", episodes: [1])]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: "1001", tvdb: "5001", episodes: [1])]),
        ])[0]
        #expect(show.episodes[0].id == id(1, 1))
        #expect(await history.entry(for: show.episodes[0])?.position == 400)
    }

    @Test func theSamePrecedenceRulesApplyToEpisodes() async {
        let mine = WatchEntry(id: id(1, 1), position: 100, updatedAt: t0)
        let imported = WatchEntry(id: id(1, 1), position: 0, isPlayed: true, updatedAt: t0 + 3600, origin: .imported)
        #expect(WatchEntry.winner(mine, imported) == mine)
        let older = WatchEntry(id: id(1, 1), position: 50, updatedAt: t0 - 60, origin: .imported)
        #expect(WatchEntry.winner(older, imported) == imported)

        // Through sync, as for films.
        let cloud = FakeCloud()
        let clock = TestClock()
        let mac = WatchHistoryStore(file: nil, sync: cloud, now: { clock.now })
        let iPad = WatchHistoryStore(file: nil, sync: cloud, now: { clock.now })
        await mac.record(position: 300, duration: 1200, for: id(1, 1))
        clock.advance(60)
        await iPad.record(position: 700, duration: 1200, for: id(1, 1))
        try? await mac.synchronize()
        try? await iPad.synchronize()
        try? await mac.synchronize()
        #expect(await mac.entry(for: [id(1, 1)])?.position == 700)
        #expect(await iPad.entry(for: [id(1, 1)])?.position == 700)
    }

    @Test func aFileOfSeveralEpisodesMarksThemAllOnceItIsWatched() async {
        let clock = TestClock()
        let history = WatchHistoryStore(file: nil, now: { clock.now })
        let ids = [id(1, 1), id(1, 2)]

        // Partway through, the position is kept under the episode opened.
        await history.record(position: 1500, duration: 2400, forEpisodes: ids)
        #expect(await history.entry(for: [id(1, 1)])?.position == 1500)
        #expect(await history.entry(for: [id(1, 2)]) == nil)

        clock.advance(600)
        await history.record(position: 2200, duration: 2400, forEpisodes: ids)
        #expect(await history.entry(for: [id(1, 1)])?.isPlayed == true)
        #expect(await history.entry(for: [id(1, 2)])?.isPlayed == true)
        #expect(await history.entry(for: [id(1, 2)])?.origin == .app)
    }

    @Test func aSeasonCanBeMarkedPlayedAtOnce() async {
        let history = WatchHistoryStore(file: nil, now: { t0 })
        await history.record(position: 300, duration: 1200, for: id(1, 2))
        let marked = await history.setPlayed(true, for: [id(1, 1), id(1, 2), id(1, 3)])
        #expect(marked.count == 3)
        #expect(marked.allSatisfy { $0.isPlayed && $0.position == 0 && $0.updatedAt == t0 })
        #expect(await history.entries.count == 3)
    }

    @Test func aPlaybackSessionOfAnEpisodeSavesUnderTheEpisode() async throws {
        let double = F.episode(F.a, "a-double", 1, 1, last: 2, runtime: 2400)
        let show = ShowMerger.merge([F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [3], [double])])])[0]
        // A server that is not there: history is kept all the same.
        let remote = Remote(
            address: RemoteAddress(host: "127.0.0.1", port: 9),
            serverID: "server-a", serverName: "a", userID: "user", username: "viewer", deviceID: "tests"
        )
        let connection = try RemoteConnection(
            credential: Credential(remote: remote, token: "token"), identity: ClientIdentity(deviceName: "tests")
        )
        let history = WatchHistoryStore(file: nil, now: { t0 })

        let third = show.episodes[2]
        let single = PlaybackSession(episode: third, copy: third.copies[0], connection: connection, history: history)
        #expect(await single.movieID == id(1, 3))
        await single.stopped(at: .seconds(500))
        #expect(await history.entry(for: third)?.position == 500)

        // The shared file, opened from its second episode and watched.
        let second = show.episodes[1]
        let session = PlaybackSession(episode: second, copy: double, connection: connection, history: history)
        await session.stopped(at: .seconds(2300))
        #expect(await history.entry(for: second)?.isPlayed == true)
        #expect(await history.entry(for: show.episodes[0])?.isPlayed == true)
        #expect(await history.entry(for: third)?.isPlayed == false)
    }
}

@Suite struct NextEpisodeTests {
    typealias F = Fixtures

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A show with a special, season 1 (episodes 1 to 3, with 2 on both
    /// remotes), no episode 4, episode 5 on b, and season 2 on c.
    let catalogs = [
        F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [1, 2], [F.episode(F.a, "a-special", 0, 1)])]),
        F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: "1001", episodes: [2, 3, 5])]),
        F.catalog(F.c, shows: [F.show(F.c, "c1", tmdb: "1001", season: 2, episodes: [1, 2])]),
    ]
    let allOnline: HealthSnapshot = [F.a: F.online(10), F.b: F.online(20), F.c: F.online(30)]

    private func id(_ season: Int, _ episode: Int) -> MovieID {
        .episode(EpisodeNumber(season: season, episode: episode), of: .tmdb("1001"))
    }

    private func number(_ next: NextEpisode?) -> String? {
        next?.episode.episode.number?.description
    }

    @Test func withNothingWatchedItIsTheFirstEpisodeNotASpecial() async {
        let history = WatchHistoryStore(file: nil, now: { t0 })
        let next = await history.nextEpisode(in: F.entry(catalogs, health: allOnline))
        #expect(number(next) == "s1e1")
        #expect(next?.kind == .start)
        #expect(next?.position == 0)
        #expect(next?.lastWatchedAt == nil)
        #expect(next?.showID == .tmdb("1001"))
    }

    @Test func itIsTheEpisodeAfterTheLastOneWatched() async {
        let history = WatchHistoryStore(file: nil, now: { t0 })
        await history.record(position: 1190, duration: 1200, for: id(1, 1))
        let next = await history.nextEpisode(in: F.entry(catalogs, health: allOnline))
        #expect(number(next) == "s1e2")
        #expect(next?.kind == .next)
        #expect(next?.position == 0)
        #expect(next?.lastWatchedAt == t0)
    }

    @Test func anEpisodeInProgressIsNextFromWhereItStopped() async {
        let clock = TestClock()
        let history = WatchHistoryStore(file: nil, now: { clock.now })
        await history.record(position: 1190, duration: 1200, for: id(1, 1))
        clock.advance(60)
        await history.record(position: 420, duration: 1200, for: id(1, 2))
        let next = await history.nextEpisode(in: F.entry(catalogs, health: allOnline))
        #expect(number(next) == "s1e2")
        #expect(next?.kind == .resume)
        #expect(next?.position == 420)
    }

    @Test func aGapInTheNumberingIsSteppedOverAndSeasonsFollowOn() async {
        let clock = TestClock()
        let history = WatchHistoryStore(file: nil, now: { clock.now })
        let show = F.entry(catalogs, health: allOnline)

        // No remote holds episode 4: after 3 comes 5.
        await history.setPlayed(true, for: id(1, 3))
        #expect(number(await history.nextEpisode(in: show)) == "s1e5")

        // After the last of season 1 comes the first of season 2.
        clock.advance(60)
        await history.setPlayed(true, for: id(1, 5))
        #expect(number(await history.nextEpisode(in: show)) == "s2e1")

        // After the last episode of all there is none.
        clock.advance(60)
        await history.setPlayed(true, for: id(2, 2))
        #expect(await history.nextEpisode(in: show) == nil)
    }

    @Test func specialsAreSkipped() async {
        let clock = TestClock()
        let history = WatchHistoryStore(file: nil, now: { clock.now })
        let show = F.entry(catalogs, health: allOnline)

        // Watching a special does not move what is next, even when it is
        // the most recent thing watched.
        await history.setPlayed(true, for: id(1, 1))
        clock.advance(60)
        await history.setPlayed(true, for: id(0, 1))
        #expect(number(await history.nextEpisode(in: show)) == "s1e2")

        // Only a special watched: the show has not been started.
        let other = WatchHistoryStore(file: nil, now: { t0 })
        await other.record(position: 300, duration: 1200, for: id(0, 1))
        #expect(await other.nextEpisode(in: show)?.kind == .start)
        #expect(await other.nextEpisodes(in: [show]).isEmpty)

        // A show with only specials has no next episode.
        let specials = F.entry(
            [F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1002", season: 0, episodes: [1, 2])])], health: allOnline
        )
        #expect(await history.nextEpisode(in: specials) == nil)
    }

    @Test func theNextEpisodeMayComeFromAnotherRemote() async throws {
        let history = WatchHistoryStore(file: nil, now: { t0 })
        // Episode 1 is only on a; the next one is on a and b, and a is gone.
        await history.record(position: 1190, duration: 1200, for: id(1, 1))
        let health: HealthSnapshot = [F.a: .offline(lastSeen: t0), F.b: F.online(20), F.c: F.online(30)]
        let next = try #require(await history.nextEpisode(in: F.entry(catalogs, health: health)))
        #expect(number(next) == "s1e2")
        #expect(next.episode.isPlayable)
        #expect(next.episode.nearestCopy?.remoteID == F.b)
    }

    @Test func theNextEpisodeIsGivenEvenWhenItCannotBePlayedNow() async throws {
        let history = WatchHistoryStore(file: nil, now: { t0 })
        await history.setPlayed(true, for: id(1, 5))
        let health: HealthSnapshot = [F.a: F.online(10), F.b: F.online(20), F.c: .offline(lastSeen: t0)]
        let next = try #require(await history.nextEpisode(in: F.entry(catalogs, health: health)))
        #expect(number(next) == "s2e1")
        #expect(next.episode.isPlayable == false)
        #expect(next.episode.lastSeen == t0)
    }

    @Test func itFollowsTheMostRecentActivityNotTheHighestNumber() async {
        let clock = TestClock()
        let history = WatchHistoryStore(file: nil, now: { clock.now })
        let show = F.entry(catalogs, health: allOnline)

        // Watched to season 2 long ago, then started over.
        await history.setPlayed(true, for: [id(1, 1), id(1, 2), id(1, 3), id(1, 5), id(2, 1)])
        #expect(number(await history.nextEpisode(in: show)) == "s2e2")
        clock.advance(86400)
        await history.record(position: 1190, duration: 1200, for: id(1, 1))
        let next = await history.nextEpisode(in: show)
        #expect(number(next) == "s1e2")
        #expect(next?.kind == .next)
        #expect(next?.position == 0)

        // Putting an episode back to unplayed is not watching it.
        clock.advance(60)
        await history.setPlayed(false, for: id(2, 1))
        #expect(number(await history.nextEpisode(in: show)) == "s1e2")
    }

    @Test func anEpisodeLeftPartwayEarlierResumesWhenItsTurnComes() async {
        let clock = TestClock()
        let history = WatchHistoryStore(file: nil, now: { clock.now })
        await history.record(position: 250, duration: 1200, for: id(1, 2))
        clock.advance(60)
        await history.setPlayed(true, for: id(1, 1))
        let next = await history.nextEpisode(in: F.entry(catalogs, health: allOnline))
        #expect(number(next) == "s1e2")
        #expect(next?.kind == .next)
        #expect(next?.position == 250)
    }

    @Test func importedHistoryCountsAndTheAppsOwnStillWins() async {
        let history = WatchHistoryStore(file: nil, now: { t0 })
        let show = F.entry(catalogs, health: allOnline)
        // What a server remembered, with no dates at all: the furthest
        // episode stands.
        await history.fillGaps(with: [id(1, 1), id(1, 2), id(1, 3)].map {
            WatchEntry(id: $0, position: 0, isPlayed: true, updatedAt: WatchHistoryImporter.undated, origin: .imported)
        })
        #expect(number(await history.nextEpisode(in: show)) == "s1e5")

        // The app's own, newer, activity leads from then on.
        await history.record(position: 100, duration: 1200, for: id(1, 2))
        let next = await history.nextEpisode(in: show)
        #expect(number(next) == "s1e2")
        #expect(next?.kind == .resume)
    }

    @Test func startedShowsAreListedMostRecentFirst() async {
        let clock = TestClock()
        let history = WatchHistoryStore(file: nil, now: { clock.now })
        let first = F.entry(catalogs, health: allOnline)
        let second = F.entry([F.catalog(F.a, shows: [F.show(F.a, "a2", "Other", tmdb: "1002", episodes: [1, 2])])], health: allOnline)
        let untouched = F.entry([F.catalog(F.a, shows: [F.show(F.a, "a3", "Third", tmdb: "1003", episodes: [1])])], health: allOnline)
        let finished = F.entry([F.catalog(F.a, shows: [F.show(F.a, "a4", "Done", tmdb: "1004", episodes: [1])])], health: allOnline)

        await history.setPlayed(true, for: id(1, 1))
        clock.advance(60)
        await history.setPlayed(true, for: .episode(EpisodeNumber(season: 1, episode: 1), of: .tmdb("1002")))
        clock.advance(60)
        await history.setPlayed(true, for: .episode(EpisodeNumber(season: 1, episode: 1), of: .tmdb("1004")))

        let list = await history.nextEpisodes(in: [first, second, untouched, finished])
        #expect(list.map(\.showID) == [.tmdb("1002"), .tmdb("1001")])
        #expect(list.map { number($0) } == ["s1e2", "s1e2"])
    }
}

/// Stands in for the servers' own played state of episodes.
private final class FakeEpisodeServers: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [RemoteID: [RemoteEpisodePlayState]] = [:]
    private var films: [RemoteID: [RemotePlayState]] = [:]
    private var failing = false
    private var counts: [String: Int] = [:]

    struct Unreachable: Error {}

    func set(_ id: RemoteID, _ states: [RemoteEpisodePlayState]) {
        lock.withLock { self.states[id] = states }
    }

    func set(_ id: RemoteID, films: [RemotePlayState]) {
        lock.withLock { self.films[id] = films }
    }

    func setEpisodesFailing(_ failing: Bool) {
        lock.withLock { self.failing = failing }
    }

    func fetches(_ kind: String) -> Int {
        lock.withLock { counts[kind] ?? 0 }
    }

    func episodes(_ id: RemoteID) throws -> [RemoteEpisodePlayState] {
        try lock.withLock {
            counts["episodes", default: 0] += 1
            if failing { throw Unreachable() }
            return states[id] ?? []
        }
    }

    func films(_ id: RemoteID) -> [RemotePlayState] {
        lock.withLock {
            counts["films", default: 0] += 1
            return films[id] ?? []
        }
    }
}

@Suite struct EpisodeImportTests {
    typealias F = Fixtures

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func credential(_ server: String) -> Credential {
        Credential(
            remote: Remote(
                address: RemoteAddress(host: "127.0.0.1", port: 9),
                serverID: "server-\(server)", serverName: server, userID: "user", username: "viewer", deviceID: "tests"
            ),
            token: "token"
        )
    }

    private func remotes(_ servers: String...) -> RemoteStore {
        let credentials = InMemoryCredentialStore()
        for server in servers { credentials.save(credential(server)) }
        return RemoteStore(credentials: credentials, identity: ClientIdentity(deviceName: "tests"))
    }

    private func importer(_ store: RemoteStore, _ history: WatchHistoryStore, _ servers: FakeEpisodeServers) -> WatchHistoryImporter {
        WatchHistoryImporter(
            store: store, history: history,
            fetch: { servers.films($0) }, fetchEpisodes: { try servers.episodes($0) }
        )
    }

    private func state(
        _ remote: RemoteID, _ item: String, _ season: Int?, _ episode: Int?, last: Int? = nil,
        tmdb: String? = "1001", tvdb: String? = nil, imdb: String? = nil, series: String = "series",
        runtime: TimeInterval? = 1200, played: Bool = false, position: TimeInterval = 0, at date: Date?
    ) -> RemoteEpisodePlayState {
        RemoteEpisodePlayState(
            copyID: CopyID(remoteID: remote, itemID: item), showCopyID: CopyID(remoteID: remote, itemID: series),
            showTMDBID: tmdb, showTVDBID: tvdb, showIMDBID: imdb,
            season: season, episode: episode, lastEpisode: last,
            runtime: runtime, isPlayed: played, position: position, lastPlayedAt: date
        )
    }

    private func id(_ season: Int, _ episode: Int, of show: ShowID = .tmdb("1001")) -> MovieID {
        .episode(EpisodeNumber(season: season, episode: episode), of: show)
    }

    @Test func episodesAreImportedUnderTheirShowsIDAndNumber() async throws {
        let store = remotes("a")
        let servers = FakeEpisodeServers()
        servers.set(F.a, [
            state(F.a, "e1", 1, 1, tvdb: "5001", played: true, at: t0),
            state(F.a, "e2", 1, 2, tvdb: "5001", position: 300, at: t0 + 60),
            state(F.a, "e3", 1, 3, at: nil),
        ])
        let history = WatchHistoryStore(file: nil, now: { t0 + 999 })
        let changed = try await importer(store, history, servers).importAgain(from: F.a)

        #expect(changed.map(\.id.rawValue).sorted() == ["tmdb:1001/s1e1", "tmdb:1001/s1e2"])
        let first = try #require(await history.entry(for: [id(1, 1)]))
        #expect(first.isPlayed)
        #expect(first.origin == .imported)
        #expect(first.updatedAt == t0)
        let second = try #require(await history.entry(for: [id(1, 2)]))
        #expect(!second.isPlayed)
        #expect(second.position == 300)
        #expect(second.duration == 1200)
        #expect(await history.hasImportedShows(from: F.a))
    }

    @Test func theAppsOwnEpisodeHistoryIsLeftAlone() async throws {
        let store = remotes("a")
        let servers = FakeEpisodeServers()
        servers.set(F.a, [
            state(F.a, "e1", 1, 1, tvdb: "5001", played: true, at: t0 + 3600),
            state(F.a, "e2", 1, 2, tvdb: "5001", played: true, at: t0 + 3600),
        ])
        let history = WatchHistoryStore(file: nil, now: { t0 })
        await history.record(position: 200, duration: 1200, for: id(1, 1))
        // Recorded when the show was only known by its TVDB ID.
        await history.record(position: 500, duration: 1200, for: id(1, 2, of: .tvdb("5001")))

        let changed = try await importer(store, history, servers).importAgain(from: F.a)
        #expect(changed.isEmpty)
        #expect(await history.entry(for: [id(1, 1)])?.position == 200)
        #expect(await history.entry(for: [id(1, 2)]) == nil)
        #expect(await history.entries.allSatisfy { $0.origin == .app })
    }

    @Test func whenServersDisagreeAboutAnEpisodeTheMostRecentActivityWins() async throws {
        for order in [["a", "b"], ["b", "a"]] {
            let store = remotes("a", "b")
            let servers = FakeEpisodeServers()
            servers.set(F.a, [state(F.a, "a-e1", 1, 1, position: 300, at: t0)])
            // Server b knows the show by another ID as well, and its item
            // for the episode is another one: the number is what matches.
            servers.set(F.b, [state(F.b, "b-e1", 1, 1, imdb: "tt0000001", played: true, at: t0 + 60)])
            let history = WatchHistoryStore(file: nil, now: { t0 })
            let importer = importer(store, history, servers)
            for server in order {
                try await importer.importAgain(from: RemoteID(rawValue: "server-\(server)-user"))
            }
            let entry = try #require(await history.entry(for: [id(1, 1)]))
            #expect(entry.isPlayed, "imported in the order \(order)")
            #expect(entry.updatedAt == t0 + 60)
            #expect(await history.entries.count == 1)
        }
    }

    @Test func aPlayedFileOfSeveralEpisodesMarksEachOfThem() async throws {
        let store = remotes("a")
        let servers = FakeEpisodeServers()
        servers.set(F.a, [
            state(F.a, "double", 1, 1, last: 2, runtime: 2400, played: true, at: t0),
            // Stopped partway through: only its first episode is in progress.
            state(F.a, "another", 1, 3, last: 4, runtime: 2400, position: 900, at: t0),
            // Past nine tenths counts as played, like the app's own rule.
            state(F.a, "third", 1, 5, last: 6, runtime: 2400, position: 2200, at: t0),
        ])
        let history = WatchHistoryStore(file: nil, now: { t0 })
        try await importer(store, history, servers).importAgain(from: F.a)

        #expect(await history.entry(for: [id(1, 1)])?.isPlayed == true)
        #expect(await history.entry(for: [id(1, 2)])?.isPlayed == true)
        #expect(await history.entry(for: [id(1, 3)])?.position == 900)
        #expect(await history.entry(for: [id(1, 4)]) == nil)
        #expect(await history.entry(for: [id(1, 5)])?.isPlayed == true)
        #expect(await history.entry(for: [id(1, 6)])?.isPlayed == true)
        #expect(await history.entry(for: [id(1, 6)])?.position == 0)
    }

    @Test func episodesOfAShowWithNoIDsOrWithNoNumberKeepToTheirRemote() async throws {
        let store = remotes("a")
        let servers = FakeEpisodeServers()
        servers.set(F.a, [
            state(F.a, "e1", 2, 4, tmdb: nil, series: "lonely", played: true, at: t0),
            state(F.a, "extra", nil, nil, played: true, at: t0),
        ])
        let history = WatchHistoryStore(file: nil, now: { t0 })
        let changed = try await importer(store, history, servers).importAgain(from: F.a)
        #expect(changed.map(\.id.rawValue).sorted() == ["copy:server-a-user/extra", "copy:server-a-user/lonely/s2e4"])

        // They are the IDs the merged catalog gives the same episodes.
        let show = ShowMerger.merge([F.catalog(F.a, shows: [
            F.show(F.a, "lonely", season: 2, episodes: [], [F.episode(F.a, "e1", 2, 4)]),
        ])])[0]
        #expect(await history.entry(for: show.episodes[0])?.isPlayed == true)
    }

    @Test func importedEpisodesDecideWhatIsNext() async throws {
        let store = remotes("a")
        let servers = FakeEpisodeServers()
        servers.set(F.a, [
            state(F.a, "e1", 1, 1, played: true, at: t0),
            state(F.a, "e2", 1, 2, played: true, at: t0 + 60),
        ])
        let history = WatchHistoryStore(file: nil, now: { t0 })
        try await importer(store, history, servers).importAgain(from: F.a)

        // Episode 3 is on another remote than the ones watched.
        let show = F.entry(
            [
                F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [1, 2])]),
                F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: "1001", episodes: [3])]),
            ],
            health: [F.a: .offline(lastSeen: nil), F.b: F.online(10)]
        )
        let next = try #require(await history.nextEpisode(in: show))
        #expect(next.episode.episode.number == EpisodeNumber(season: 1, episode: 3))
        #expect(next.episode.nearestCopy?.remoteID == F.b)
    }

    @Test func aRemoteImportedBeforeShowsExistedHasItsEpisodesImportedOnce() async throws {
        let store = remotes("a")
        let servers = FakeEpisodeServers()
        servers.set(F.a, [state(F.a, "e1", 1, 1, played: true, at: t0)])
        let cloud = FakeCloud()
        let history = WatchHistoryStore(file: nil, sync: cloud, now: { t0 })
        // As the films-only version left it.
        await history.markImported(from: F.a)
        #expect(await history.hasImportedShows(from: F.a) == false)

        let importer = importer(store, history, servers)
        await importer.importNew()
        #expect(await history.entry(for: [id(1, 1)])?.isPlayed == true)
        #expect(await history.hasImportedShows(from: F.a))
        // The films were not read again, and nothing runs a second time.
        #expect(servers.fetches("films") == 0)
        await importer.importNew()
        #expect(servers.fetches("episodes") == 1)

        // The note reaches another device, which then does not import.
        #expect(await cloud.entries.keys.map(\.rawValue).sorted() == ["import:server-a-user", "import:shows:server-a-user", "tmdb:1001/s1e1"])
        let iPad = WatchHistoryStore(file: nil, sync: cloud, now: { t0 })
        try await iPad.synchronize()
        #expect(await iPad.hasImported(from: F.a))
        #expect(await iPad.hasImportedShows(from: F.a))
        #expect(await iPad.entries.map(\.id) == [id(1, 1)])
    }

    @Test func aFailedEpisodeImportIsTriedAgainWithoutReadingFilmsAgain() async throws {
        let store = remotes("a")
        let servers = FakeEpisodeServers()
        servers.set(F.a, films: [RemotePlayState(copyID: CopyID(remoteID: F.a, itemID: "m1"), tmdbID: "10378", isPlayed: true, lastPlayedAt: t0)])
        servers.set(F.a, [state(F.a, "e1", 1, 1, played: true, at: t0)])
        servers.setEpisodesFailing(true)
        let directory = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "history.json")
        let history = WatchHistoryStore(file: file, now: { t0 })
        let importer = importer(store, history, servers)

        await importer.importNew()
        #expect(await history.hasImported(from: F.a))
        #expect(await history.hasImportedShows(from: F.a) == false)
        #expect(await history.entries.map(\.id) == [.tmdb("10378")])

        servers.setEpisodesFailing(false)
        await importer.importNew()
        #expect(servers.fetches("films") == 1)
        #expect(await history.hasImportedShows(from: F.a))
        #expect(await history.entry(for: [id(1, 1)])?.isPlayed == true)

        // Both notes survive a relaunch.
        let relaunched = WatchHistoryStore(file: file, now: { t0 })
        #expect(await relaunched.hasImported(from: F.a))
        #expect(await relaunched.hasImportedShows(from: F.a))
    }
}
