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
import Synchronization
import Testing

/// A stand-in for a Jellyfin server's HLS conversion: a master playlist, a
/// media playlist of `count` segments, an initialisation segment and the
/// segments, shaped as Jellyfin writes them. `answer` decides each
/// segment's fate by its index and how often it was asked for.
final class HLSStub: @unchecked Sendable {
    let count: Int
    let initBytes: Data
    private let segmentRequests = Mutex<[Int: Int]>([:])
    private let stops = Mutex(0)
    /// How many times the conversion was stopped (`DELETE /Videos/ActiveEncodings`).
    var stopCount: Int { stops.withLock { $0 } }
    private let answer: @Sendable (_ index: Int, _ attempt: Int) -> StubServer.Answer?
    /// The copy's streams as `/PlaybackInfo` gives them, when it answers.
    private let playbackInfo: String?
    private(set) var server: StubServer!

    /// `answer` returns nil for the segment's ordinary bytes.
    init(
        _ name: String, count: Int = 12, initBytes: Data = Data("INIT-A".utf8), playbackInfo: String? = nil,
        answer: @escaping @Sendable (_ index: Int, _ attempt: Int) -> StubServer.Answer? = { _, _ in nil }
    ) {
        self.playbackInfo = playbackInfo
        self.count = count
        self.initBytes = initBytes
        self.answer = answer
        // The stub server is registered for the whole run and may be asked
        // after this test is over: it must not reach a freed stand-in.
        server = StubServer(name) { [weak self] _, request in self?.respond(request) ?? .json(404, "{}") }
    }

    static func bytes(of index: Int) -> Data {
        Data(repeating: UInt8(index % 251), count: 1000 + index)
    }

    /// The file the segments join into.
    var joined: Data {
        (0 ..< count).reduce(initBytes) { $0 + Self.bytes(of: $1) }
    }

    /// How often each segment was asked for.
    var requests: [Int: Int] { segmentRequests.withLock { $0 } }

    private func respond(_ request: StubServer.Recorded) -> StubServer.Answer {
        let path = request.url.path()
        let query = request.url.query() ?? ""
        if path.hasSuffix("/PlaybackInfo"), let playbackInfo { return .ok(playbackInfo) }
        if path.hasSuffix("/master.m3u8") {
            return .bytes(200, Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1500000\nmain.m3u8?\(query)\n".utf8))
        }
        if path.hasSuffix("/main.m3u8") {
            var text = "#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:6\n"
            text += "#EXT-X-MAP:URI=\"hls1/main/-1.mp4?\(query)\"\n"
            for index in 0 ..< count {
                text += "#EXTINF:\(index == count - 1 ? "2.5" : "6.000000"), nodesc\nhls1/main/\(index).mp4?\(query)&runtimeTicks=\(index * 60_000_000)\n"
            }
            text += "#EXT-X-ENDLIST\n"
            return .bytes(200, Data(text.utf8))
        }
        if path.hasSuffix("/hls1/main/-1.mp4") { return .bytes(200, initBytes) }
        if let name = path.split(separator: "/").last, name.hasSuffix(".mp4"), let index = Int(name.dropLast(4)), index >= 0 {
            let attempt = segmentRequests.withLock { $0[index, default: 0] += 1; return $0[index]! }
            return answer(index, attempt) ?? .bytes(200, Self.bytes(of: index), chunks: 2, pause: .milliseconds(5))
        }
        if path.hasSuffix("/Videos/ActiveEncodings") {
            stops.withLock { $0 += 1 }
            return .json(204, "")
        }
        return .json(404, "{}")
    }
}

@Suite struct SegmentDownloadTests {
    private static let film = DownloadItem.film(MovieID(rawValue: "tmdb:10378"))

    /// A 1080p copy of 25 Mbps: too heavy for every converted size.
    private func copy(_ remote: RemoteID, runtime: TimeInterval = 68.5) -> DownloadCopy {
        DownloadCopy(
            id: CopyID(remoteID: remote, itemID: "item-\(remote)"), mediaSourceID: "source-\(remote)",
            video: VideoInfo(width: 1920, height: 1080), sizeInBytes: Int64(runtime * 25_000_000 / 8),
            container: "mkv", runtime: runtime
        )
    }

    private func manager(
        _ sources: StandInSources, folder: URL, window: Int = 3, aheadLimit: Int = 400,
        chooseSound: DownloadManager.SoundChooser? = nil, log: @escaping @Sendable (String) -> Void = { _ in }
    ) -> DownloadManager {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return DownloadManager(
            store: DownloadStore(dataDirectory: folder), sources: sources, configuration: configuration,
            retryDelay: .milliseconds(20), maxRetryDelay: .milliseconds(80), recheckInterval: .seconds(3600),
            segmentWindow: window, queueAheadLimit: aheadLimit, chooseSound: chooseSound, log: log
        )
    }

    /// Waits until the first download is in `state`, or until `condition`
    /// holds for it, as the store tells it.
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

    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Levels and requests

    @Test func levelsAreNamedAndResolvedToTheOriginalWhenTheFileIsLighter() {
        #expect(StreamLevel(name: "3mbps") == .mbps3)
        #expect(StreamLevel(name: "1.5 Mbps") == .mbps1_5)
        #expect(StreamLevel(name: "720kbps") == .kbps720)
        #expect(StreamLevel(name: "Original") == .original)
        #expect(StreamLevel(name: "fast") == nil)
        #expect(StreamLevel.converted.first == .mbps20)
        #expect(StreamLevel.converted.count == 7)
        // A 720p file at 2 Mbps is lighter than 3 Mbps at 720p.
        #expect(StreamLevel.mbps3.resolved(width: 1280, height: 720, bitrate: 2_000_000) == .original)
        // Heavier in bitrate, or in picture: converted.
        #expect(StreamLevel.mbps3.resolved(width: 1280, height: 720, bitrate: 4_000_000) == .mbps3)
        #expect(StreamLevel.mbps3.resolved(width: 1920, height: 1080, bitrate: 2_000_000) == .mbps3)
        // Nothing known: converted.
        #expect(StreamLevel.mbps3.resolved(width: nil, height: nil, bitrate: nil) == .mbps3)
        #expect(StreamLevel.original.resolved(width: 4000, height: 3000, bitrate: 1) == .original)
    }

    @Test func downloadSizesAreStreamLevels() {
        #expect(DownloadQuality.p480.level == .mbps1_5)
        #expect(DownloadQuality.p720.level == .mbps3)
        #expect(DownloadQuality.p1080.level == .mbps6)
        #expect(DownloadQuality.original.level == .original)
        // A 1080p remux of 25 Mbps is converted at 1080p.
        let remux = VideoInfo(width: 1920, height: 1080)
        #expect(DownloadQuality.p1080.resolved(for: remux, sizeInBytes: 25_000_000 / 8 * 3600, runtime: 3600) == .p1080)
        // A 1080p file of 4 Mbps is already lighter: the original.
        #expect(DownloadQuality.p1080.resolved(for: remux, sizeInBytes: 4_000_000 / 8 * 3600, runtime: 3600) == .original)
    }

    @Test func aConvertedStreamIsAskedForAsHLSWithinTheLevel() async throws {
        let sources = StandInSources([Fixtures.a: StubServer("hls-request") { _, _ in .failure(.badServerResponse) }])
        let connection = try await sources.connection(for: Fixtures.a)
        let conversion = try #require(StreamLevel.mbps1_5.conversion)
        let url = try #require(connection.hlsStreamURL(
            itemID: "item", mediaSourceID: "source", conversion: conversion, playSessionID: "play-1",
            audioStreamIndex: 2, subtitleStreamIndex: 5
        ))
        #expect(url.path() == "/Videos/item/master.m3u8")
        let query = query(url)
        #expect(query["MediaSourceId"] == "source")
        #expect(query["PlaySessionId"] == "play-1")
        #expect(query["DeviceId"] == "device-1")
        #expect(query["VideoCodec"] == "h264")
        #expect(query["AudioCodec"] == "aac")
        #expect(query["SegmentContainer"] == "mp4")
        #expect(query["SegmentLength"] == "6")
        #expect(query["MaxStreamingBitrate"] == "1500000")
        #expect(query["VideoBitrate"] == "1372000")
        #expect(query["AudioBitrate"] == "128000")
        // Both: the server leaves out a height alone for a wide picture.
        #expect(query["MaxWidth"] == "854")
        #expect(query["MaxHeight"] == "480")
        // Encoded, so every attempt cuts the segments at the same times.
        #expect(query["AllowVideoStreamCopy"] == "false")
        #expect(query["AudioStreamIndex"] == "2")
        #expect(query["SubtitleStreamIndex"] == "5")
        #expect(query["SubtitleMethod"] == "Encode")
        #expect(query["ApiKey"] == "secret-token")
    }

    @Test func jellyfinsPlaylistsAreRead() throws {
        let master = URL(string: "https://example.org/jellyfin/Videos/x/master.m3u8?a=1")!
        let variant = try #require(HLSMediaPlaylist.variant(
            inMaster: "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1500000,CODECS=\"avc1\"\nmain.m3u8?a=1\n", relativeTo: master
        ))
        #expect(variant.absoluteString == "https://example.org/jellyfin/Videos/x/main.m3u8?a=1")
        let text = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-MAP:URI="hls1/main/-1.mp4?a=1&runtimeTicks=0"
        #EXTINF:6.000000, nodesc
        hls1/main/0.mp4?a=1
        #EXTINF:2.167000, nodesc
        hls1/main/1.mp4?a=1
        #EXT-X-ENDLIST
        """
        let playlist = try #require(HLSMediaPlaylist(text, relativeTo: variant))
        #expect(playlist.initURL.absoluteString == "https://example.org/jellyfin/Videos/x/hls1/main/-1.mp4?a=1&runtimeTicks=0")
        #expect(playlist.segments.count == 2)
        #expect(playlist.segments[1].url.path() == "/jellyfin/Videos/x/hls1/main/1.mp4")
        #expect(abs(playlist.duration - 8.167) < 0.001)
        // A list still being written is not taken.
        #expect(HLSMediaPlaylist(text.replacingOccurrences(of: "#EXT-X-ENDLIST", with: ""), relativeTo: variant) == nil)
    }

    @Test func joiningNumbersTheFragmentsAgainInOrder() {
        // Two segments from two runs of the server's conversion, each
        // numbering its fragment 1.
        func box(_ type: String, _ content: Data) -> Data {
            withUnsafeBytes(of: UInt32(8 + content.count).bigEndian) { Data($0) } + Data(type.utf8) + content
        }
        func segment(sequence: UInt32) -> Data {
            let mfhd = box("mfhd", Data([0, 0, 0, 0]) + withUnsafeBytes(of: sequence.bigEndian) { Data($0) })
            let traf = box("traf", Data(repeating: 7, count: 12))
            return box("styp", Data("msdh".utf8)) + box("moof", mfhd + traf) + box("mdat", Data(repeating: 1, count: 20))
        }
        var number: UInt32 = 1
        var first = segment(sequence: 1)
        var second = segment(sequence: 1)
        MP4Fragments.renumber(&first, from: &number)
        MP4Fragments.renumber(&second, from: &number)
        #expect(first == segment(sequence: 1))
        #expect(second == segment(sequence: 2))
        #expect(number == 3)
        // Bytes that are not boxes are left alone.
        var other = Data("not boxes at all".utf8)
        MP4Fragments.renumber(&other, from: &number)
        #expect(other == Data("not boxes at all".utf8))
    }

    // MARK: Sound

    /// English (the default), Spanish and French, as the languages film.
    private static let threeLanguages = #"""
    {"MediaSources":[{"Id":"source","MediaStreams":[
      {"Index":0,"Type":"Video","Codec":"h264"},
      {"Index":1,"Type":"Audio","Language":"eng","Codec":"aac","IsDefault":true},
      {"Index":2,"Type":"Audio","Language":"spa","Codec":"aac"},
      {"Index":3,"Type":"Audio","Language":"fre","Codec":"aac"}
    ]}]}
    """#

    @Test func aConvertedDownloadKeepsTheChosenSound() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hls = HLSStub("segments-sound", count: 3, playbackInfo: Self.threeLanguages)
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let asked = Mutex<[DownloadSound]>([])
        let manager = manager(sources, folder: folder, chooseSound: { streams, sound in
            asked.withLock { $0.append(sound) }
            let wanted = if case let .language(code) = sound { code } else { "spa" }
            return streams.first { $0.kind == .audio && $0.language?.hasPrefix(wanted) == true }?.index
        })
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p720)

        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.soundLanguage == "spa")
        #expect(done.sound == nil)
        #expect(asked.withLock { $0 } == [.myLanguages])
        let master = try #require(hls.server.recorded.first { $0.url.path().hasSuffix("/master.m3u8") })
        #expect(query(master.url)["AudioStreamIndex"] == "2")
    }

    @Test func oneSoundTrackLeavesItToTheServer() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = #"""
        {"MediaSources":[{"Id":"source","MediaStreams":[
          {"Index":0,"Type":"Video","Codec":"h264"},
          {"Index":1,"Type":"Audio","Language":"eng","Codec":"aac","IsDefault":true}
        ]}]}
        """#
        let hls = HLSStub("segments-one-sound", count: 2, playbackInfo: one)
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder, chooseSound: { streams, _ in
            streams.first { $0.kind == .audio }?.index
        })
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p720, sound: .language("fr"))
        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.soundLanguage == nil)
        #expect(done.sound == .language("fr"))
        let master = try #require(hls.server.recorded.first { $0.url.path().hasSuffix("/master.m3u8") })
        #expect(query(master.url)["AudioStreamIndex"] == nil)
    }

    @Test func segmentsCarryOnOnlyWithTheSameSound() {
        let a = CopyID(remoteID: Fixtures.a, itemID: "a")
        let b = CopyID(remoteID: Fixtures.a, itemID: "b")
        func parts(_ copy: CopyID, _ index: Int?, _ language: String?) -> SegmentParts {
            SegmentParts(copyID: copy, quality: .p720, durations: [6], audioIndex: index, audioLanguage: language)
        }
        let spanish = SoundChoice(index: 2, language: "spa", isDefault: false)
        let english = SoundChoice(index: 1, language: "eng", isDefault: true)
        typealias Runner = DownloadManager.Runner
        #expect(Runner.sameSound(parts(a, 2, "spa"), spanish, copy: a))
        #expect(!Runner.sameSound(parts(a, 1, "eng"), spanish, copy: a))
        // From before 0.8.0: the server took the default.
        #expect(Runner.sameSound(parts(a, nil, nil), english, copy: a))
        #expect(!Runner.sameSound(parts(a, nil, nil), spanish, copy: a))
        #expect(Runner.sameSound(parts(a, nil, nil), nil, copy: a))
        // Another copy numbers its streams its own way: the language counts.
        #expect(Runner.sameSound(parts(b, 5, "spa"), spanish, copy: a))
        #expect(!Runner.sameSound(parts(b, 2, "eng"), spanish, copy: a))
        #expect(!Runner.sameSound(parts(b, nil, nil), spanish, copy: a))
    }

    @Test func aListFromBeforeReadsWithNoSound() throws {
        let download = Download(item: Self.film, title: "Film", quality: .p720)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(download)) as! [String: Any]
        json.removeValue(forKey: "sound")
        json.removeValue(forKey: "soundLanguage")
        let read = try JSONDecoder().decode(Download.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(read.sound == nil && read.soundLanguage == nil)
        // "My languages" is saved as nothing, as before.
        #expect(Download(item: Self.film, title: "Film", quality: .p720, sound: .myLanguages).sound == nil)
    }

    // MARK: Downloading segments

    @Test func aConvertedDownloadIsFetchedBySegmentsAndJoined() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hls = HLSStub("segments-whole")
        let lines = Mutex<[String]>([])
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder, log: { line in lines.withLock { $0.append(line) } })
        await manager.start()
        let added = await manager.download(Self.film, title: "Film", quality: .p720)

        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.state == .done)
        #expect(done.resolvedQuality == .p720)
        #expect(done.segmentCount == hls.count)
        #expect(done.progress == 1)
        let file = try #require(await manager.store.file(for: [Self.film.historyID]))
        #expect(file.pathExtension == "mp4")
        #expect(try Data(contentsOf: file) == hls.joined)
        // Each segment once, a few at a time, and the parts are gone.
        #expect(hls.requests.values.allSatisfy { $0 == 1 })
        #expect(hls.requests.count == hls.count)
        #expect(!FileManager.default.fileExists(atPath: manager.store.partsFolder(of: added.id).path))
        // The server is told to stop converting once it is done.
        try await Task.sleep(for: .milliseconds(100))
        #expect(hls.server.recorded.contains { $0.method == "DELETE" && $0.url.path().hasSuffix("/Videos/ActiveEncodings") })
        // The log says how fast, and never the address or the token.
        let log = lines.withLock { $0 }
        #expect(log.contains { $0.contains("B/s") && $0.contains("network") })
        #expect(!log.contains { $0.contains("stub.local") || $0.contains("secret-token") || $0.contains("Film") })
    }

    @Test func onlyAFewSegmentsAreAskedForAtOnce() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // No segment comes: whatever is asked for stays on its way.
        let gate = StubServer.Gate()
        defer { gate.open() }
        let hls = HLSStub("segments-window") { index, _ in .held(HLSStub.bytes(of: index), gate: gate) }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p720)
        while hls.requests.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(hls.requests.keys.sorted() == [0, 1, 2])
        await manager.shutDown()
    }

    @Test func aBlipMidSegmentCostsOnlyThatSegment() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Segment 5's first transfer breaks off halfway.
        let hls = HLSStub("segments-blip") { index, attempt in
            index == 5 && attempt == 1 ? .failure(.networkConnectionLost) : nil
        }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p480)

        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.state == .done)
        let file = try #require(await manager.store.file(for: [Self.film.historyID]))
        #expect(try Data(contentsOf: file) == hls.joined)
        // Only segment 5 came twice; nothing before it was fetched again.
        #expect(hls.requests[5] == 2)
        #expect(hls.requests.filter { $0.key != 5 }.values.allSatisfy { $0 == 1 })
    }

    @Test func droppedConnectionsAreTriedAgainForAsLongAsTheServerAnswers() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Segment 3 fails eight times in a row: more than the old limit of
        // five before giving up and waiting.
        let hls = HLSStub("segments-stubborn", count: 6) { index, attempt in
            index == 3 && attempt <= 8 ? .failure(.networkConnectionLost) : nil
        }
        let states = Mutex<Set<String>>([])
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder)
        let watcher = Task {
            for await list in await manager.store.updates() {
                if let state = list.first?.state { states.withLock { _ = $0.insert("\(state)") } }
            }
        }
        defer { watcher.cancel() }
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p480)

        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.state == .done)
        #expect(hls.requests[3] == 9)
        #expect(!states.withLock { $0 }.contains("waiting"))
    }

    @Test func theBackoffDoublesUpToItsCap() {
        typealias Runner = DownloadManager.Runner
        #expect(Runner.backoff(after: 1, base: .seconds(1), cap: .seconds(60)) == .seconds(1))
        #expect(Runner.backoff(after: 2, base: .seconds(1), cap: .seconds(60)) == .seconds(2))
        #expect(Runner.backoff(after: 6, base: .seconds(1), cap: .seconds(60)) == .seconds(32))
        #expect(Runner.backoff(after: 7, base: .seconds(1), cap: .seconds(60)) == .seconds(60))
        #expect(Runner.backoff(after: 500, base: .seconds(1), cap: .seconds(60)) == .seconds(60))
    }

    @Test func anotherLaunchCarriesOnFromTheSegmentsOnDisk() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // In the first launch, segments from 6 on never come; in the next,
        // everything does.
        let launch = Mutex(1)
        let gate = StubServer.Gate()
        defer { gate.open() }
        let hls = HLSStub("segments-relaunch") { index, _ in
            launch.withLock { $0 } == 1 && index >= 6 ? .held(HLSStub.bytes(of: index), gate: gate) : nil
        }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let first = manager(sources, folder: folder)
        await first.start()
        let added = await first.download(Self.film, title: "Film", quality: .p1080)
        _ = await wait(in: first.store) { ($0.segmentsDone ?? 0) >= 6 }
        // The app stops with segments 0 to 5 on disk.
        await first.shutDown()
        launch.withLock { $0 = 2 }

        let second = manager(sources, folder: folder)
        #expect(await second.store.download(added.id)?.state == .downloading)
        await second.start()
        let done = try #require(await wait(in: second.store) { $0.state == .done })
        #expect(done.state == .done)
        let file = try #require(await second.store.file(for: [Self.film.historyID]))
        #expect(try Data(contentsOf: file) == hls.joined)
        // Nothing before segment 6 was fetched twice.
        #expect((0 ..< 6).allSatisfy { hls.requests[$0] == 1 })
    }

    @Test func anotherServerWithTheSameFileCarriesOnWhereTheFirstStopped() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Server a stops answering from segment 5 on; b has the same file.
        let a = HLSStub("segments-switch-a") { index, _ in index >= 5 ? .failure(.cannotConnectToHost) : nil }
        let b = HLSStub("segments-switch-b")
        let sources = StandInSources([Fixtures.a: a.server, Fixtures.b: b.server])
        sources.setOnline([copy(Fixtures.a), copy(Fixtures.b)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p720)
        // Once a stops answering, its health check says it is gone.
        while a.requests[5] == nil { try await Task.sleep(for: .milliseconds(5)) }
        sources.setOnline([copy(Fixtures.b)])

        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.state == .done)
        #expect(done.copyID?.remoteID == Fixtures.b)
        let file = try #require(await manager.store.file(for: [Self.film.historyID]))
        #expect(try Data(contentsOf: file) == b.joined)
        // b was only asked for what a had not sent.
        #expect((0 ..< 5).allSatisfy { b.requests[$0] == nil })
        #expect(b.requests[5] == 1)
    }

    /// A server in its grace window (reconnecting) is not answering now:
    /// the download goes on from one that answers rather than waiting on
    /// the copy it was coming from.
    @Test func aServerReconnectingGivesWayToOneThatAnswers() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = HLSStub("segments-grace-a") { index, _ in index >= 5 ? .failure(.cannotConnectToHost) : nil }
        let b = HLSStub("segments-grace-b")
        let sources = StandInSources([Fixtures.a: a.server, Fixtures.b: b.server])
        sources.setOnline([copy(Fixtures.a), copy(Fixtures.b)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p720)
        while a.requests[5] == nil { try await Task.sleep(for: .milliseconds(5)) }
        // a is reconnecting: still listed, after b, which answers.
        var reconnecting = copy(Fixtures.a)
        reconnecting.isAnswering = false
        sources.setOnline([copy(Fixtures.b), reconnecting])

        let done = try #require(await wait(in: manager.store, timeout: .seconds(20)) { $0.state == .done })
        #expect(done.state == .done)
        #expect(done.copyID?.remoteID == Fixtures.b)
        #expect((0 ..< 5).allSatisfy { b.requests[$0] == nil })
    }

    @Test func anotherServerWithADifferentFileStartsAgain() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = HLSStub("segments-other-a") { index, _ in index >= 5 ? .failure(.cannotConnectToHost) : nil }
        // Another file: another initialisation segment.
        let b = HLSStub("segments-other-b", initBytes: Data("INIT-B".utf8))
        let sources = StandInSources([Fixtures.a: a.server, Fixtures.b: b.server])
        sources.setOnline([copy(Fixtures.a), copy(Fixtures.b)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p720)
        while a.requests[5] == nil { try await Task.sleep(for: .milliseconds(5)) }
        sources.setOnline([copy(Fixtures.b)])

        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.state == .done)
        let file = try #require(await manager.store.file(for: [Self.film.historyID]))
        // Never a's segments under b's initialisation segment.
        #expect(try Data(contentsOf: file) == b.joined)
        #expect(b.requests[0] == 1)
    }

    @Test func aPausedConversionCarriesOnFromItsSegments() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let paused = Mutex(false)
        let gate = StubServer.Gate()
        defer { gate.open() }
        let hls = HLSStub("segments-pause") { index, attempt in
            index >= 4 && attempt == 1 && !paused.withLock({ $0 }) ? .held(HLSStub.bytes(of: index), gate: gate) : nil
        }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        let download = await manager.download(Self.film, title: "Film", quality: .p720)
        _ = await wait(in: manager.store) { ($0.segmentsDone ?? 0) >= 4 }

        await manager.pause(download.id)
        paused.withLock { $0 = true }
        #expect(await manager.store.download(download.id)?.state == .paused)
        await manager.runnerWake()
        #expect(await manager.store.download(download.id)?.state == .paused)

        await manager.resume(download.id)
        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.state == .done)
        let file = try #require(await manager.store.file(for: [Self.film.historyID]))
        #expect(try Data(contentsOf: file) == hls.joined)
        #expect((0 ..< 4).allSatisfy { hls.requests[$0] == 1 })
    }

    @Test func pausingAConversionLetsTheNextOneStart() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let paused = Mutex(false)
        let gate = StubServer.Gate()
        defer { gate.open() }
        let hls = HLSStub("segments-pause-next") { index, attempt in
            index >= 4 && attempt == 1 && !paused.withLock({ $0 }) ? .held(HLSStub.bytes(of: index), gate: gate) : nil
        }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        let first = await manager.download(Self.film, title: "Film", quality: .p720)
        let second = await manager.download(.film(MovieID(rawValue: "tmdb:45745")), title: "Second", quality: .p720)
        let third = await manager.download(.film(MovieID(rawValue: "tmdb:133701")), title: "Third", quality: .p720)
        _ = await wait(in: manager.store) { ($0.segmentsDone ?? 0) >= 4 }

        // The first two together: the second does not start in between.
        paused.withLock { $0 = true }
        await manager.pause([first.id, second.id])
        _ = try #require(await wait(in: manager.store) { $0.id == third.id && $0.state == .done })
        #expect(await manager.store.all.map(\.state) == [.paused, .paused, .done])
        #expect(await manager.store.download(second.id)?.segmentsDone == nil)
    }

    @Test func pausingEverythingKeepsTheSegmentsAndHoldsAcrossALaunch() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let paused = Mutex(false)
        let gate = StubServer.Gate()
        defer { gate.open() }
        let hls = HLSStub("segments-pause-all") { index, attempt in
            index >= 4 && attempt == 1 && !paused.withLock({ $0 }) ? .held(HLSStub.bytes(of: index), gate: gate) : nil
        }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let other = DownloadItem.film(MovieID(rawValue: "tmdb:45745"))
        let first = manager(sources, folder: folder)
        await first.start()
        let converting = await first.download(Self.film, title: "Film", quality: .p720)
        let queued = await first.download(other, title: "Other", quality: .p720)
        _ = await wait(in: first.store) { ($0.segmentsDone ?? 0) >= 4 }

        await first.pauseAll()
        paused.withLock { $0 = true }
        #expect(await first.store.all.map(\.state) == [.paused, .paused])
        await first.runnerWake()
        #expect(await first.store.all.map(\.state) == [.paused, .paused])
        // The segments on disk stay.
        let parts = first.store.partsFolder(of: converting.id)
        #expect((0 ..< 4).allSatisfy { FileManager.default.fileExists(atPath: SegmentJob.file(of: $0, in: parts).path) })
        await first.shutDown()
        // Counted once the first is gone: a segment already on its way when
        // everything was paused can reach the server a moment later.
        let asked = hls.requests

        // Another launch, and the background session waking the app: still
        // nothing starts.
        let second = manager(sources, folder: folder)
        await second.start()
        await second.runnerWake()
        #expect(await second.store.all.map(\.state) == [.paused, .paused])
        #expect(hls.requests == asked)

        await second.resumeAll()
        let both = try #require(await waitForAll(.done, in: second.store))
        #expect(both.map(\.id) == [converting.id, queued.id])
        // In their old order: the one that was downloading first.
        let firstDone = try #require(both[0].finishedAt)
        let secondDone = try #require(both[1].finishedAt)
        #expect(firstDone <= secondDone)
        let file = try #require(await second.store.file(for: [Self.film.historyID]))
        #expect(try Data(contentsOf: file) == hls.joined)
    }

    /// Waits until every download is in `state`.
    private func waitForAll(_ state: Download.State, in store: DownloadStore, timeout: Duration = .seconds(60)) async -> [Download]? {
        let updates = await store.updates()
        return await withTaskGroup(of: [Download]?.self) { group in
            group.addTask {
                for await list in updates where !list.isEmpty && list.allSatisfy({ $0.state == state }) {
                    return list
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
    }

    @Test func aDroppedConnectionAsAskedIsCarriedOnFrom() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = StubServer.Gate()
        defer { gate.open() }
        let hls = HLSStub("segments-dropped") { index, attempt in
            index == 4 && attempt == 1 ? .held(HLSStub.bytes(of: index), gate: gate) : nil
        }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p720)
        _ = await wait(in: manager.store) { ($0.segmentsDone ?? 0) >= 4 }

        // Segment 4 is halfway; any others on their way are dropped too.
        let parts = manager.store.partsFolder(of: try #require(await manager.store.all.first).id)
        let onDisk = Set((try FileManager.default.contentsOfDirectory(atPath: parts.path)).compactMap { name in
            name.hasSuffix(".m4s") ? Int(name.dropLast(4)) : nil
        })
        await manager.simulateDroppedConnection()
        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.state == .done)
        #expect(hls.requests[4] == 2)
        #expect(!onDisk.isEmpty)
        // What was on disk was not fetched again.
        #expect(onDisk.allSatisfy { hls.requests[$0] == 1 })
    }

    @Test func removingAConversionRemovesItsParts() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = StubServer.Gate()
        defer { gate.open() }
        let hls = HLSStub("segments-remove") { index, _ in index >= 3 ? .held(HLSStub.bytes(of: index), gate: gate) : nil }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        let download = await manager.download(Self.film, title: "Film", quality: .p720)
        _ = await wait(in: manager.store) { ($0.segmentsDone ?? 0) >= 3 }
        #expect(FileManager.default.fileExists(atPath: manager.store.partsFolder(of: download.id).path))

        await manager.remove(download.id)
        #expect(!FileManager.default.fileExists(atPath: manager.store.partsFolder(of: download.id).path))
        #expect(await manager.store.all.isEmpty)
        // The server was told before the removal was over: nothing of it
        // is left to reach the server later.
        #expect(hls.stopCount == 1)
    }

    // MARK: In the background

    @Test func aDownloadAsksForLongerSegmentsThanThePlayer() async throws {
        let sources = StandInSources([Fixtures.a: StubServer("hls-download-length") { _, _ in .failure(.badServerResponse) }])
        let connection = try await sources.connection(for: Fixtures.a)
        let url = try #require(copy(Fixtures.a).convertedRequest(at: .p720, from: connection, playSessionID: "play-1"))
        #expect(query(url)["SegmentLength"] == String(RemoteConnection.downloadSegmentLength))
        #expect(RemoteConnection.downloadSegmentLength == 30)
        #expect(RemoteConnection.segmentLength == 6)
    }

    @Test func oneSegmentAtATimeByDefault() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = StubServer.Gate()
        defer { gate.open() }
        let hls = HLSStub("segments-default-window") { index, _ in .held(HLSStub.bytes(of: index), gate: gate) }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let manager = DownloadManager(
            store: DownloadStore(dataDirectory: folder), sources: sources, configuration: configuration,
            recheckInterval: .seconds(3600)
        )
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p720)
        while hls.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(hls.requests.keys.sorted() == [0])
        await manager.shutDown()
    }

    @Test func queuingAheadHandsEveryRemainingSegmentToTheSession() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Nothing comes until the gate opens: what is asked for stays on
        // its way, as with the system holding it.
        let gate = StubServer.Gate()
        defer { gate.open() }
        let hls = HLSStub("segments-ahead") { index, _ in .held(HLSStub.bytes(of: index), gate: gate) }
        let lines = Mutex<[String]>([])
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder, window: 2, log: { line in lines.withLock { $0.append(line) } })
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p720)
        while hls.requests.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(hls.requests.count == 2)

        // The app leaves the front: every remaining segment is asked for.
        await manager.setQueuesAhead(true)
        while hls.requests.count < hls.count { try await Task.sleep(for: .milliseconds(5)) }
        #expect(hls.requests.values.allSatisfy { $0 == 1 })
        #expect(lines.withLock { $0 }.contains { $0.contains("10 segments handed to the system") })

        // Back in the front, what was handed over stays; it all arrives
        // and is joined once.
        await manager.setQueuesAhead(false)
        gate.open()
        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.state == .done)
        let file = try #require(await manager.store.file(for: [Self.film.historyID]))
        #expect(try Data(contentsOf: file) == hls.joined)
        #expect(hls.requests.values.allSatisfy { $0 == 1 })
    }

    @Test func aDownloadStartedWhileQueuingAheadAsksForEverythingAtOnce() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = StubServer.Gate()
        defer { gate.open() }
        let hls = HLSStub("segments-ahead-limit") { index, _ in .held(HLSStub.bytes(of: index), gate: gate) }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        // At most five handed over at once.
        let manager = manager(sources, folder: folder, window: 2, aheadLimit: 5)
        await manager.setQueuesAhead(true)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p720)
        while hls.requests.count < 5 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(hls.requests.keys.sorted() == [0, 1, 2, 3, 4])
        // As they end, the next are handed over, up to the limit again.
        gate.open()
        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.state == .done)
        #expect(hls.requests.values.allSatisfy { $0 == 1 })
    }

    @Test func aSegmentTheSystemFinishedAfterARelaunchIsKept() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // In the first launch, segments from 6 on never come.
        let launch = Mutex(1)
        let gate = StubServer.Gate()
        defer { gate.open() }
        let hls = HLSStub("segments-adopted") { index, _ in
            launch.withLock { $0 } == 1 && index >= 6 ? .held(HLSStub.bytes(of: index), gate: gate) : nil
        }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let first = manager(sources, folder: folder)
        await first.start()
        let added = await first.download(Self.film, title: "Film", quality: .p720)
        _ = await wait(in: first.store) { ($0.segmentsDone ?? 0) >= 6 }
        await first.shutDown()
        launch.withLock { $0 = 2 }
        let parts = first.store.partsFolder(of: added.id)
        let generation = try #require(SegmentParts.read(in: parts)?.generation)

        // What the system still had at the next launch: segment 6 of these
        // parts, segment 7 of parts started again since, and segment 8 from
        // a build before 0.7.2, which said not which parts.
        let elsewhere = URLSession(configuration: .ephemeral)
        defer { elsewhere.invalidateAndCancel() }
        func task(_ label: String) -> URLSessionDownloadTask {
            let task = elsewhere.downloadTask(with: URL(string: "https://stub.invalid/segment")!)
            task.taskDescription = label
            return task
        }
        let kept = task(TaskLabel(id: added.id, segment: 6, parts: generation).description)
        let stale = task(TaskLabel(id: added.id, segment: 7, parts: UUID()).description)
        let old = task("\(added.id.uuidString)#8")
        let second = manager(sources, folder: folder)
        await second.start(adopting: [kept, stale, old])
        #expect(stale.state != .suspended)
        #expect(old.state != .suspended)

        // The system hands over segment 6: it is kept, not asked for again.
        let file = folder.appending(path: "from-the-system")
        try HLSStub.bytes(of: 6).write(to: file)
        await second.segmentFinished(kept, file: file)
        let done = try #require(await wait(in: second.store) { $0.state == .done })
        #expect(done.state == .done)
        let joined = try #require(await second.store.file(for: [Self.film.historyID]))
        #expect(try Data(contentsOf: joined) == hls.joined)
        #expect(hls.requests[6] == 1)
        #expect((0 ..< 6).allSatisfy { hls.requests[$0] == 1 })
    }

    @Test func anOlderBuildsShortSegmentsStartAgainCleanly() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hls = HLSStub("segments-older-build", count: 4)
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([copy(Fixtures.a)])
        let manager = manager(sources, folder: folder)
        let download = await manager.store.add(Download(item: Self.film, title: "Film", quality: .p720))
        // Parts as 0.7.1 left them: 6-second segments, no generation.
        let parts = manager.store.partsFolder(of: download.id)
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        let durations = Array(repeating: 6.0, count: 20)
        let older = #"{"copyID":"# + String(decoding: try JSONEncoder().encode(copy(Fixtures.a).id), as: UTF8.self)
            + #","quality":"720p","durations":"# + String(decoding: try JSONEncoder().encode(durations), as: UTF8.self) + "}"
        try Data(older.utf8).write(to: SegmentParts.url(in: parts))
        #expect(SegmentParts.read(in: parts)?.generation == nil)
        #expect(SegmentParts.read(in: parts)?.durations == durations)
        try Data("INIT-A".utf8).write(to: SegmentJob.initFile(in: parts))
        for index in 0 ..< 3 { try Data("short \(index)".utf8).write(to: SegmentJob.file(of: index, in: parts)) }

        await manager.start()
        let done = try #require(await wait(in: manager.store) { $0.state == .done })
        #expect(done.state == .done)
        let file = try #require(await manager.store.file(for: [Self.film.historyID]))
        #expect(try Data(contentsOf: file) == hls.joined)
        #expect(hls.requests.count == hls.count)
    }

    @Test func taskLabelsSayWhichPartsASegmentIsFor() throws {
        let id = UUID()
        let parts = UUID()
        #expect(TaskLabel(TaskLabel(id: id).description) == TaskLabel(id: id))
        #expect(TaskLabel(TaskLabel(id: id, segment: 3, parts: parts).description) == TaskLabel(id: id, segment: 3, parts: parts))
        // 0.7.1's labels still read, with no parts.
        #expect(TaskLabel("\(id.uuidString)#3") == TaskLabel(id: id, segment: 3))
        #expect(TaskLabel("\(id.uuidString)#3#junk") == nil)
    }
}
