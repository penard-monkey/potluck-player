// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
@testable import Downloads
import Foundation
import Merging
@testable import Remotes
import Synchronization
import Testing

/// Subtitles as files of their own: which streams of a copy need one, how
/// they are asked for, and how a download keeps them beside its file,
/// downloads from before subtitles were kept included.
@Suite struct SubtitleTests {
    private static let film = DownloadItem.film(MovieID(rawValue: "tmdb:10378"))
    private static let fileBytes = Data((0 ..< 50_000).map { UInt8($0 % 251) })
    private static let srt = Data("1\n00:00:01,000 --> 00:00:02,000\nHola\n\n".utf8)
    private static let ass = Data("[Script Info]\nScriptType: v4.00+\n".utf8)

    /// A file with an embedded SubRip and an embedded PGS, and beside it on
    /// the server a SubRip and a forced ASS.
    private static let playbackInfo = #"""
    {"MediaSources":[{"Id":"source-server-a-user","MediaStreams":[
      {"Index":0,"Type":"Video","Codec":"h264"},
      {"Index":1,"Type":"Audio","Language":"eng","Codec":"aac","IsDefault":true},
      {"Index":2,"Type":"Subtitle","Language":"eng","Codec":"subrip","IsExternal":false,"IsTextSubtitleStream":true},
      {"Index":3,"Type":"Subtitle","Language":"eng","Codec":"PGSSUB","IsExternal":false,"IsTextSubtitleStream":false},
      {"Index":4,"Type":"Subtitle","Language":"spa","Codec":"srt","IsExternal":true,"IsTextSubtitleStream":true,"Title":"Latino"},
      {"Index":5,"Type":"Subtitle","Language":"spa","Codec":"ass","IsExternal":true,"IsForced":true}
    ]}]}
    """#

    private func copy(_ remote: RemoteID) -> DownloadCopy {
        DownloadCopy(
            id: CopyID(remoteID: remote, itemID: "item-\(remote)"), mediaSourceID: "source-\(remote)",
            video: VideoInfo(width: 640, height: 360), sizeInBytes: Int64(Self.fileBytes.count),
            container: "mkv", runtime: 600
        )
    }

    /// A server with the file above; `refuse` gives the subtitle streams it
    /// answers with an error.
    private func server(_ name: String, refuse: Set<Int> = []) -> StubServer {
        StubServer(name) { _, request in
            let path = request.url.path()
            if path.hasSuffix("/PlaybackInfo") { return .ok(Self.playbackInfo) }
            if path.contains("/Subtitles/") {
                let index = path.split(separator: "/").reversed().dropFirst().first.flatMap { Int($0) } ?? -1
                if refuse.contains(index) { return .json(500, "{}") }
                return .bytes(200, path.hasSuffix("Stream.ass") ? Self.ass : Self.srt)
            }
            return .bytes(200, Self.fileBytes)
        }
    }

    private func manager(
        _ sources: StandInSources, folder: URL, subtitleRetryInterval: Duration = .zero,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) -> DownloadManager {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return DownloadManager(
            store: DownloadStore(dataDirectory: folder), sources: sources, configuration: configuration,
            retryDelay: .milliseconds(50), recheckInterval: .seconds(3600), subtitleRetryInterval: subtitleRetryInterval, log: log
        )
    }

    /// Waits until the first download meets `condition`, as the store
    /// tells it. The timeout only stops a test that would otherwise hang.
    private func wait(
        in store: DownloadStore, timeout: Duration = .seconds(60), until condition: @escaping @Sendable (Download) -> Bool
    ) async -> Download? {
        let updates = await store.updates()
        let reached = await withTaskGroup(of: Download?.self) { group in
            group.addTask {
                for await list in updates {
                    if let download = list.first, condition(download) { return download }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        if let reached { return reached }
        return await store.all.first
    }

    private func streams() throws -> [SourceStream] {
        struct Info: Decodable {
            struct Source: Decodable { let MediaStreams: [SourceStream] }
            let MediaSources: [Source]
        }
        return try JSONDecoder().decode(Info.self, from: Data(Self.playbackInfo.utf8)).MediaSources[0].MediaStreams
    }

    // MARK: Streams

    @Test func textStreamsBesideTheVideoOrInsideItAreTold() throws {
        let streams = try streams()
        let subtitles = streams.filter { $0.kind == .subtitle }
        #expect(subtitles.map(\.index) == [2, 3, 4, 5])
        #expect(subtitles.map(\.isExternal) == [false, false, true, true])
        #expect(subtitles.map(\.isTextSubtitle) == [true, false, true, true])
        #expect(subtitles.map(\.subtitleFileFormat) == ["srt", nil, "srt", "ass"])
        // Sound and pictures are never subtitles.
        #expect(!streams[1].isTextSubtitle)
        #expect(streams[1].subtitleFileFormat == nil)

        // The file as it is carries its own: only those beside it come.
        #expect(SubtitleSelection.external.streams(in: streams).map(\.index) == [4, 5])
        // A converted stream carries none: every text one comes.
        #expect(SubtitleSelection.allText.streams(in: streams).map(\.index) == [2, 4, 5])
    }

    @Test func aServerThatDoesNotSayTextIsToldByTheFormat() {
        #expect(SourceStream(index: 1, kind: .subtitle, language: nil, displayTitle: nil, isForced: false, isDefault: false, codec: "dvd_subtitle").isTextSubtitle == false)
        #expect(SourceStream(index: 1, kind: .subtitle, language: nil, displayTitle: nil, isForced: false, isDefault: false, codec: "webvtt").isTextSubtitle)
        #expect(SourceStream(index: 1, kind: .subtitle, language: nil, displayTitle: nil, isForced: false, isDefault: false).isTextSubtitle)
        #expect(SourceStream(index: 1, kind: .audio, language: nil, displayTitle: nil, isForced: false, isDefault: false).isTextSubtitle == false)
    }

    @Test func aSubtitleIsAskedForByItsCopyIndexAndFormat() async throws {
        let sources = StandInSources([Fixtures.a: StubServer("subtitle-address") { _, _ in .failure(.badServerResponse) }])
        let connection = try await sources.connection(for: Fixtures.a)
        let url = try #require(connection.subtitleURL(itemID: "item-a", mediaSourceID: "source-a", streamIndex: 4, format: "srt"))
        #expect(url.path() == "/Videos/item-a/source-a/Subtitles/4/Stream.srt")
        let fallback = try #require(connection.subtitleURL(itemID: "item-a", mediaSourceID: nil, streamIndex: 2, format: "ass"))
        #expect(fallback.path() == "/Videos/item-a/item-a/Subtitles/2/Stream.ass")
    }

    @Test func fetchingKeepsWhatCameAndCountsWhatDidNot() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sources = StandInSources([Fixtures.a: server("subtitle-fetch", refuse: [5])])
        let connection = try await sources.connection(for: Fixtures.a)
        let wanted = SubtitleSelection.allText.streams(in: try streams())
        let result = try await connection.fetchSubtitles(wanted, itemID: "item-a", mediaSourceID: "source-a", into: folder)
        #expect(result.files.map(\.index) == [2, 4])
        #expect(result.missed == 1)
        #expect(result.files.map(\.fileName) == ["2.srt", "4.srt"])
        #expect(result.files[1].language == "spa")
        #expect(result.files[1].title == "Latino")
        #expect(try Data(contentsOf: folder.appending(path: "4.srt")) == Self.srt)
    }

    // MARK: Downloads

    @Test func anOriginalKeepsTheSubtitlesBesideItsVideo() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let lines = Mutex<[String]>([])
        let server = server("subtitle-original")
        let sources = StandInSources([Fixtures.a: server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder, log: { line in lines.withLock { $0.append(line) } })
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .original)

        _ = await wait(in: manager.store) { $0.isDone }
        await manager.subtitlesSettled()
        let done = try #require(await manager.store.all.first)
        #expect(done.subtitles?.map(\.index) == [4, 5])
        #expect(done.subtitlesCopyID == copy(Fixtures.a).id)
        let kept = await manager.store.subtitles(for: [Self.film.historyID])
        #expect(kept.map(\.file.fileName) == ["4.srt", "5.ass"])
        #expect(try kept.map { try Data(contentsOf: $0.url) } == [Self.srt, Self.ass])
        #expect(kept[1].file.isForced)
        // The embedded ones were never asked for: the file has them.
        let asked = server.recorded.map { $0.url.path() }.filter { $0.contains("/Subtitles/") }
        #expect(asked.sorted() == [
            "/Videos/item-server-a-user/source-server-a-user/Subtitles/4/Stream.srt",
            "/Videos/item-server-a-user/source-server-a-user/Subtitles/5/Stream.ass",
        ])
        // The log says how many, never a title, an address or the token.
        let log = lines.withLock { $0 }
        #expect(log.contains { $0.contains("2 subtitles kept") })
        #expect(!log.contains { $0.contains("stub.local") || $0.contains("secret-token") || $0.contains("Latino") || $0.contains("Film") })

        // Another launch reads them from the list.
        let again = DownloadStore(dataDirectory: folder)
        #expect(await again.subtitles(for: [Self.film.historyID]).count == 2)

        // Removing the download removes them.
        await manager.remove(done.id)
        #expect(!FileManager.default.fileExists(atPath: manager.store.subtitlesFolder(of: done.id).path))
    }

    @Test func subtitlesThatDidNotComeAreTriedAgain() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refusing = Mutex(true)
        let server = StubServer("subtitle-again") { _, request in
            let path = request.url.path()
            if path.hasSuffix("/PlaybackInfo") { return .ok(Self.playbackInfo) }
            if path.hasSuffix("/Subtitles/5/Stream.ass") {
                return refusing.withLock { $0 } ? .json(500, "{}") : .bytes(200, Self.ass)
            }
            if path.contains("/Subtitles/") { return .bytes(200, Self.srt) }
            return .bytes(200, Self.fileBytes)
        }
        let sources = StandInSources([Fixtures.a: server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .original)
        _ = await wait(in: manager.store) { $0.isDone }
        await manager.subtitlesSettled()
        let first = try #require(await manager.store.all.first)
        #expect(first.subtitles?.map(\.index) == [4])
        #expect(first.subtitlesCopyID == nil)

        // The server sends it now: the next change of a server's state
        // brings it.
        refusing.withLock { $0 = false }
        await manager.runnerWake()
        let filled = await wait(in: manager.store) { $0.subtitlesCopyID != nil }
        #expect(filled?.subtitles?.map(\.index) == [4, 5])
    }

    @Test func aDownloadFromBeforeGetsItsSubtitlesWhenItsServerAnswers() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A download finished by a build that kept no subtitles: its list
        // entry says nothing of them.
        let store = DownloadStore(dataDirectory: folder)
        var old = Download(item: Self.film, title: "Film", quality: .original)
        old.copyID = copy(Fixtures.a).id
        old.mediaSourceID = "source-server-a-user"
        old.resolvedQuality = .original
        old.fileExtension = "mkv"
        old.state = .downloading
        old.bytesWritten = Int64(Self.fileBytes.count)
        old.finished()
        await store.add(old)
        try Self.fileBytes.write(to: store.fileURL(of: old))
        let json = try String(decoding: Data(contentsOf: folder.appending(path: "Downloads/downloads.json")), as: UTF8.self)
        #expect(!json.contains("subtitles"))

        let server = server("subtitle-before")
        let sources = StandInSources([Fixtures.a: server])
        // As in the app: a failed attempt waits ten minutes. Finding no
        // server online is no attempt, so it must not wait at all.
        let manager = manager(sources, folder: folder, subtitleRetryInterval: .seconds(600))
        // No server online: nothing to fetch from yet.
        await manager.start()
        await manager.subtitlesSettled()
        #expect(await manager.store.all.first?.subtitles == nil)

        sources.setOnline([copy(Fixtures.a)])
        let filled = await wait(in: manager.store) { $0.subtitlesCopyID != nil }
        #expect(filled?.subtitles?.map(\.index) == [4, 5])
        #expect(filled?.isDone == true)
        #expect(await manager.store.subtitles(for: [Self.film.historyID]).count == 2)
        // The file itself was not fetched again.
        #expect(!server.recorded.contains { $0.url.path().hasSuffix("/stream") })
    }

    /// Jellyfin marks ".sdh", ".cc" and ".hi" files as for the hard of
    /// hearing, and gives regions and scripts in lower case.
    @Test func hearingImpairedAndRegionsComeFromTheServer() throws {
        let json = #"""
        [{"Index":7,"Type":"Subtitle","Language":"pt-br","Codec":"subrip","IsExternal":true,"IsHearingImpaired":true},
         {"Index":8,"Type":"Subtitle","Language":"zh-hant","Codec":"subrip","IsExternal":true}]
        """#
        let streams = try JSONDecoder().decode([SourceStream].self, from: Data(json.utf8))
        #expect(streams[0].isHearingImpaired && !streams[1].isHearingImpaired)
        #expect(streams.map(\.language) == ["pt-br", "zh-hant"])
    }

    /// The list of a download from 0.7.3 has no `isHearingImpaired`.
    @Test func aSubtitleFileFromBeforeStillReads() throws {
        let old = #"{"index":4,"language":"spa","title":"Latino","isForced":false,"isDefault":false,"fileName":"4.srt"}"#
        let file = try JSONDecoder().decode(SubtitleFile.self, from: Data(old.utf8))
        #expect(file.fileName == "4.srt" && !file.isHearingImpaired)
        let sdh = SubtitleFile(index: 5, language: "eng", title: nil, isForced: false, isDefault: false, isHearingImpaired: true, fileName: "5.srt")
        #expect(try JSONDecoder().decode(SubtitleFile.self, from: JSONEncoder().encode(sdh)) == sdh)
    }
}
