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

/// What was open when the app was closed, kept to come back paused.
@Suite struct OpenPlaybackTests {
    typealias F = Fixtures
    private let saved = Date(timeIntervalSince1970: 1_800_000_000)

    private var catalog: PlaylistCatalog {
        let health: HealthSnapshot = [F.a: F.online(10)]
        let films = MovieMerger.merge([F.catalog(F.a, [F.copy(F.a, "a1", "Big Buck Bunny", tmdb: "10378")])])
        let shows = ShowMerger.merge([F.catalog(F.a, shows: [F.show(F.a, "s", tmdb: "1001", episodes: [1, 2])])])
        return PlaylistCatalog(
            films: films.map { LibraryEntry(movie: $0, health: health) }, shows: shows.map { ShowEntry(show: $0, health: health) }
        )
    }

    private func open(_ entry: PlaylistEntry, list: OpenPlayback.List? = nil, mini: Bool = false) -> OpenPlayback {
        OpenPlayback(entry, list: list, position: 95, isMini: mini, savedAt: saved)
    }

    private func film() throws -> PlaylistEntry { .film(try #require(catalog.film(.tmdb("10378")))) }

    private func watched(_ position: TimeInterval, played: Bool = false, after seconds: TimeInterval, _ origin: WatchEntry.Origin = .app) -> WatchEntry {
        WatchEntry(id: .tmdb("10378"), position: position, isPlayed: played, updatedAt: saved + seconds, origin: origin)
    }

    @Test func aFilmIsKeptAndFoundAgain() throws {
        let file = F.temporaryDirectory().appending(path: "new/open-playback.json")
        #expect(OpenPlayback.load(from: file) == nil)
        let open = open(try film(), list: .collection(CollectionID(rawValue: "tmdb:1"), seed: 7), mini: true)
        try open.save(to: file)
        let loaded = try #require(OpenPlayback.load(from: file))
        #expect(loaded == open)
        #expect(loaded.entry(in: catalog)?.id == .tmdb("10378"))
        #expect(loaded.entry(in: PlaylistCatalog(films: [], shows: [])) == nil)
    }

    @Test func anEpisodeIsFoundInItsShow() throws {
        let show = try #require(catalog.show(.tmdb("1001")))
        let episode = try #require(show.episode(for: MovieID(rawValue: "tmdb:1001/s1e2")))
        #expect(open(.episode(episode, of: show), list: .show).entry(in: catalog)?.id.rawValue == "tmdb:1001/s1e2")
    }

    /// The version picked in Downloads is kept; one noted before there was
    /// any still loads.
    @Test func theVersionPickedIsKept() throws {
        let file = F.temporaryDirectory().appending(path: "open-playback.json")
        let version = UUID()
        let open = OpenPlayback(try film(), list: nil, position: 95, isMini: false, version: version, savedAt: saved)
        try open.save(to: file)
        #expect(OpenPlayback.load(from: file)?.version == version)
        #expect(open.titleID == .tmdb("10378"))

        var fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        fields["version"] = nil
        try JSONSerialization.data(withJSONObject: fields).write(to: file)
        let older = try #require(OpenPlayback.load(from: file))
        #expect(older.version == nil)
        #expect(older.position == 95)
    }

    /// A playlist played from one of its rows keeps the row; one noted by an
    /// earlier version has none and still loads.
    @Test func theRowAPlaylistWasPlayedFromIsKept() throws {
        let file = F.temporaryDirectory().appending(path: "open-playback.json")
        let night = PlaylistID(rawValue: "night")
        let open = open(try film(), list: .playlist(night, seed: nil, from: .film(.tmdb("10378"))))
        try open.save(to: file)
        #expect(OpenPlayback.load(from: file) == open)
        let shuffled = self.open(try film(), list: .playlist(night, seed: 7, from: .film(.tmdb("9761")), first: .tmdb("9761")))
        try shuffled.save(to: file)
        #expect(OpenPlayback.load(from: file) == shuffled)
        let whole = #"{"position":30,"title":{"film":{"_0":"tmdb:10378"}},"savedAt":1,"isMini":false,"list":{"playlist":{"_0":"night","seed":7}}}"#
        try Data(whole.utf8).write(to: file)
        #expect(OpenPlayback.load(from: file)?.list == .playlist(night, seed: 7))
        let older = #"{"position":30,"title":{"film":{"_0":"tmdb:10378"}},"savedAt":1,"isMini":false,"list":{"playlist":{"_0":"night"}}}"#
        try Data(older.utf8).write(to: file)
        #expect(OpenPlayback.load(from: file)?.list == .playlist(night, seed: nil))
    }

    @Test func aFileThatIsNotOneIsNothing() throws {
        let file = F.temporaryDirectory().appending(path: "open-playback.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"title\":3}".utf8).write(to: file)
        #expect(OpenPlayback.load(from: file) == nil)
    }

    @Test func itComesBackWhereItWas() throws {
        let open = open(try film())
        #expect(open.place(given: nil) == 95)
        // Its own last save in the history, and what a server said.
        #expect(open.place(given: watched(90, after: 5)) == 95)
        #expect(open.place(given: watched(300, after: 900, .imported)) == 95)
    }

    @Test func watchedFurtherElsewhereItComesBackThere() throws {
        #expect(open(try film()).place(given: watched(300, after: 900)) == 300)
    }

    @Test func finishedElsewhereItDoesNotComeBack() throws {
        #expect(open(try film()).place(given: watched(0, played: true, after: 900)) == nil)
    }
}
