// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Downloads
import Foundation
import Merging
import Testing
import WatchHistory

/// Playing a download whose title is no longer in the library.
@Suite struct DownloadedEntryTests {
    private static func download(_ item: DownloadItem, others: [MovieID]? = nil, detail: String? = nil, done: Bool = true) -> Download {
        var download = Download(item: item, title: "Potluck Title", detail: detail, quality: .p720, runtime: 1200)
        download.otherEpisodes = others
        if done { download.finished() }
        return download
    }

    private static func episode(_ rawValue: String) -> MovieID { MovieID(rawValue: rawValue) }

    @Test func onlyAFinishedDownloadPlays() {
        #expect(Self.download(.film(.tmdb("1")), done: false).entryOnItsOwn() == nil)
    }

    @Test func aFilmPlaysFromTheDeviceAloneAndKeepsItsHistory() async throws {
        let download = Self.download(.film(.tmdb("1")))
        let entry = try #require(download.entryOnItsOwn())
        guard case let .film(film) = entry else { Issue.record("Not a film"); return }
        #expect(film.isPlayable)
        // No server is asked for it.
        #expect(film.nearestCopy == nil)
        #expect(film.movie.title == "Potluck Title")
        #expect(film.movie.runtime == 1200)

        let history = WatchHistoryStore(file: nil)
        let session = PlaybackSession(movie: film.movie, copy: try #require(film.movie.copies.first), connection: nil, history: history)
        #expect(await session.stopped(at: .seconds(300)) == false)
        // The name the Downloads page looks it up under.
        #expect(await history.entry(for: download.watchIDs()[0])?.position == 300)
    }

    @Test func anEpisodePlaysWithNothingAfterIt() throws {
        let id = Self.episode("tmdb:4242/s2e3")
        let entry = try #require(Self.download(.episode(id, show: .tmdb("4242")), detail: "S2 E3 · Name").entryOnItsOwn(episodeTitle: "Name"))
        guard case let .episode(episode, show) = entry else { Issue.record("Not an episode"); return }
        #expect(episode.id == id)
        #expect(episode.isPlayable)
        #expect(episode.nearestCopy == nil)
        #expect(episode.episode.number?.description == "s2e3")
        #expect(episode.episode.title == "Name")
        #expect(show.show.title == "Potluck Title")

        let queue = PlaybackQueue(show: show)
        let index = try #require(queue.index(of: entry))
        #expect(!queue.hasEntry(after: index))
        #expect(!queue.hasEntry(before: index))
        #expect(queue.step(after: index).skipped.isEmpty)
    }

    /// Opened from its second episode: all of the file's are watched.
    @Test func everyEpisodeOfTheFileIsWatchedWithIt() async throws {
        let second = Self.episode("tvdb:77/s1e2")
        let others = [Self.episode("tvdb:77/s1e1"), Self.episode("tvdb:77/s1e3")]
        let entry = try #require(Self.download(.episode(second, show: ShowID(rawValue: "tvdb:77")), others: others).entryOnItsOwn())
        guard case let .episode(episode, _) = entry else { Issue.record("Not an episode"); return }

        let history = WatchHistoryStore(file: nil)
        let session = PlaybackSession(
            episode: episode.episode, copy: try #require(episode.episode.copies.first), connection: nil, history: history
        )
        await session.stopped(at: .seconds(1195))
        for id in [second] + others {
            #expect(await history.entry(for: [id])?.isPlayed == true)
        }
    }

    @Test func anEpisodeWithNoNumberPlaysToo() throws {
        let id = Self.episode("copy:server-a/item")
        let entry = try #require(Self.download(.episode(id, show: .tmdb("4242")), detail: "Extra").entryOnItsOwn())
        #expect(entry.id == id)
        #expect(entry.isPlayable)
        guard case let .episode(episode, show) = entry else { Issue.record("Not an episode"); return }
        #expect(episode.episode.title == "Extra")
        #expect(show.unnumbered.count == 1)
        #expect(PlaybackQueue(show: show).index(of: entry) == nil)
    }
}
