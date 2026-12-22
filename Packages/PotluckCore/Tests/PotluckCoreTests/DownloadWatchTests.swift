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
import Testing
import WatchHistory

/// What the Downloads page says has been watched.
@Suite struct DownloadWatchTests {
    typealias F = Fixtures

    private static func watch(_ id: String, position: TimeInterval = 0, duration: TimeInterval? = nil, played: Bool = false) -> WatchEntry {
        WatchEntry(id: MovieID(rawValue: id), position: position, duration: duration, isPlayed: played, updatedAt: Date(timeIntervalSince1970: 0))
    }

    /// Season 1 of three episodes, known by two IDs.
    private static let show: MergedShow = {
        let copy = ShowCopy(
            remoteID: F.a, itemID: "series", title: "Potluck Test Show", tmdbID: "4242", tvdbID: "77",
            episodes: (1 ... 3).map { F.episode(F.a, "e\($0)", 1, $0) }
        )
        return F.entry([F.catalog(F.a, shows: [copy])], health: [F.a: F.online(10)]).show
    }()

    private static func download(_ id: String, others: [String] = [], done: Bool = true) -> Download {
        var download = Download(
            item: .episode(MovieID(rawValue: id), show: ShowID(rawValue: "tvdb:77")), title: "Potluck Test Show", quality: .p720
        )
        if !others.isEmpty { download.otherEpisodes = others.map(MovieID.init(rawValue:)) }
        if done { download.finished() }
        return download
    }

    @Test func aFilmIsWatchedPartwayOrNeither() {
        #expect(DownloadWatch([nil], runtime: 100) == DownloadWatch([Self.watch("tmdb:1")], runtime: 100))
        #expect(DownloadWatch([nil], runtime: 100).progress == nil)
        let partway = DownloadWatch([Self.watch("tmdb:1", position: 25)], runtime: 100)
        #expect(partway.progress == 0.25)
        #expect(partway.position == 25)
        #expect(!partway.isPlayed)
        let played = DownloadWatch([Self.watch("tmdb:1", played: true)], runtime: 100)
        #expect(played.isPlayed)
        #expect(played.progress == nil)
    }

    @Test func theLengthInHistoryComesBeforeTheDownloads() {
        #expect(DownloadWatch([Self.watch("tmdb:1", position: 50, duration: 200)], runtime: 100).progress == 0.25)
        // No length known: stopped somewhere, with no bar.
        let unknown = DownloadWatch([Self.watch("tmdb:1", position: 50)], runtime: nil)
        #expect(unknown.progress == nil)
        #expect(unknown.position == 50)
    }

    @Test func aFileOfSeveralEpisodesIsWatchedOnceAllOfThemAre() {
        let first = Self.watch("tmdb:4242/s1e1", played: true)
        #expect(!DownloadWatch([first, nil], runtime: 100).isPlayed)
        #expect(DownloadWatch([first, Self.watch("tmdb:4242/s1e2", played: true)], runtime: 100).isPlayed)
        #expect(DownloadWatch([nil, Self.watch("tmdb:4242/s1e2", position: 10)], runtime: 100).progress == 0.1)
    }

    @Test func historyIsLookedUpUnderEveryIDOfTheTitleOrTheDownloadsOwn() {
        let download = Self.download("tvdb:77/s1e2")
        let known = download.watchIDs(show: Self.show)
        #expect(known.count == 1)
        #expect(Set(known[0]) == [MovieID(rawValue: "tmdb:4242/s1e2"), MovieID(rawValue: "tvdb:77/s1e2")])
        #expect(known[0].first == Self.show.episode(for: download.item.historyID)?.id)
        // Gone from the library.
        #expect(download.watchIDs() == [[MovieID(rawValue: "tvdb:77/s1e2")]])
        let film = Download(item: .film(.tmdb("10378")), title: "Film", quality: .p720)
        #expect(film.watchIDs() == [[.tmdb("10378")]])
    }

    @Test func aGroupCountsTheEpisodesOnTheDevice() {
        let downloads = [
            Self.download("tvdb:77/s1e1", others: ["tvdb:77/s1e2"]),
            // The same episode in another file counts once.
            Self.download("tvdb:77/s1e2"),
            Self.download("tvdb:77/s1e3", done: false),
        ]
        let watched: Set<MovieID> = [MovieID(rawValue: "tmdb:4242/s1e2"), MovieID(rawValue: "tmdb:4242/s1e3")]
        let count = DownloadWatchCount(of: downloads, ids: { $0.watchIDs(show: Self.show) }, isPlayed: { $0.contains(where: watched.contains) })
        #expect(count.downloaded == 2)
        #expect(count.watched == 1)
    }
}
