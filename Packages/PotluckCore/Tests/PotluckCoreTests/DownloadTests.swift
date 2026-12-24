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
import Synchronization
import Testing

/// Copies and connections a test decides, for the downloader.
final class StandInSources: DownloadSources, @unchecked Sendable {
    private let state = Mutex<[DownloadCopy]>([])
    private let servers: [RemoteID: StubServer]
    private let broadcast = Broadcast<Void>()

    init(_ servers: [RemoteID: StubServer]) {
        self.servers = servers
    }

    /// The copies online now, nearest first.
    func setOnline(_ copies: [DownloadCopy]) {
        state.withLock { $0 = copies }
        broadcast.send(())
    }

    func copies(of _: DownloadItem) async -> [DownloadCopy] {
        state.withLock { $0 }
    }

    func connection(for remote: RemoteID) async throws -> RemoteConnection {
        guard let server = servers[remote] else { throw RemoteError.invalidAddress }
        let account = Remote(
            address: server.address(), serverID: "server-\(remote)", serverName: "\(remote)",
            userID: "user", username: "viewer", deviceID: "device-1"
        )
        return try RemoteConnection(credential: Credential(remote: account, token: "secret-token"), identity: ClientIdentity(deviceName: "tests"))
    }

    func changes() async -> AsyncStream<Void> {
        broadcast.stream()
    }
}

@Suite struct DownloadTests {
    private static let film = DownloadItem.film(MovieID(rawValue: "tmdb:10378"))
    private static let fileBytes = Data((0 ..< 200_000).map { UInt8($0 % 251) })

    private func copy(_ remote: RemoteID, width: Int = 1920, height: Int = 1080, runtime: TimeInterval = 600) -> DownloadCopy {
        DownloadCopy(
            id: CopyID(remoteID: remote, itemID: "item-\(remote)"), mediaSourceID: "source-\(remote)",
            video: VideoInfo(width: width, height: height), sizeInBytes: Int64(Self.fileBytes.count),
            container: "mkv", runtime: runtime
        )
    }

    private func manager(_ sources: StandInSources, folder: URL) -> DownloadManager {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return DownloadManager(
            store: DownloadStore(dataDirectory: folder), sources: sources,
            // No timer: a waiting download starts again only when told a
            // server is back, as these tests tell it.
            configuration: configuration, retryDelay: .milliseconds(50), recheckInterval: .seconds(3600)
        )
    }

    /// Waits until the first download reaches `state`, as the store tells
    /// it: no clock decides the outcome. The timeout only stops a test that
    /// would otherwise hang, and is far beyond what any machine needs.
    private func wait(for state: Download.State, in store: DownloadStore, timeout: Duration = .seconds(60)) async -> Download? {
        let updates = await store.updates()
        let reached = await withTaskGroup(of: Download?.self) { group in
            group.addTask {
                for await list in updates {
                    if let download = list.first, download.state == state { return download }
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

    // MARK: Sizes and requests

    @Test func aSizeNotHeavierThanTheFileIsTheOriginal() {
        let small = VideoInfo(width: 1280, height: 534)
        // 1 GB for two hours: about 1.1 Mbps.
        let size: Int64 = 1_000_000_000
        #expect(DownloadQuality.p720.resolved(for: small, sizeInBytes: size, runtime: 7200) == .original)
        #expect(DownloadQuality.p1080.resolved(for: small, sizeInBytes: size, runtime: 7200) == .original)
        #expect(DownloadQuality.p480.resolved(for: small, sizeInBytes: size, runtime: 7200) == .p480)
        #expect(DownloadQuality.p1080.resolved(for: VideoInfo(width: 3840, height: 1602), sizeInBytes: size, runtime: 7200) == .p1080)
        // A file the server never measured is converted.
        #expect(DownloadQuality.p720.resolved(for: nil) == .p720)
        #expect(DownloadQuality.p720.resolved(for: small) == .p720)
        #expect(DownloadQuality.standard == .p1080)
    }

    @Test func theOriginalIsTheFileAsItIs() async throws {
        let sources = StandInSources([Fixtures.a: StubServer("download-original") { _, _ in .failure(.badServerResponse) }])
        let connection = try await sources.connection(for: Fixtures.a)
        let copy = copy(Fixtures.a, width: 1280, height: 720)
        #expect(copy.resolved(.p720) == .original)
        let request = try #require(copy.originalRequest(from: connection))
        #expect(request.url.path() == "/Videos/item-server-a-user/stream")
        #expect(query(request.url)["static"] == "true" || query(request.url)["Static"] == "true")
        #expect(request.fileExtension == "mkv")
    }

    @Test func aSmallerSizeIsConvertedByTheServer() async throws {
        let sources = StandInSources([Fixtures.a: StubServer("download-converted") { _, _ in .failure(.badServerResponse) }])
        let connection = try await sources.connection(for: Fixtures.a)
        let copy = copy(Fixtures.a, runtime: 100)
        #expect(copy.resolved(.p480) == .p480)
        let url = try #require(copy.convertedRequest(at: .p480, from: connection, playSessionID: "s"))
        #expect(url.path() == "/Videos/item-server-a-user/master.m3u8")
        let query = query(url)
        #expect(query["MediaSourceId"] == "source-server-a-user")
        #expect(query["VideoCodec"] == "h264")
        #expect(query["AudioCodec"] == "aac")
        #expect(query["MaxHeight"] == "480")
        #expect(query["MaxWidth"] == "854")
        #expect(query["MaxStreamingBitrate"] == "1500000")
        #expect(query["DeviceId"] == "device-1")
        #expect(query["PlaySessionId"] == "s")
        // At most the bitrate for the length, and never more than the file.
        #expect(copy.estimate(at: .p480) == min(Int64(100 * 1_500_000 / 8), Int64(Self.fileBytes.count)))
    }

    @Test func extensionsComeFromTheContainer() {
        #expect(DownloadCopy.fileExtension(of: "mov,mp4,m4a") == "mov")
        #expect(DownloadCopy.fileExtension(of: nil) == "video")
        #expect(DownloadCopy.fileExtension(of: "../x") == "video")
    }

    // MARK: States

    @Test func statesMoveAsThePersonAndTheTransferSay() {
        var download = Download(item: Self.film, title: "Film", quality: .p1080)
        #expect(download.state == .queued)
        download.pause()
        #expect(download.state == .paused)
        download.resume()
        #expect(download.state == .queued)
        download.state = .downloading
        download.expectedBytes = 1000
        download.isEstimate = true
        download.progressed(written: 2000, expected: nil)
        #expect(download.progress == 0.99)
        download.progressed(written: 500, expected: 1000)
        #expect(download.progress == 0.5)
        #expect(!download.isEstimate)
        download.finished()
        #expect(download.isDone)
        #expect(download.progress == 1)
        // A finished download is not paused or resumed.
        download.pause()
        #expect(download.isDone)
        var failed = Download(item: Self.film, title: "Film", quality: .p1080)
        failed.state = .failed("No")
        failed.bytesWritten = 10
        failed.resume()
        #expect(failed.state == .queued)
        #expect(failed.bytesWritten == 0)
    }

    @Test func aDownloadedFilmIsPlayableWithEveryServerOffline() {
        let movie = MovieMerger.merge([Fixtures.catalog(Fixtures.a, [Fixtures.copy(Fixtures.a, "1", "Film", tmdb: "10378")])])[0]
        let offline: HealthSnapshot = [Fixtures.a: .offline(lastSeen: nil)]
        #expect(!LibraryEntry(movie: movie, health: offline).isPlayable)
        let downloaded = LibraryEntry(movie: movie, health: offline, downloaded: [movie.id])
        #expect(downloaded.isPlayable)
        #expect(downloaded.isDownloaded)
        #expect(downloaded.nearestCopy == nil)
    }

    // MARK: Downloading

    @Test func itDownloadsTheOriginalFromTheNearestCopyAndKeepsIt() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = StubServer("download-whole") { _, _ in .bytes(200, Self.fileBytes, chunks: 4) }
        let sources = StandInSources([Fixtures.a: server])
        sources.setOnline([copy(Fixtures.a, width: 640, height: 360)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p1080)

        let done = try #require(await wait(for: .done, in: manager.store))
        #expect(done.state == .done)
        #expect(done.resolvedQuality == .original)
        #expect(done.copyID == copy(Fixtures.a).id)
        let file = try #require(await manager.store.file(for: [Self.film.historyID]))
        #expect(try Data(contentsOf: file) == Self.fileBytes)
        #expect(file.pathExtension == "mkv")
        // Named by its own ID, never the title.
        #expect(!file.lastPathComponent.contains("Film"))
        #expect(await manager.store.downloadedIDs == [Self.film.historyID])
        #expect(await manager.store.bytesUsed >= Int64(Self.fileBytes.count))
        let excluded = try folder.appending(path: "Downloads").resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(excluded.isExcludedFromBackup == true)

        // Another launch reads the same list.
        let again = DownloadStore(dataDirectory: folder)
        #expect(await again.all.map(\.id) == [done.id])
        #expect(await again.all.first?.isDone == true)
    }

    @Test func aDownloadIsOnlyAddedOnce() async {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        let first = await store.add(Download(item: Self.film, title: "Film", quality: .p1080))
        let again = await store.add(Download(item: Self.film, title: "Film", quality: .p1080))
        #expect(first.id == again.id)
        #expect(await store.all.count == 1)
        // Another size is another version, kept beside it
        // (`DownloadVersionTests` has the rest).
        let second = await store.add(Download(item: Self.film, title: "Film", quality: .p480))
        #expect(first.id != second.id)
        #expect(await store.all.map(\.id) == [first.id, second.id])
    }

    @Test func aServerThatRefusesIsLeftForAnotherCopy() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = StubServer("download-refuses") { _, _ in .json(500, "{}") }
        let b = StubServer("download-sends") { _, _ in .bytes(200, Self.fileBytes) }
        let sources = StandInSources([Fixtures.a: a, Fixtures.b: b])
        sources.setOnline([copy(Fixtures.a, width: 640, height: 360), copy(Fixtures.b, width: 640, height: 360)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .original)

        let done = try #require(await wait(for: .done, in: manager.store))
        #expect(done.state == .done)
        #expect(done.copyID?.remoteID == Fixtures.b)
        // The file was asked for once; the list of its subtitles is asked
        // for beside it.
        #expect(a.recorded.filter { !$0.url.path().hasSuffix("/PlaybackInfo") }.count == 1)
    }

    @Test func aDroppedConnectionCarriesOnFromAnotherCopy() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = StubServer("download-drops") { _, _ in .failure(.networkConnectionLost) }
        let b = StubServer("download-takes-over") { _, _ in .bytes(200, Self.fileBytes) }
        let sources = StandInSources([Fixtures.a: a, Fixtures.b: b])
        sources.setOnline([copy(Fixtures.a, width: 640, height: 360), copy(Fixtures.b, width: 640, height: 360)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .original)
        // Once a's connection drops, its health check says it is gone.
        while a.recorded.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        sources.setOnline([copy(Fixtures.b, width: 640, height: 360)])

        let done = try #require(await wait(for: .done, in: manager.store))
        #expect(done.state == .done)
        #expect(done.copyID?.remoteID == Fixtures.b)
    }

    @Test func withNoServerOnlineItWaitsAndStartsWhenOneIsBack() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = StubServer("download-waits") { _, _ in .bytes(200, Self.fileBytes) }
        let sources = StandInSources([Fixtures.a: server])
        let manager = manager(sources, folder: folder)
        await manager.start()
        await manager.download(Self.film, title: "Film", quality: .p1080)
        #expect(await wait(for: .waiting, in: manager.store)?.state == .waiting)

        sources.setOnline([copy(Fixtures.a, width: 640, height: 360)])
        #expect(await wait(for: .done, in: manager.store)?.state == .done)
    }

    @Test func pausingStopsItAndResumingFinishesIt() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // The first request stops halfway and stays there; the one after the
        // pause sends the whole file.
        let gate = StubServer.Gate()
        let requests = Mutex(0)
        let server = StubServer("download-pauses") { _, request in
            // Only the file is counted: the list of its subtitles is asked
            // for beside it.
            guard request.url.path().hasSuffix("/stream") else { return .json(404, "{}") }
            let count = requests.withLock { $0 += 1; return $0 }
            return count == 1 ? .held(Self.fileBytes, gate: gate) : .bytes(200, Self.fileBytes)
        }
        let sources = StandInSources([Fixtures.a: server])
        sources.setOnline([copy(Fixtures.a, width: 640, height: 360)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        let download = await manager.download(Self.film, title: "Film", quality: .original)
        while requests.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await wait(for: .downloading, in: manager.store)?.state == .downloading)

        await manager.pause(download.id)
        #expect(await manager.store.download(download.id)?.state == .paused)
        // Paused stays paused: nothing starts it again by itself.
        await manager.runnerWake()
        #expect(await manager.store.download(download.id)?.state == .paused)
        #expect(requests.withLock { $0 } == 1)

        await manager.resume(download.id)
        let done = try #require(await wait(for: .done, in: manager.store))
        #expect(done.state == .done)
        let file = try #require(await manager.store.file(for: [Self.film.historyID]))
        #expect(try Data(contentsOf: file) == Self.fileBytes)
        gate.open()
    }

    @Test func pausingEverythingHoldsUntilResumedEvenAcrossALaunch() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = StubServer.Gate()
        defer { gate.open() }
        let requests = Mutex(0)
        let server = StubServer("download-pauses-all") { _, request in
            // Only the files are counted: the list of their subtitles is
            // asked for beside each.
            guard request.url.path().hasSuffix("/stream") else { return .json(404, "{}") }
            let count = requests.withLock { $0 += 1; return $0 }
            return count == 1 ? .held(Self.fileBytes, gate: gate) : .bytes(200, Self.fileBytes)
        }
        let sources = StandInSources([Fixtures.a: server])
        sources.setOnline([copy(Fixtures.a, width: 640, height: 360)])
        let other = DownloadItem.film(MovieID(rawValue: "tmdb:45745"))
        let first = manager(sources, folder: folder)
        await first.start()
        let running = await first.download(Self.film, title: "Film", quality: .original)
        let queued = await first.download(other, title: "Other", quality: .original)
        while requests.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await wait(for: .downloading, in: first.store)?.state == .downloading)

        await first.pauseAll()
        #expect(await first.store.all.map(\.state) == [.paused, .paused])
        await first.runnerWake()
        #expect(await first.store.all.map(\.state) == [.paused, .paused])
        await first.shutDown()

        let second = manager(sources, folder: folder)
        await second.start()
        await second.runnerWake()
        #expect(await second.store.all.map(\.state) == [.paused, .paused])
        #expect(requests.withLock { $0 } == 1)

        await second.resumeAll()
        while await second.store.all.contains(where: { !$0.isDone }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let both = await second.store.all
        #expect(both.map(\.id) == [running.id, queued.id])
        // In their old order: the one that was downloading first.
        #expect(try #require(both[0].finishedAt) <= #require(both[1].finishedAt))
        #expect(requests.withLock { $0 } == 3)
    }

    @Test func resumingEverythingLeavesFailedDownloadsAlone() async {
        var failed = Download(item: Self.film, title: "Film", quality: .original)
        failed.state = .failed("No space.")
        var paused = Download(item: .film(MovieID(rawValue: "tmdb:45745")), title: "Other", quality: .original)
        paused.pause()
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        await store.add([failed, paused])
        let changed = await store.updateAll { if $0.state == .paused { $0.resume() } }
        #expect(changed == [paused.id])
        #expect(await store.all.map(\.state) == [.failed("No space."), .queued])
    }

    @Test func aPauseAndAResumeInQuickSuccessionStillFinish() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = StubServer("download-flickers") { _, _ in .bytes(200, Self.fileBytes, chunks: 4) }
        let sources = StandInSources([Fixtures.a: server])
        sources.setOnline([copy(Fixtures.a, width: 640, height: 360)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        let download = await manager.download(Self.film, title: "Film", quality: .original)
        for _ in 0 ..< 5 {
            await manager.pause(download.id)
            await manager.resume(download.id)
        }
        #expect(await wait(for: .done, in: manager.store)?.state == .done)
        #expect(await manager.store.all.count == 1)
    }

    @Test func removingDeletesTheFileAndRemovingAllEmptiesTheFolder() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = StubServer("download-removes") { _, _ in .bytes(200, Self.fileBytes) }
        let sources = StandInSources([Fixtures.a: server])
        sources.setOnline([copy(Fixtures.a, width: 640, height: 360)])
        let manager = manager(sources, folder: folder)
        await manager.start()
        let download = await manager.download(Self.film, title: "Film", quality: .original)
        _ = await wait(for: .done, in: manager.store)
        let file = try #require(await manager.store.file(for: [Self.film.historyID]))

        await manager.remove(download.id)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(await manager.store.all.isEmpty)

        await manager.download(Self.film, title: "Film", quality: .original)
        _ = await wait(for: .done, in: manager.store)
        await manager.removeAll()
        #expect(await manager.store.all.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Downloads").path)
        #expect(left.filter { $0 != "downloads.json" }.isEmpty)
    }

    @Test func aFinishedDownloadWhoseFileIsGoneIsNoLongerListed() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        let added = await store.add(Download(item: Self.film, title: "Film", quality: .original))
        await store.update(added.id) { $0.finished() }
        #expect(await store.file(for: [Self.film.historyID]) == nil)
        let again = DownloadStore(dataDirectory: folder)
        #expect(await again.all.isEmpty)
    }
}
