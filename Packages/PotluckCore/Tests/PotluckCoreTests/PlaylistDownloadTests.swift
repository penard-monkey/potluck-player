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
        await device.kept.keep(night, at: [.p480], sound: .language("es"))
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
        await device.kept.keep(night, at: [.p720])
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
        await device.kept.keep(night, at: [.p480])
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
        await device.kept.keep(night, at: [.p480])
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
        await device.kept.keep(night, at: [.audio])
        await device.pickUp()

        let again = KeptPlaylists(dataDirectory: folder)
        let saved = await again.all
        #expect(saved == (await device.kept.all))
        #expect(saved[night]?.qualities == [.audio])
        #expect(saved[night]?.sizes[0].sound == .myLanguages)

        await device.kept.stop(night)
        await device.playlists.add([Self.film(2)], to: night)
        await device.pickUp()
        #expect(await device.store.all.count == 1)
        #expect(await KeptPlaylists(dataDirectory: folder).all.isEmpty)
    }

    // MARK: Two sizes

    /// "tmdb:1 audio", in the list's order, which is the queue's.
    private static func versions(_ downloads: [Download]) -> [String] {
        downloads.map { "\($0.item.historyID.rawValue) \($0.quality.rawValue)" }
    }

    /// Everything on its way is here now, as it was asked for.
    private static func finishAll(_ store: DownloadStore) async {
        for download in await store.all where !download.isDone {
            await store.update(download.id) {
                $0.resolvedQuality = $0.quality
                $0.sourceWidth = 1920
                $0.sourceHeight = 1080
                $0.finished()
            }
        }
    }

    @Test func everyTitleAtTheLighterSizeThenEveryTitleAtTheOther() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = Device(folder: folder, catalog: Self.catalog())
        let night = await device.playlists.create(named: "Night")
        await device.playlists.add([Self.film(1)], to: night)
        await device.playlists.add([Self.film(2)], to: night)
        await device.kept.keep(night, at: [.p480, .audio])
        #expect(await device.kept.all[night]?.qualities == [.audio, .p480])
        await device.pickUp()
        await device.pickUp()
        let first = ["tmdb:1 audio", "tmdb:2 audio", "tmdb:1 480p", "tmdb:2 480p"]
        #expect(Self.versions(await device.store.all) == first)

        // Added later: both.
        await Self.finishAll(device.store)
        await device.playlists.add([Self.film(3)], to: night)
        await device.pickUp()
        #expect(Self.versions(await device.store.all) == first + ["tmdb:3 audio", "tmdb:3 480p"])

        // Read back after a relaunch, with nothing more to fetch.
        let again = KeptPlaylists(dataDirectory: folder)
        #expect(await again.all == (await device.kept.all))
        await again.pickUp(
            from: await device.playlists.snapshot, in: await device.catalog, existing: { [] }, queue: { _ in Issue.record("Nothing is new") }
        )
    }

    @Test func aSecondSizeAddedFetchesOnlyThatOne() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = Device(folder: folder, catalog: Self.catalog())
        let night = await device.playlists.create(named: "Night")
        await device.playlists.add([Self.film(1)], to: night)
        await device.playlists.add([Self.film(2)], to: night)
        await device.kept.keep(night, at: [.audio])
        await device.pickUp()
        await Self.finishAll(device.store)
        // One the person removed.
        await device.store.remove(await device.store.all[0].id)

        await device.kept.keepAlso(night, at: .p480)
        await device.pickUp()
        #expect(Self.versions(await device.store.all) == ["tmdb:2 audio", "tmdb:1 480p", "tmdb:2 480p"])

        // Removing one version of a title brings nothing back either.
        await Self.finishAll(device.store)
        await device.store.remove(await device.store.all[2].id)
        await device.pickUp()
        #expect(Self.versions(await device.store.all) == ["tmdb:2 audio", "tmdb:1 480p"])

        // Two is the most: a third takes their place.
        await device.kept.keepAlso(night, at: .p720)
        #expect(await device.kept.all[night]?.qualities == [.p720])
    }

    @Test func aLargerPictureDoesForTheSmallerButNotForTheSound() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = Device(folder: folder, catalog: Self.catalog())
        await device.store.add([
            Download(item: .film(.tmdb("1")), title: "Film 1", quality: .p1080),
            Download(item: .film(.tmdb("2")), title: "Film 2", quality: .audio),
        ])
        await Self.finishAll(device.store)
        let items = [Self.film(1), Self.film(2), Self.film(3)]
        let entries = Self.entries(items, in: await device.catalog)
        let there = await device.store.all

        let plan = PlaylistSizesBatch(entries, at: [.audio, .p480], existing: there)
        #expect(plan.parts.map { Self.versions($0.downloads) } == [["tmdb:1 audio", "tmdb:3 audio"], ["tmdb:2 480p", "tmdb:3 480p"]])
        #expect(plan.count == 4 && plan.titleCount == 3 && plan.alreadyThere == 0)
        #expect(plan.estimatedBytes == plan.parts[0].estimatedBytes + plan.parts[1].estimatedBytes)
        #expect(plan.downloads.map(\.addedAt) == plan.downloads.map(\.addedAt).sorted())
        // Every title at both, whatever is here.
        #expect(PlaylistSizesBatch(entries, at: [.audio, .p480], existing: there, scope: .everyTitle).count == 5)
        // The second beside one kept already: planned as a pair.
        #expect(Self.versions(PlaylistSizesBatch(entries, at: [.p480], besides: [.audio], existing: there).downloads) == ["tmdb:2 480p", "tmdb:3 480p"])
        // One size is what it was.
        #expect(Self.versions(PlaylistSizesBatch(entries, at: [.p480], existing: there).downloads) == ["tmdb:3 480p"])

        // What is confirmed is what is queued.
        let night = await device.playlists.create(named: "Night")
        for item in items { await device.playlists.add([item], to: night) }
        await device.kept.keep(night, at: [.audio, .p480])
        let store = device.store
        await device.kept.pickUp(
            from: await device.playlists.snapshot, in: await device.catalog, existing: { await store.all },
            queue: { await store.add($0.downloads, scope: $0.scope) }
        )
        #expect(Set(Self.versions(await store.all).dropFirst(2)) == Set(Self.versions(plan.downloads)))
    }

    @Test func aSizeHereDoesThoughTheFileWouldNowComeAsItIs() async {
        // The nearest copy is no larger than 480p, and so would come as the
        // original; the 480p here was made from a larger one.
        var copy = F.copy(F.a, "film-1", "Film 1", tmdb: "1", runtime: 600)
        copy.sources = [MovieCopy.Source(id: "s", container: "mov", sizeInBytes: 9_000_000, video: VideoInfo(width: 640, height: 360))]
        let film = MovieMerger.merge([F.catalog(F.a, [copy])]).map { LibraryEntry(movie: $0, health: [F.a: F.online(10)]) }[0]
        var there = Download(item: .film(.tmdb("1")), title: "Film 1", quality: .p480)
        there.resolvedQuality = .p480
        there.sourceWidth = 1920
        there.sourceHeight = 1080
        there.finished()
        let plan = PlaylistSizesBatch([.film(film)], at: [.audio, .p480], existing: [there])
        #expect(Self.versions(plan.downloads) == ["tmdb:1 audio"])
    }

    @Test func twoSizesAreDoneOnlyWithBoth() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        let entries = Self.entries([Self.film(1), Self.film(2), Self.film(3)], in: Self.catalog())
        await store.add((1 ... 3).map { Download(item: .film(.tmdb("\($0)")), title: "Film", quality: .audio) })
        await store.add([Download(item: .film(.tmdb("1")), title: "Film", quality: .p480)])
        await Self.finishAll(store)
        await store.add([Download(item: .film(.tmdb("2")), title: "Film", quality: .p480)])
        let state = EpisodeDownloadState(of: entries, keeping: [.audio, .p480], in: await store.all)
        #expect(state.kept.map(\.quality) == [.audio, .p480])
        #expect(state.kept.map(\.titles) == [3, 1])
        #expect(state.downloaded == 1 && !state.isComplete && state.active == 1)
        // At one size, any version is the title, as before.
        let one = EpisodeDownloadState(of: entries, keeping: [.audio], in: await store.all)
        #expect(one.isComplete && one.kept.isEmpty)
    }
}
