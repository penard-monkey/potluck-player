// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Downloads
import Foundation
import Merging
import Remotes
import Testing
@testable import WatchHistory

private typealias F = Fixtures
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

/// Something watched before is watched again: it stays watched, its place is
/// kept, and finishing it clears the place.
@Suite struct WatchedAgainTests {
    private func id(_ season: Int, _ episode: Int) -> MovieID {
        .episode(EpisodeNumber(season: season, episode: episode), of: .tmdb("1001"))
    }

    /// Watched when its only server gave the IMDb ID; another server has
    /// since brought the TMDB ID, which history is now kept under.
    @Test(arguments: [WatchEntry.Origin.app, .imported])
    func aFilmWatchedUnderAnotherOfItsIDsStaysWatched(_ origin: WatchEntry.Origin) async throws {
        let clock = TestClock()
        let history = WatchHistoryStore(file: nil, now: { clock.now })
        let film = try #require(MovieMerger.merge([
            F.catalog(F.a, [F.copy(F.a, "1", "Film", tmdb: "7", imdb: "tt7", runtime: 1000)]),
        ]).first)
        #expect(film.id == .tmdb("7"))
        if origin == .app {
            await history.setPlayed(true, for: .imdb("tt7"))
        } else {
            await history.fillGaps(with: [WatchEntry(id: .imdb("tt7"), position: 0, isPlayed: true, updatedAt: clock.now)])
        }

        clock.advance(60)
        let session = PlaybackSession(movie: film, copy: film.copies[0], connection: nil, history: history)
        await session.stopped(at: .seconds(500))
        let halfway = await history.entry(for: film.allIDs)
        #expect(halfway?.isPlayed == true)
        #expect(halfway?.position == 500)

        clock.advance(60)
        await session.stopped(at: .seconds(990))
        let finished = await history.entry(for: film.allIDs)
        #expect(finished?.isPlayed == true)
        #expect(finished?.position == 0)

        // Put back to unwatched, it is not taken for watched again.
        clock.advance(60)
        await history.setPlayed(false, for: film.id)
        clock.advance(60)
        await session.stopped(at: .seconds(300))
        #expect(await history.entry(for: film.allIDs)?.isPlayed == false)
    }

    @Test func anEpisodeWatchedUnderTheShowsOtherIDStaysWatched() async throws {
        let clock = TestClock()
        let history = WatchHistoryStore(file: nil, now: { clock.now })
        let show = ShowMerger.merge([
            F.catalog(F.a, shows: [F.show(F.a, "s", tmdb: "1001", tvdb: "5001", episodes: [1])]),
        ])[0]
        let first = show.episodes[0]
        await history.setPlayed(true, for: .episode(EpisodeNumber(season: 1, episode: 1), of: .tvdb("5001")))
        clock.advance(60)
        let session = PlaybackSession(episode: first, copy: first.copies[0], connection: nil, history: history)
        await session.stopped(at: .seconds(100))
        #expect(await history.entry(for: first)?.isPlayed == true)
        #expect(await history.entry(for: first)?.position == 100)
    }

    /// A show watched to its end: the episode being watched again is next,
    /// as the film of a watched collection is.
    @Test func aWatchedShowResumesTheEpisodeStoppedPartwayAgain() async {
        let clock = TestClock()
        let history = WatchHistoryStore(file: nil, now: { clock.now })
        let show = F.entry([F.catalog(F.a, shows: [F.show(F.a, "s", tmdb: "1001", episodes: [1, 2, 3])])], health: [F.a: F.online(5)])
        await history.setPlayed(true, for: [id(1, 1), id(1, 2), id(1, 3)])
        #expect(await history.nextEpisode(in: show) == nil)
        clock.advance(60)
        await history.record(position: 400, duration: 1200, for: id(1, 2))
        let next = await history.nextEpisode(in: show)
        #expect(next?.id == id(1, 2))
        #expect(next?.kind == .resume)
        #expect(next?.position == 400)
    }

    /// A file of two episodes, watched again to its end from its second:
    /// the first keeps no place from an earlier time.
    @Test func finishingAFileOfSeveralEpisodesClearsEveryPlace() async {
        let clock = TestClock()
        let history = WatchHistoryStore(file: nil, now: { clock.now })
        await history.setPlayed(true, for: [id(1, 1), id(1, 2)])
        clock.advance(60)
        await history.record(position: 700, duration: 2400, forEpisodes: [id(1, 1), id(1, 2)])
        clock.advance(60)
        await history.record(position: 2300, duration: 2400, forEpisodes: [id(1, 2), id(1, 1)])
        #expect(await history.entry(for: [id(1, 1)])?.position == 0)
        #expect(await history.entry(for: [id(1, 1)])?.isPlayed == true)
    }

    /// A server's own mark: an episode played there and stopped partway
    /// through again keeps both, as a film does.
    @Test func aServersWatchedEpisodeKeepsItsPlace() {
        let state = RemoteEpisodePlayState(
            copyID: CopyID(remoteID: F.a, itemID: "e"), showCopyID: CopyID(remoteID: F.a, itemID: "s"), showTMDBID: "1001",
            season: 1, episode: 1, lastEpisode: 2, runtime: 2400, isPlayed: true, position: 700, lastPlayedAt: t0
        )
        let entries = WatchHistoryImporter.entries(from: state).map(\.entry)
        #expect(entries.map(\.isPlayed) == [true, true])
        #expect(entries.map(\.position) == [700, 0])
    }

    @Test func aDownloadWatchedAgainSaysBoth() {
        let again = WatchEntry(id: .tmdb("7"), position: 25, isPlayed: true, updatedAt: t0)
        let watch = DownloadWatch([again], runtime: 100)
        #expect(watch.isPlayed)
        #expect(watch.position == 25)
        #expect(watch.progress == 0.25)
    }
}
