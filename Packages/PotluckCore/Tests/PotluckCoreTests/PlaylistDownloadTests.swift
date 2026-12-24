// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
@testable import Downloads
import Foundation
import HealthChecks
import Merging
import Remotes
import Testing
import WatchHistory

/// Downloading a playlist, and keeping it downloaded.
@Suite struct PlaylistDownloadTests {
    typealias F = Fixtures

    private static let fileSize: Int64 = 40_000_000
    private static let showID = ShowID.tmdb("4242")

    private static func source(_ id: String) -> MovieCopy.Source {
        MovieCopy.Source(id: id, container: "mkv", sizeInBytes: fileSize, video: VideoInfo(width: 3840, height: 2160))
    }

    /// Films 1 to `films`, and a show with a special, a first season whose
    /// episodes 1 and 2 share a file, and a second of `secondSeason`.
    private static func catalog(
        films: Int = 3, secondSeason: Int = 1, health: RemoteHealth = F.online(10)
    ) -> PlaylistCatalog {
        func episode(_ season: Int, _ number: Int, last: Int? = nil) -> EpisodeCopy {
            var copy = F.episode(F.a, "s\(season)e\(number)", season, number, last: last)
            copy.sources = [source("s\(season)e\(number)")]
            return copy
        }
        let movies = (1 ... films).map { number in
            var copy = F.copy(F.a, "film-\(number)", "Film \(number)", tmdb: "\(number)", imdb: "tt\(number)", runtime: 600)
            copy.sources = [source("film-\(number)")]
            return copy
        }
        let episodes = [episode(0, 1), episode(1, 1, last: 2), episode(1, 3)] + (1 ... secondSeason).map { episode(2, $0) }
        let show = ShowCopy(remoteID: F.a, itemID: "series", title: "Potluck Test Show", tmdbID: "4242", episodes: episodes)
        let merged = MovieMerger.merge([F.catalog(F.a, movies)]).map { LibraryEntry(movie: $0, health: [F.a: health]) }
        return PlaylistCatalog(films: merged, shows: [F.entry([F.catalog(F.a, shows: [show])], health: [F.a: health])])
    }

    private static func film(_ number: Int) -> PlaylistItemID { .film(.tmdb("\(number)")) }

    private static func ids(_ downloads: [Download]) -> [String] {
        downloads.map(\.item.historyID.rawValue)
    }

    private static func entries(_ items: [PlaylistItemID], in catalog: PlaylistCatalog) -> [PlaylistEntry] {
        PlaybackQueue(rows: catalog.rows(for: items)).entries
    }

    /// Playlists, a list of downloads and the keep, as the app has them.
    private actor Device {
        let store: DownloadStore
        let kept: KeptPlaylists
        let playlists = PlaylistsStore(file: nil)
        var catalog: PlaylistCatalog

        init(folder: URL, catalog: PlaylistCatalog) {
            store = DownloadStore(dataDirectory: folder)
            kept = KeptPlaylists(dataDirectory: folder)
            self.catalog = catalog
        }

        func setCatalog(_ catalog: PlaylistCatalog) { self.catalog = catalog }

        func pickUp() async {
            let store = store
            await kept.pickUp(
                from: await playlists.snapshot, in: catalog, existing: { await store.all }, queue: { _ = await store.add($0.downloads) }
            )
        }
    }

    // MARK: Planning

    @Test func aPlaylistIsEverythingItPlaysInItsOrder() {
        let catalog = Self.catalog()
        let items = [Self.film(2), .show(Self.showID), .season(0, of: Self.showID), Self.film(1), .episode(EpisodeNumber(season: 1, episode: 3), of: Self.showID)]
        let batch = PlaylistBatch(Self.entries(items, in: catalog), at: .p480, existing: [], detail: { _ in "detail" })
        // Episode 2 comes in episode 1's file; the special only from its
        // season; episode 3 once.
        #expect(Self.ids(batch.downloads) == [
            "tmdb:2", "tmdb:4242/s1e1", "tmdb:4242/s1e3", "tmdb:4242/s2e1", "tmdb:4242/s0e1", "tmdb:1",
        ])
        #expect(batch.downloads.allSatisfy { $0.quality == .p480 && $0.state == .queued })
        #expect(batch.downloads.map(\.addedAt) == batch.downloads.map(\.addedAt).sorted())
        #expect(batch.downloads[0].detail == nil)
        #expect(batch.downloads[1].detail == "detail")
        #expect(batch.alreadyThere == 1)
        #expect(batch.estimatedBytes == 6 * Self.fileSize)
        #expect(batch.waitingCount == 0)
        #expect(batch.unknownSizes == 0)
    }

    @Test func whatIsThereIsSkippedAndWhatIsOfflineWaits() {
        let catalog = Self.catalog(health: .offline(lastSeen: nil))
        // Downloaded under its other ID.
        var done = Download(item: .film(.imdb("tt1")), title: "Film 1", quality: .original)
        done.state = .done
        let entries = Self.entries([Self.film(1), Self.film(2)], in: catalog)
        let batch = PlaylistBatch(entries, at: .p720, existing: [done])
        #expect(Self.ids(batch.downloads) == ["tmdb:2"])
        #expect(batch.alreadyThere == 1)
        #expect(batch.waitingCount == 1)

        let state = EpisodeDownloadState(of: entries, in: [done] + batch.downloads)
        #expect(state.episodes == 2)
        #expect(state.downloaded == 1)
        #expect(state.active == 1)
    }

    // MARK: Keeping

    @Test func whatIsAddedLaterDownloadsAtTheSameSize() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = Device(folder: folder, catalog: Self.catalog())
        let night = await device.playlists.create(named: "Night")
        let other = await device.playlists.create(named: "Other")
        await device.playlists.add([Self.film(1)], to: night)
        await device.playlists.add([Self.film(3)], to: other)
        await device.kept.keep(night, at: .p480, sound: .language("es"))
        await device.pickUp()
        #expect(Self.ids(await device.store.all) == ["tmdb:1"])

        // On this device, or arriving from another through iCloud.
        await device.playlists.merge(PlaylistChanges(items: [
            PlaylistItem(playlist: night, item: Self.film(2), position: 2, updatedAt: .now),
        ]))
        await device.pickUp()
        await device.pickUp()
        let all = await device.store.all
        #expect(Self.ids(all) == ["tmdb:1", "tmdb:2"])
        #expect(all.allSatisfy { $0.quality == .p480 && $0.sound == .language("es") })
    }

    @Test func aDownloadRemovedOnItsOwnStaysAwayUntilAddedAgain() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = Device(folder: folder, catalog: Self.catalog())
        let night = await device.playlists.create(named: "Night")
        await device.playlists.add([Self.film(1)], to: night)
        await device.playlists.add([Self.film(2)], to: night)
        await device.kept.keep(night, at: .p720)
        await device.pickUp()
        await device.store.remove(await device.store.all[0].id)
        await device.pickUp()
        #expect(Self.ids(await device.store.all) == ["tmdb:2"])

        // Taking a title out leaves its download.
        await device.playlists.remove([Self.film(1)], from: night)
        await device.playlists.remove([Self.film(2)], from: night)
        await device.pickUp()
        #expect(Self.ids(await device.store.all) == ["tmdb:2"])

        await device.playlists.add([Self.film(1)], to: night)
        await device.pickUp()
        #expect(Self.ids(await device.store.all) == ["tmdb:2", "tmdb:1"])
    }

    @Test func aNewEpisodeOrATitleBackOnAServerDownloadsToo() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = Device(folder: folder, catalog: Self.catalog(films: 1))
        let night = await device.playlists.create(named: "Night")
        await device.playlists.add([.show(Self.showID)], to: night)
        await device.playlists.add([Self.film(2)], to: night)
        await device.kept.keep(night, at: .p480)
        // Before the library is read, nothing is known, and nothing is lost.
        await device.setCatalog(PlaylistCatalog(films: [], shows: []))
        await device.pickUp()
        #expect(await device.store.all.isEmpty)
        await device.setCatalog(Self.catalog(films: 1))
        await device.pickUp()
        #expect(await device.store.all.count == 3)
        await device.setCatalog(Self.catalog(films: 2, secondSeason: 2))
        await device.pickUp()
        #expect(Self.ids(await device.store.all).suffix(2) == ["tmdb:4242/s2e2", "tmdb:2"])
    }

    @Test func aDeletedPlaylistIsNoLongerKeptAndItsDownloadsStay() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = Device(folder: folder, catalog: Self.catalog())
        let night = await device.playlists.create(named: "Night")
        await device.playlists.add([Self.film(1)], to: night)
        await device.kept.keep(night, at: .p480)
        await device.pickUp()
        await device.playlists.delete(night)
        await device.pickUp()
        #expect(await device.kept.all.isEmpty)
        #expect(await device.store.all.count == 1)
    }

    @Test func theKeepIsReadBackAndStoppingEndsIt() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = Device(folder: folder, catalog: Self.catalog())
        let night = await device.playlists.create(named: "Night")
        await device.playlists.add([Self.film(1)], to: night)
        await device.kept.keep(night, at: .audio)
        await device.pickUp()

        let again = KeptPlaylists(dataDirectory: folder)
        let saved = await again.all
        #expect(saved == (await device.kept.all))
        #expect(saved[night]?.quality == .audio)
        #expect(saved[night]?.sound == .myLanguages)

        await device.kept.stop(night)
        await device.playlists.add([Self.film(2)], to: night)
        await device.pickUp()
        #expect(await device.store.all.count == 1)
        #expect(await KeptPlaylists(dataDirectory: folder).all.isEmpty)
    }
}
