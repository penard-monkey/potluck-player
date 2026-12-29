// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
@testable import Downloads
import Foundation
import Merging
import Remotes
import Testing
import WatchHistory

/// Several downloads of one title: which are the same version, which plays,
/// and what a batch does with titles that have another.
@Suite struct DownloadVersionTests {
    typealias F = Fixtures

    private static let film = DownloadItem.film(.tmdb("10378"))
    private static let showID = ShowID.tmdb("4242")

    /// A finished version. `source` is the picture of the file it is from.
    private static func done(
        _ quality: DownloadQuality, resolved: DownloadQuality? = nil, source: (Int, Int)? = (1920, 1080),
        sound: DownloadSound? = nil, kept: String? = nil, item: DownloadItem = film, at time: TimeInterval = 0
    ) -> Download {
        var download = Download(item: item, title: "Film", quality: quality, sound: sound, addedAt: Date(timeIntervalSince1970: time))
        download.resolvedQuality = resolved ?? quality
        download.sourceWidth = source?.0
        download.sourceHeight = source?.1
        download.soundLanguage = kept
        download.finished(at: Date(timeIntervalSince1970: time))
        return download
    }

    // MARK: Which plays

    @Test func theBestPictureAmongTheFinishedPlays() {
        var coming = Self.done(.original)
        coming.state = .downloading
        let small = Self.done(.p480), middle = Self.done(.p720), large = Self.done(.p1080)
        #expect([small, large, middle, coming].versionToPlay()?.id == large.id)
        #expect([small, middle].versionToPlay()?.id == middle.id)
        #expect([coming].versionToPlay() == nil)
        // The file as it is over a conversion of the same picture.
        let original = Self.done(.original)
        #expect([large, original].versionToPlay()?.id == original.id)
    }

    @Test func anOriginalOfASmallPictureLosesToAConversionOfALargerOne() {
        let dvd = Self.done(.original, source: (720, 480))
        let conversion = Self.done(.p1080, source: (3840, 2160))
        #expect([dvd, conversion].versionToPlay()?.id == conversion.id)
        // A wide film counts by its width.
        let wide = Self.done(.original, source: (1920, 800))
        #expect([Self.done(.p720), wide].versionToPlay()?.id == wide.id)
        // From before the size was noted.
        let older = Self.done(.original, source: nil)
        #expect([conversion, older].versionToPlay()?.id == older.id)
    }

    @Test func soundInThePersonsLanguagesSettlesATie() {
        let english = Self.done(.p720, kept: "eng", at: 30)
        let spanish = Self.done(.p720, sound: .language("es"), kept: "spa", at: 10)
        let french = Self.done(.p720, sound: .language("fr"), kept: "fre", at: 20)
        let all = [english, spanish, french]
        #expect(all.versionToPlay(languages: ["es-419", "en"])?.id == spanish.id)
        #expect(all.versionToPlay(languages: ["en", "es"])?.id == english.id)
        // The picture comes first.
        let sharper = Self.done(.p1080, kept: "eng")
        #expect((all + [sharper]).versionToPlay(languages: ["es"])?.id == sharper.id)
        // None of theirs: the newest.
        #expect(all.versionToPlay(languages: ["de"])?.id == english.id)
    }

    @Test func soundAlonePlaysOnlyWhenItIsAllThereIs() {
        let audio = Self.done(.audio, at: 100)
        #expect([audio].versionToPlay()?.id == audio.id)
        #expect([audio, Self.done(.p480)].versionToPlay()?.effectiveQuality == .p480)
    }

    @Test func theChoiceDoesNotDependOnTheOrder() {
        let versions = [Self.done(.p720, at: 5), Self.done(.p720, at: 5), Self.done(.audio), Self.done(.p480)]
        let chosen = versions.versionToPlay()?.id
        #expect(versions.reversed().versionToPlay()?.id == chosen)
        #expect(versions.versionsInOrder().first?.id == chosen)
        #expect(versions.versionsInOrder().last?.effectiveQuality == .audio)
    }

    @Test func fileAndSubtitlesAreTheSameVersions() async throws {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        func add(_ quality: DownloadQuality, title: String) async throws -> Download {
            var version = Self.done(quality)
            version.fileExtension = "mp4"
            version.subtitles = [SubtitleFile(index: 2, language: "eng", title: title, isForced: false, isDefault: false, fileName: "2.srt")]
            await store.add(version)
            let folder = store.subtitlesFolder(of: version.id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(title.utf8).write(to: folder.appending(path: "2.srt"))
            try Data(title.utf8).write(to: store.fileURL(of: version))
            return version
        }
        let small = try await add(.p480, title: "small")
        let large = try await add(.p1080, title: "large")
        let ids = [Self.film.historyID]
        #expect(await store.file(for: ids) == store.fileURL(of: large))
        #expect(await store.subtitles(for: ids).map(\.file.title) == ["large"])

        // Removing one leaves the other, which then plays.
        await store.remove(large.id)
        #expect(await store.all.map(\.id) == [small.id])
        #expect(await store.file(for: ids) == store.fileURL(of: small))
        #expect(await store.subtitles(for: ids).map(\.file.title) == ["small"])
        #expect(await store.downloadedIDs == Set(ids))
    }

    // MARK: Which are the same

    @Test func aVersionIsASizeAndASound() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        func add(_ quality: DownloadQuality, _ sound: DownloadSound? = nil) async -> UUID {
            await store.add(Download(item: Self.film, title: "Film", quality: quality, sound: sound)).id
        }
        let first = await add(.p480)
        #expect(await add(.p480) == first)
        let spanish = await add(.p480, .language("es"))
        #expect(spanish != first)
        #expect(await add(.p480, .language("es")) == spanish)
        #expect(await add(.p720) != first)
        // The original keeps every track: one, whatever the sound.
        let original = await add(.original)
        #expect(await add(.original, .language("es")) == original)
        #expect(await store.all.count == 4)
        // With the scope `.missing` any version will do.
        let any = await store.add([Download(item: Self.film, title: "Film", quality: .audio)], scope: .missing)
        #expect(any.map(\.id) == [first])
    }

    @Test func aSizeKnownToComeOutAsTheOriginalIsTheOriginal() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        let light = DownloadCopy(
            id: CopyID(remoteID: F.a, itemID: "item"), mediaSourceID: "source", video: VideoInfo(width: 640, height: 360),
            sizeInBytes: 1_000_000, container: "mkv", runtime: 600
        )
        var first = Download(item: Self.film, title: "Film", quality: .p1080)
        first.expect(light)
        var second = Download(item: Self.film, title: "Film", quality: .p720)
        second.expect(light)
        await store.add(first)
        #expect(await store.add(second).id == first.id)
    }

    @Test func theSameFileIsNotKeptTwiceWhenThatShowsOnlyAtTheStart() async throws {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = Data(repeating: 7, count: 40000)
        let server = StubServer("versions-twin") { _, _ in .bytes(200, bytes) }
        let sources = StandInSources([F.a: server])
        sources.setOnline([DownloadCopy(
            id: CopyID(remoteID: F.a, itemID: "item"), mediaSourceID: "source", video: VideoInfo(width: 640, height: 360),
            sizeInBytes: Int64(bytes.count), container: "mkv", runtime: 600
        )])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let manager = DownloadManager(
            store: DownloadStore(dataDirectory: folder), sources: sources, configuration: configuration,
            retryDelay: .milliseconds(50), recheckInterval: .seconds(3600)
        )
        await manager.start()
        // Asked for with nothing known of the file: both come out as it is.
        let first = await manager.download(Self.film, title: "Film", quality: .p1080)
        await manager.download(Self.film, title: "Film", quality: .p720)
        let other = await manager.download(.film(.tmdb("7")), title: "Other", quality: .original)
        #expect(await manager.store.all.count == 3)
        for await list in await manager.store.updates() where list.allSatisfy(\.isDone) { break }
        // And the queue went on to the next.
        #expect(await manager.store.all.map(\.id) == [first.id, other.id])
        #expect(server.recorded.count { $0.url.path().contains("/stream") } == 2)
    }

    @Test func aNewVersionIsKeptUnderTheNameTheOthersHave() {
        let there = Self.done(.p480, item: .film(.imdb("tt1254207")))
        let ids: [MovieID] = [.tmdb("10378"), .imdb("tt1254207")]
        #expect(DownloadItem.film(ids[0]).joining([there], ids: ids) == .film(ids[1]))
        #expect(DownloadItem.film(ids[0]).joining([], ids: ids) == .film(ids[0]))
        let groups = DownloadGroup.grouped([there, Self.done(.p720, item: DownloadItem.film(ids[0]).joining([there], ids: ids))])
        #expect(groups.count == 1)
        #expect(groups[0].downloads.count == 2)
        #expect(groups[0].titlesOnDevice == 1)
    }

    // MARK: Batches

    private static func source(_ id: String) -> MovieCopy.Source {
        MovieCopy.Source(id: id, container: "mkv", sizeInBytes: 4_000_000_000, video: VideoInfo(width: 3840, height: 2160))
    }

    private static func show() -> ShowEntry {
        let episodes = (1 ... 3).map { number in
            var copy = F.episode(F.a, "e\(number)", 1, number)
            copy.sources = [source("e\(number)")]
            return copy
        }
        let copy = ShowCopy(remoteID: F.a, itemID: "series", title: "Potluck Test Show", tmdbID: "4242", episodes: episodes)
        return F.entry([F.catalog(F.a, shows: [copy])], health: [F.a: F.online(10)])
    }

    private static func films() -> [LibraryEntry] {
        let movies = (1 ... 3).map { number in
            var copy = F.copy(F.a, "film-\(number)", "Film \(number)", tmdb: "\(number)", runtime: 6000)
            copy.sources = [source("film-\(number)")]
            return copy
        }
        return MovieMerger.merge([F.catalog(F.a, movies)]).map { LibraryEntry(movie: $0, health: [F.a: F.online(10)]) }
    }

    @Test func aBatchTakesAnyVersionAsDownloadedUnlessAskedForEveryTitle() {
        let show = Self.show()
        func episode(_ number: Int, _ quality: DownloadQuality) -> Download {
            Self.done(quality, item: .episode(.episode(EpisodeNumber(season: 1, episode: number), of: Self.showID), show: Self.showID))
        }
        let existing = [episode(1, .p480), episode(2, .p1080)]
        let missing = EpisodeBatch(.season(1), of: show, at: .p1080, existing: existing)
        #expect(missing.downloads.compactMap(\.item.historyID.episode?.number.episode) == [3])
        #expect(missing.alreadyThere == 2)
        #expect(missing.scope == .missing)
        // At this size too: not the one that has it.
        let every = EpisodeBatch(.season(1), of: show, at: .p1080, existing: existing, scope: .everyTitle)
        #expect(every.downloads.compactMap(\.item.historyID.episode?.number.episode) == [1, 3])
        #expect(every.alreadyThere == 1)
        #expect(every.estimatedBytes == 2 * missing.estimatedBytes)
        // Other sound is another version.
        let spanish = EpisodeBatch(.season(1), of: show, at: .p1080, sound: .language("es"), existing: existing, scope: .everyTitle)
        #expect(spanish.count == 3)
        #expect(spanish.downloads.allSatisfy { $0.sound == .language("es") })
    }

    @Test func aCollectionAndAPlaylistDoTheSame() {
        let films = Self.films()
        let existing = [Self.done(.p480, item: .film(.tmdb("1")))]
        #expect(FilmBatch(films, at: .p720, existing: existing).count == 2)
        #expect(FilmBatch(films, at: .p720, existing: existing, scope: .everyTitle).count == 3)
        #expect(FilmBatch(films, at: .p480, existing: existing, scope: .everyTitle).count == 2)
        let entries = films.map(PlaylistEntry.film)
        #expect(PlaylistBatch(entries, at: .p720, existing: existing).count == 2)
        #expect(PlaylistBatch(entries, at: .p720, existing: existing, scope: .everyTitle).count == 3)
        #expect(PlaylistBatch(entries, at: .p480, existing: existing, scope: .everyTitle).alreadyThere == 1)
    }

    @Test func aKeptPlaylistNeverFetchesASecondVersionByItself() async {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        let kept = KeptPlaylists(dataDirectory: folder)
        let playlists = PlaylistsStore(file: nil)
        let catalog = PlaylistCatalog(films: Self.films(), shows: [])
        func pickUp() async {
            await kept.pickUp(
                from: await playlists.snapshot, in: catalog, existing: { await store.all },
                queue: { await store.add($0.downloads, scope: $0.scope) }
            )
        }
        await store.add([Self.done(.p480, item: .film(.tmdb("1"))), Self.done(.p480, item: .film(.tmdb("3")))])
        let night = await playlists.create(named: "Night")
        await playlists.add([.film(.tmdb("1"))], to: night)
        await playlists.add([.film(.tmdb("2"))], to: night)
        await kept.keep(night, at: [.p1080])
        await pickUp()
        #expect(await store.versions(for: [.tmdb("1")]).count == 1)
        #expect(await store.versions(for: [.tmdb("2")]).count == 1)

        // Asked for everything at the size, what it holds now comes too, but
        // not what is added later and is here already.
        await kept.keep(night, at: [.p1080], scope: .everyTitle)
        #expect(await KeptPlaylists(dataDirectory: folder).all[night]?.sizes[0].asksForEveryTitle == true)
        await pickUp()
        #expect(await store.versions(for: [.tmdb("1")]).count == 2)
        #expect(await store.versions(for: [.tmdb("2")]).count == 1)
        #expect(await kept.all[night]?.sizes[0].asksForEveryTitle == nil)
        await playlists.add([.film(.tmdb("3"))], to: night)
        await pickUp()
        #expect(await store.versions(for: [.tmdb("3")]).count == 1)
    }

    @Test func theStateCountsATitleOnceAndKnowsEveryVersion() {
        let ids: [[MovieID]] = (1 ... 3).map { [.tmdb("\($0)")] }
        var coming = Self.done(.p1080, item: .film(.tmdb("1")))
        coming.state = .downloading
        let existing = [Self.done(.p480, item: .film(.tmdb("1"))), coming, Self.done(.p480, item: .film(.tmdb("2")))]
        let state = EpisodeDownloadState(ofTitles: ids, in: existing)
        #expect(state.downloaded == 2)
        // The second version of the first is no title still missing, but
        // can be cancelled.
        #expect(state.active == 0)
        #expect(state.unfinishedIDs == [coming.id])
        #expect(state.downloadIDs == Set(existing.map(\.id)))
        #expect(state.versions == [.init(quality: .p480, titles: 2)])
    }
}
