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

/// What version 0.9.3 left on a device, from before a title could have
/// several versions, loads as it is, plays, carries on and is removed. The
/// files' text below was written by 0.9.3 itself: never change it.
@Suite struct CarriedOverDownloadTests {
    typealias F = Fixtures

    private static let finishedFilm = "00000000-0000-4000-8000-000000000001"
    private static let finishedEpisode = "00000000-0000-4000-8000-000000000002"
    private static let twoEpisodes = "00000000-0000-4000-8000-000000000003"
    private static let pausedConversion = "00000000-0000-4000-8000-000000000004"
    private static let pausedOriginal = "00000000-0000-4000-8000-000000000005"
    private static let failed = "00000000-0000-4000-8000-000000000006"
    private static let waiting = "00000000-0000-4000-8000-000000000007"

    private static func id(_ text: String) -> UUID { UUID(uuidString: text)! }

    /// A data folder as 0.9.3 left it: the lists, the finished files, a
    /// subtitle file, five of twelve segments, and resume data.
    private static func dataFolder() throws -> URL {
        let folder = F.temporaryDirectory()
        let downloads = folder.appending(path: "Downloads")
        let parts = downloads.appending(path: "\(pausedConversion).parts")
        let subtitles = downloads.appending(path: "\(finishedFilm).subtitles")
        for each in [parts, subtitles] { try FileManager.default.createDirectory(at: each, withIntermediateDirectories: true) }
        try Data(list.utf8).write(to: downloads.appending(path: "downloads.json"))
        try Data(keptPlaylists.utf8).write(to: downloads.appending(path: "kept-playlists.json"))
        try Data("the film.".utf8).write(to: downloads.appending(path: "\(finishedFilm).mkv"))
        try Data("1".utf8).write(to: subtitles.appending(path: "3.srt"))
        try Data("episode 3".utf8).write(to: downloads.appending(path: "\(finishedEpisode).mp4"))
        try Data("1 and 2 .".utf8).write(to: downloads.appending(path: "\(twoEpisodes).mkv"))
        try Data(partsList.utf8).write(to: parts.appending(path: "parts.json"))
        try Data("INIT-A".utf8).write(to: parts.appending(path: "init.mp4"))
        for index in 0 ..< 5 { try HLSStub.bytes(of: index).write(to: parts.appending(path: "\(index).m4s")) }
        try Data("resume".utf8).write(to: downloads.appending(path: "\(pausedOriginal).resume"))
        return folder
    }

    @Test func everyDownloadIsThereAsItWas() async throws {
        let folder = try Self.dataFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        let all = await store.all
        #expect(all.map(\.id.uuidString) == [
            Self.finishedFilm, Self.finishedEpisode, Self.twoEpisodes, Self.pausedConversion, Self.pausedOriginal, Self.failed,
            Self.waiting,
        ])
        #expect(all.map(\.state) == [
            .done, .done, .done, .paused, .paused, .failed("No server would send this."), .waiting,
        ])
        #expect(all.map(\.effectiveQuality) == [.original, .p480, .original, .p480, .original, .audio, .p720])
        #expect(all[1].sound == .language("es"))
        #expect(all[1].soundLanguage == "spa")
        #expect(all[3].segmentsDone == 5)

        // Loading it wrote nothing it could not read again.
        await store.update(Self.id(Self.failed)) { $0.resume() }
        #expect(await DownloadStore(dataDirectory: folder).all.count == 7)
    }

    @Test func whatIsFinishedPlaysWithItsOwnFileAndSubtitles() async throws {
        let folder = try Self.dataFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        #expect(await store.file(for: [.tmdb("1")])?.lastPathComponent == "\(Self.finishedFilm).mkv")
        #expect(await store.subtitles(for: [.tmdb("1")]).map(\.file.fileName) == ["3.srt"])
        let show = ShowID.tmdb("4242")
        func episode(_ number: Int) -> [MovieID] { [.episode(EpisodeNumber(season: 1, episode: number), of: show)] }
        #expect(await store.file(for: episode(3))?.lastPathComponent == "\(Self.finishedEpisode).mp4")
        #expect(await store.file(for: episode(1))?.lastPathComponent == "\(Self.twoEpisodes).mkv")
        #expect(await store.file(for: episode(2))?.lastPathComponent == "\(Self.twoEpisodes).mkv")
        #expect(await store.file(for: [.tmdb("2")]) == nil)
        #expect(await store.downloadedIDs.count == 4)

        let groups = DownloadGroup.grouped(await store.all)
        #expect(groups.count == 6)
        #expect(groups.first { $0.id == "show/tmdb:4242" }?.titlesOnDevice == 3)
        #expect(await store.all.first?.entryOnItsOwn() != nil)
    }

    @Test func askingAgainGivesWhatIsThereAndAnotherSizeIsASecond() async throws {
        let folder = try Self.dataFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        // Asked for at 1080p, it came out as the original.
        let same = await store.add(Download(item: .film(.tmdb("1")), title: "Finished Film", quality: .original))
        #expect(same.id == Self.id(Self.finishedFilm))
        let smaller = await store.add(Download(item: .film(.tmdb("1")), title: "Finished Film", quality: .p480))
        #expect(smaller.id != same.id)
        #expect(await store.versions(for: [.tmdb("1")]).count == 2)
    }

    @Test func aPausedConversionCarriesOnFromItsSegments() async throws {
        let folder = try Self.dataFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hls = HLSStub("carried-over-parts")
        let sources = StandInSources([F.a: hls.server])
        sources.setOnline([DownloadCopy(
            id: CopyID(remoteID: F.a, itemID: "item-\(F.a)"), mediaSourceID: "source-\(F.a)",
            video: VideoInfo(width: 1920, height: 1080), sizeInBytes: 214_062_500, container: "mkv", runtime: 68.5
        )])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let manager = DownloadManager(
            store: DownloadStore(dataDirectory: folder), sources: sources, configuration: configuration,
            retryDelay: .milliseconds(20), recheckInterval: .seconds(3600)
        )
        // The others are not what this is about.
        await manager.remove([Self.id(Self.pausedOriginal), Self.id(Self.failed), Self.id(Self.waiting)])
        await manager.start()
        await manager.resume(Self.id(Self.pausedConversion))
        for await list in await manager.store.updates() where list.allSatisfy(\.isDone) { break }

        let file = try #require(await manager.store.file(for: [.tmdb("2")]))
        #expect(try Data(contentsOf: file) == hls.joined)
        // None of the five it had was asked for again.
        #expect(Set(hls.requests.keys) == Set(5 ..< 12))
    }

    @Test func eachIsRemovedWithItsFiles() async throws {
        let folder = try Self.dataFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        for download in await store.all { await store.remove(download.id) }
        #expect(await store.all.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Downloads").path)
        #expect(Set(left).isSubset(of: ["downloads.json", "kept-playlists.json"]))
    }

    @Test func aKeptPlaylistIsStillKeptAndFetchesNothingAgain() async throws {
        let folder = try Self.dataFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = KeptPlaylists(dataDirectory: folder)
        let one = try #require(await kept.all.values.first)
        #expect(await kept.all.count == 1)
        #expect(one.qualities == [.p480])
        #expect(one.sizes[0].sound == .language("es"))
        #expect(one.sizes[0].handled == [.film(.tmdb("1")): [.tmdb("1")]])
        #expect(one.sizes[0].asksForEveryTitle == nil)

        // Nothing is asked for: what it holds was seen to.
        let playlists = PlaylistsSnapshot(
            playlists: [Playlist(id: one.playlist, name: "Night", position: 0, updatedAt: .now)], items: [one.playlist: [.film(.tmdb("1"))]]
        )
        let film = Fixtures.copy(Fixtures.a, "film", "Finished Film", tmdb: "1")
        let catalog = PlaylistCatalog(
            films: MovieMerger.merge([Fixtures.catalog(Fixtures.a, [film])]).map { LibraryEntry(movie: $0, health: [:]) }, shows: []
        )
        await kept.pickUp(from: playlists, in: catalog, existing: { [] }, queue: { _ in Issue.record("Nothing is new") })
        #expect(await kept.all[one.playlist] == one)
    }

    /// What is saved for one size is what 0.9.5 reads and wrote: no new field.
    @Test func oneSizeIsSavedAsBefore() async throws {
        let folder = try Self.dataFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = KeptPlaylists(dataDirectory: folder)
        let one = try #require(await kept.all.values.first)
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode([one])) as? NSArray
        #expect(saved == (try JSONSerialization.jsonObject(with: Data(Self.keptPlaylists.utf8)) as? NSArray))
    }

    // MARK: Written by 0.9.3

    private static let list = #"""
    [
    {"mediaSourceID":"source-film","resolvedQuality":"original","fileExtension":"mkv","addedAt":820000001,"bytesWritten":9,"id":"00000000-0000-4000-8000-000000000001","subtitlesCopyID":{"itemID":"film","remoteID":"server-a-user"},"copyID":{"itemID":"film","remoteID":"server-a-user"},"finishedAt":820000100,"item":{"film":{"_0":"tmdb:1"}},"expectedBytes":9,"title":"Finished Film","isEstimate":false,"quality":"1080p","state":{"done":{}},"subtitles":[{"language":"spa","isForced":false,"isHearingImpaired":false,"fileName":"3.srt","isDefault":true,"index":3,"title":"Full"}],"runtime":600},
    {"title":"Test Show","soundLanguage":"spa","addedAt":820000002,"mediaSourceID":"source-e3","resolvedQuality":"480p","bytesWritten":9,"subtitlesCopyID":{"itemID":"e3","remoteID":"server-a-user"},"isEstimate":false,"finishedAt":820000200,"id":"00000000-0000-4000-8000-000000000002","sound":{"language":{"_0":"es"}},"item":{"episode":{"show":"tmdb:4242","_0":"tmdb:4242\/s1e3"}},"runtime":600,"state":{"done":{}},"quality":"480p","copyID":{"itemID":"e3","remoteID":"server-a-user"},"detail":"S1 E3 · Third","segmentCount":2,"expectedBytes":9,"fileExtension":"mp4","segmentsDone":2,"subtitles":[]},
    {"title":"Test Show","addedAt":820000003,"mediaSourceID":"source-e1e2","resolvedQuality":"original","bytesWritten":9,"isEstimate":false,"finishedAt":820000300,"id":"00000000-0000-4000-8000-000000000003","item":{"episode":{"_0":"tmdb:4242\/s1e1","show":"tmdb:4242"}},"runtime":1200,"state":{"done":{}},"quality":"original","copyID":{"itemID":"e1e2","remoteID":"server-a-user"},"detail":"S1 E1 · First","expectedBytes":9,"otherEpisodes":["tmdb:4242\/s1e2"],"fileExtension":"mkv"},
    {"title":"Paused Film","addedAt":820000004,"mediaSourceID":"source-server-a-user","resolvedQuality":"480p","bytesWritten":5010,"isEstimate":true,"id":"00000000-0000-4000-8000-000000000004","item":{"film":{"_0":"tmdb:2"}},"runtime":68.5,"state":{"paused":{}},"quality":"480p","copyID":{"itemID":"item-server-a-user","remoteID":"server-a-user"},"segmentCount":12,"expectedBytes":12843750,"fileExtension":"mp4","segmentsDone":5},
    {"title":"Paused Original","addedAt":820000005,"mediaSourceID":"source-film3","resolvedQuality":"original","bytesWritten":400,"isEstimate":false,"id":"00000000-0000-4000-8000-000000000005","item":{"film":{"_0":"tmdb:3"}},"state":{"paused":{}},"quality":"original","copyID":{"itemID":"film3","remoteID":"server-a-user"},"expectedBytes":1000,"resumeAddress":"download-093.test:8096","fileExtension":"mkv"},
    {"id":"00000000-0000-4000-8000-000000000006","addedAt":820000006,"item":{"film":{"_0":"imdb:tt4"}},"state":{"failed":{"_0":"No server would send this."}},"bytesWritten":0,"quality":"audio","title":"Failed Film","isEstimate":false},
    {"id":"00000000-0000-4000-8000-000000000007","addedAt":820000007,"item":{"film":{"_0":"tmdb:5"}},"state":{"waiting":{}},"bytesWritten":0,"quality":"720p","title":"Waiting Film","isEstimate":false}
    ]
    """#

    private static let keptPlaylists = #"""
    [{"sound":{"language":{"_0":"es"}},"handled":["film\/tmdb:1",["tmdb:1"]],"playlist":"85116604-5a10-4f86-b6a0-0913a5678999","quality":"480p"}]
    """#

    private static let partsList = #"""
    {"copyID":{"remoteID":"server-a-user","itemID":"item-server-a-user"},"generation":"00000000-0000-4000-8000-000000000009","quality":"480p","durations":[6,6,6,6,6,6,6,6,6,6,6,2.5]}
    """#
}
