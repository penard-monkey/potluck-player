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

/// Audio only: the level, its address on the server and its downloads.
@Suite struct AudioOnlyTests {
    private static let film = DownloadItem.film(MovieID(rawValue: "tmdb:10378"))

    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    private func connection(_ name: String) async throws -> RemoteConnection {
        let sources = StandInSources([Fixtures.a: StubServer(name) { _, _ in .failure(.badServerResponse) }])
        return try await sources.connection(for: Fixtures.a)
    }

    private func sound(_ index: Int, default isDefault: Bool = false, channels: Int? = 2, language: String? = nil) -> SourceStream {
        SourceStream(index: index, kind: .audio, language: language, displayTitle: nil, isForced: false, isDefault: isDefault, channels: channels)
    }

    // MARK: The level

    @Test func audioOnlyIsTheLastLevelAndNeverTheOriginal() throws {
        #expect(StreamLevel.allCases.last == .audioOnly)
        #expect(StreamLevel.converted.last == .audioOnly)
        #expect(StreamLevel(name: "audio") == .audioOnly)
        #expect(StreamLevel(name: "Audio Only") == .audioOnly)
        #expect(StreamLevel(name: "audio-only") == .audioOnly)
        #expect(StreamLevel.audioOnly.label == "Audio Only")
        #expect(StreamLevel.audioOnly.isAudioOnly)
        #expect(!StreamLevel.kbps720.isAudioOnly)
        #expect(StreamLevel.audioOnly.pictureLabel == nil)
        #expect(StreamLevel.mbps3.pictureLabel == "720p")
        // However light the file, its picture is not wanted.
        #expect(StreamLevel.audioOnly.resolved(width: 320, height: 240, bitrate: 100_000) == .audioOnly)
        #expect(StreamLevel.audioOnly.resolved(width: nil, height: nil, bitrate: nil) == .audioOnly)
        let conversion = try #require(StreamLevel.audioOnly.conversion)
        #expect(conversion.isAudioOnly)
        #expect(conversion.audioBitrate == 160_000)
        #expect(conversion.audioChannels == 2)
        #expect(StreamLevel.kbps720.conversion?.isAudioOnly == false)
        // A setting saved by this build reads back.
        let saved = try JSONEncoder().encode(StreamLevel.audioOnly)
        #expect(try JSONDecoder().decode(StreamLevel.self, from: saved) == .audioOnly)
    }

    // MARK: The address

    @Test func theSoundAloneIsAskedForWhenNoTrackIsChosen() async throws {
        let connection = try await connection("audio-request")
        let conversion = try #require(StreamLevel.audioOnly.conversion)
        let url = try #require(connection.hlsStreamURL(
            itemID: "item", mediaSourceID: "source", conversion: conversion, playSessionID: "play-1", subtitleStreamIndex: 4
        ))
        // The media playlist: the master fails for a video item.
        #expect(url.path() == "/Audio/item/main.m3u8")
        let query = query(url)
        #expect(query["MediaSourceId"] == "source")
        #expect(query["PlaySessionId"] == "play-1")
        #expect(query["DeviceId"] == "device-1")
        #expect(query["AudioCodec"] == "aac")
        #expect(query["AudioBitrate"] == "160000")
        #expect(query["AudioChannels"] == "2")
        #expect(query["SegmentContainer"] == "mp4")
        #expect(query["SegmentLength"] == "6")
        #expect(query["VideoCodec"] == nil)
        #expect(query["MaxWidth"] == nil)
        // Nothing to draw subtitles into.
        #expect(query["SubtitleStreamIndex"] == nil)
        #expect(query["ApiKey"] == "secret-token")
    }

    @Test func theServersOwnTrackIsTheDefaultThenTheMostChannelsThenTheFirst() {
        #expect(SourceStream.serversOwnSound(in: [sound(1), sound(2, default: true), sound(3)])?.index == 2)
        #expect(SourceStream.serversOwnSound(in: [sound(1, channels: 2), sound(2, channels: 6)])?.index == 2)
        #expect(SourceStream.serversOwnSound(in: [sound(1, default: true, channels: 2), sound(2, channels: 6)])?.index == 1)
        #expect(SourceStream.serversOwnSound(in: [sound(3), sound(1), sound(2)])?.index == 1)
        let subtitle = SourceStream(index: 0, kind: .subtitle, language: nil, displayTitle: nil, isForced: false, isDefault: true)
        #expect(SourceStream.serversOwnSound(in: [subtitle]) == nil)
    }

    @Test func theServersOwnTrackComesAloneAndAnotherComesWithATinyPicture() async throws {
        let connection = try await connection("audio-track")
        let conversion = try #require(StreamLevel.audioOnly.conversion)
        let streams = [sound(1, default: true, language: "eng"), sound(2, language: "spa")]

        let own = try #require(connection.hlsStreamURL(
            itemID: "item", mediaSourceID: "source", conversion: conversion, playSessionID: "p", audioStreamIndex: 1, streams: streams
        ))
        #expect(own.path() == "/Audio/item/main.m3u8")

        // The sound-only stream names no track to the converter: Spanish
        // comes in the video's stream, whose picture is as small as it gets.
        let other = try #require(connection.hlsStreamURL(
            itemID: "item", mediaSourceID: "source", conversion: conversion, playSessionID: "p", audioStreamIndex: 2,
            subtitleStreamIndex: 4, streams: streams
        ))
        #expect(other.path() == "/Videos/item/master.m3u8")
        let query = query(other)
        #expect(query["AudioStreamIndex"] == "2")
        #expect(query["MaxWidth"] == "160")
        #expect(query["MaxHeight"] == "90")
        #expect(query["VideoBitrate"] == "40000")
        #expect(query["AudioBitrate"] == "160000")
        #expect(query["SubtitleStreamIndex"] == nil)

        // Not knowing the streams, a track asked for is kept.
        let unknown = try #require(connection.hlsStreamURL(
            itemID: "item", mediaSourceID: "source", conversion: conversion, playSessionID: "p", audioStreamIndex: 1
        ))
        #expect(unknown.path() == "/Videos/item/master.m3u8")
    }

    @Test func aMediaPlaylistIsReadAsItIs() async throws {
        let hls = HLSStub("audio-playlist", count: 5)
        let sources = StandInSources([Fixtures.a: hls.server])
        let connection = try await sources.connection(for: Fixtures.a)
        let conversion = try #require(StreamLevel.audioOnly.conversion)
        let url = try #require(connection.hlsStreamURL(itemID: "item", mediaSourceID: nil, conversion: conversion, playSessionID: "p"))
        let playlist = try await connection.hlsSegments(at: url)
        #expect(playlist.segments.count == 5)
        #expect(!hls.server.recorded.contains { $0.url.path().hasSuffix("master.m3u8") })
    }

    // MARK: Downloads

    @Test func audioIsADownloadSizeThatIsAlwaysConverted() throws {
        #expect(DownloadQuality.audio.level == .audioOnly)
        #expect(DownloadQuality(rawValue: "audio") == .audio)
        let small = VideoInfo(width: 640, height: 360)
        #expect(DownloadQuality.audio.resolved(for: small, sizeInBytes: 1000, runtime: 3600) == .audio)
        // An hour: the sound's bitrate with room for the tiny picture,
        // never more than the file.
        let copy = DownloadCopy(
            id: CopyID(remoteID: Fixtures.a, itemID: "item"), mediaSourceID: nil, video: VideoInfo(width: 1920, height: 1080),
            sizeInBytes: 4_000_000_000, container: "mkv", runtime: 3600
        )
        #expect(copy.estimate(at: .audio) == Int64(90_000_000))
        #expect(copy.resolved(.audio) == .audio)
        let tiny = DownloadCopy(
            id: CopyID(remoteID: Fixtures.a, itemID: "item"), mediaSourceID: nil, video: nil, sizeInBytes: 1000, container: "mp4", runtime: 3600
        )
        #expect(tiny.estimate(at: .audio) == 1000)
    }

    @Test func downloadListsOfEarlierBuildsStillRead() throws {
        let item = Self.film
        let old = Download(item: item, title: "Film", quality: .p720)
        let encoded = try JSONEncoder().encode([old])
        #expect(try JSONDecoder().decode([Download].self, from: encoded).first?.quality == .p720)
        let audio = Download(item: item, title: "Film", quality: .audio)
        let back = try JSONDecoder().decode([Download].self, from: JSONEncoder().encode([audio]))
        #expect(back.first?.quality == .audio)
    }

    @Test func anAudioOnlyDownloadIsFetchedAsTheSoundAloneAndJoined() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hls = HLSStub("audio-download", count: 6)
        let lines = Mutex<[String]>([])
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([DownloadCopy(
            id: CopyID(remoteID: Fixtures.a, itemID: "item-a"), mediaSourceID: "source-a", video: VideoInfo(width: 1920, height: 1080),
            sizeInBytes: 200_000_000, container: "mkv", runtime: 32.5
        )])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let manager = DownloadManager(
            store: DownloadStore(dataDirectory: folder), sources: sources, configuration: configuration,
            retryDelay: .milliseconds(20), maxRetryDelay: .milliseconds(80), recheckInterval: .seconds(3600),
            log: { line in lines.withLock { $0.append(line) } }
        )
        await manager.start()
        _ = await manager.download(Self.film, title: "Film", quality: .audio)

        let deadline = ContinuousClock.now + .seconds(30)
        var done: Download?
        while ContinuousClock.now < deadline {
            if let first = await manager.store.all.first, first.state == .done || { if case .failed = first.state { true } else { false } }() {
                done = first
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let finished = try #require(done)
        #expect(finished.state == .done)
        #expect(finished.resolvedQuality == .audio)
        let file = try #require(await manager.store.file(for: [Self.film.historyID]))
        #expect(try Data(contentsOf: file) == hls.joined)
        // The sound alone was asked for, at the download's segment length.
        let playlist = try #require(hls.server.recorded.first { $0.url.path().hasSuffix("main.m3u8") })
        #expect(playlist.url.path() == "/Audio/item-a/main.m3u8")
        #expect(query(playlist.url)["SegmentLength"] == "30")
        let log = lines.withLock { $0 }
        #expect(log.contains { $0.contains("audio only") && $0.contains("network") })
        #expect(!log.contains { $0.contains("Film") || $0.contains("secret-token") })
    }
}
