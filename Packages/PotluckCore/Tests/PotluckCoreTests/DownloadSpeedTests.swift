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

/// A clock the test moves by hand.
final class ManualClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)
    var now: ContinuousClock.Instant { instant.withLock { $0 } }
    func advance(by duration: Duration) { instant.withLock { $0 += duration } }
}

@Suite struct DownloadSpeedTests {
    private static let film = DownloadItem.film(MovieID(rawValue: "tmdb:10378"))
    private let start = ContinuousClock.now

    private func at(_ seconds: Double) -> ContinuousClock.Instant {
        start + .milliseconds(Int(seconds * 1000))
    }

    // MARK: The meter

    @Test func theSpeedIsOverTheLastFewSecondsNotSinceTheStart() throws {
        var meter = TransferMeter(startedAt: start)
        // Too soon to say.
        meter.add(500, at: at(0.5))
        #expect(meter.bytesPerSecond(at: at(0.5)) == nil)
        // 1000 bytes a second for 20 seconds.
        for second in 1 ... 20 { meter.add(1000, at: at(Double(second))) }
        let fast = try #require(meter.bytesPerSecond(at: at(20)))
        #expect(abs(fast - 1000) < 1)
        // Then 100 a second: within one window it reads 100, while the
        // average since the start is still far above.
        for second in 21 ... 30 { meter.add(100, at: at(Double(second))) }
        let slow = try #require(meter.bytesPerSecond(at: at(30)))
        #expect(abs(slow - 100) < 1)
        #expect(meter.average(at: at(30)) > 600)
        #expect(meter.received == 500 + 20 * 1000 + 10 * 100)
    }

    @Test func inTheFirstSecondsTheSpeedIsOverTheTimeSoFar() throws {
        var meter = TransferMeter(startedAt: start)
        meter.add(3000, at: at(1))
        meter.add(3000, at: at(2))
        // 6000 bytes in 2 seconds, not spread over the whole window.
        let rate = try #require(meter.bytesPerSecond(at: at(2)))
        #expect(abs(rate - 3000) < 1)
    }

    @Test func aStallShowsAfterFifteenQuietSeconds() {
        var meter = TransferMeter(startedAt: start)
        meter.add(10000, at: at(1))
        #expect(!meter.isStalled(at: at(15)))
        #expect(meter.speed(at: at(15)).stalledFor == nil)
        // Nothing for 15 seconds: stalled, and the speed has fallen to 0.
        let speed = meter.speed(at: at(16))
        #expect(speed.isStalled)
        #expect(speed.stalledFor == .seconds(15))
        #expect(speed.bytesPerSecond == 0)
        // Bytes again: no longer stalled.
        meter.add(10, at: at(17))
        #expect(!meter.isStalled(at: at(17)))
        // An attempt that never received anything counts from its start.
        let silent = TransferMeter(startedAt: start)
        #expect(!silent.isStalled(at: at(14)))
        #expect(silent.isStalled(at: at(15)))
    }

    @Test func timeLeftIsWhatRemainsOverTheSpeed() {
        var download = Download(item: Self.film, title: "Film", quality: .original)
        download.expectedBytes = 10000
        download.bytesWritten = 4000
        #expect(DownloadSpeed(bytesPerSecond: 1000).secondsLeft(for: download) == 6)
        // Not while stalled, nor too soon, nor with no size.
        #expect(DownloadSpeed(bytesPerSecond: 0, stalledFor: .seconds(20)).secondsLeft(for: download) == nil)
        #expect(DownloadSpeed(bytesPerSecond: nil).secondsLeft(for: download) == nil)
        download.expectedBytes = nil
        #expect(DownloadSpeed(bytesPerSecond: 1000).secondsLeft(for: download) == nil)
        // The total adds the speeds that are known.
        #expect(DownloadSpeed.total([DownloadSpeed(bytesPerSecond: 1000), DownloadSpeed(bytesPerSecond: nil), DownloadSpeed(bytesPerSecond: 500)]) == 1500)
        #expect(DownloadSpeed.total([DownloadSpeed(bytesPerSecond: nil)]) == nil)
    }

    // MARK: Downloads under way

    private func manager(_ sources: StandInSources, folder: URL, clock: ManualClock) -> DownloadManager {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return DownloadManager(
            store: DownloadStore(dataDirectory: folder), sources: sources, configuration: configuration,
            retryDelay: .milliseconds(20), maxRetryDelay: .milliseconds(80), recheckInterval: .seconds(3600),
            clock: { clock.now }
        )
    }

    /// Waits until the download's meter has received `bytes`.
    private func waitForMeter(_ manager: DownloadManager, _ id: UUID, toReach bytes: Int64) async throws -> TransferMeter {
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            if let meter = await manager.meter(of: id), meter.received >= bytes { return meter }
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(await manager.meter(of: id))
    }

    @Test func segmentsOnTheirWayCountBeforeTheyAreWhole() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Every segment sends half of itself, then nothing more. Large
        // enough for the session to report the bytes written.
        let gate = StubServer.Gate()
        defer { gate.open() }
        let segment: @Sendable (Int) -> Data = { index in Data(repeating: UInt8(index), count: 60000 + index) }
        let hls = HLSStub("speed-segments") { index, _ in .held(segment(index), gate: gate) }
        let sources = StandInSources([Fixtures.a: hls.server])
        sources.setOnline([DownloadCopy(
            id: CopyID(remoteID: Fixtures.a, itemID: "item-a"), mediaSourceID: "source-a",
            video: VideoInfo(width: 1920, height: 1080), sizeInBytes: 200_000_000, container: "mkv", runtime: 68.5
        )])
        let clock = ManualClock()
        let manager = manager(sources, folder: folder, clock: clock)
        await manager.start()
        let added = await manager.download(Self.film, title: "Film", quality: .p720)

        // One segment on its way (the window), half of it in.
        let halves = (0 ..< 1).reduce(Int64(0)) { $0 + Int64(segment($1).count / 2) }
        let meter = try await waitForMeter(manager, added.id, toReach: halves)
        #expect(meter.received == halves, "received \(meter.received) of \(halves)")
        #expect(await manager.store.download(added.id)?.segmentsDone == 0)

        clock.advance(by: .seconds(2))
        let speed = try #require(await manager.speeds()[added.id])
        #expect(speed.bytesPerSecond == Double(halves) / 2)
        #expect(!speed.isStalled)

        // Nothing more for 15 seconds: stalled, though it is still downloading.
        clock.advance(by: .seconds(15))
        let stalled = try #require(await manager.speeds()[added.id])
        #expect(stalled.isStalled)
        #expect(await manager.store.download(added.id)?.state == .downloading)
        // Live only: nothing of it is in the saved list.
        let saved = try String(contentsOf: folder.appending(path: "Downloads/downloads.json"), encoding: .utf8)
        #expect(!saved.contains("stalled") && !saved.contains("bytesPerSecond"))
        await manager.shutDown()
    }

    @Test func anOriginalCountsItsBytesAsTheyArrive() async throws {
        let folder = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = Data((0 ..< 100_000).map { UInt8($0 % 251) })
        let gate = StubServer.Gate()
        defer { gate.open() }
        let server = StubServer("speed-original") { _, _ in .held(bytes, gate: gate) }
        let sources = StandInSources([Fixtures.a: server])
        sources.setOnline([DownloadCopy(
            id: CopyID(remoteID: Fixtures.a, itemID: "item-a"), mediaSourceID: "source-a",
            video: VideoInfo(width: 640, height: 360), sizeInBytes: Int64(bytes.count), container: "mkv", runtime: 600
        )])
        let clock = ManualClock()
        let manager = manager(sources, folder: folder, clock: clock)
        await manager.start()
        let added = await manager.download(Self.film, title: "Film", quality: .original)

        let half = Int64(bytes.count / 2)
        let meter = try await waitForMeter(manager, added.id, toReach: half)
        #expect(meter.received == half)
        clock.advance(by: .seconds(4))
        let speed = try #require(await manager.speeds()[added.id])
        #expect(speed.bytesPerSecond == Double(half) / 4)
        let download = try #require(await manager.store.download(added.id))
        #expect(speed.secondsLeft(for: download) == 4)

        // Once done, it is no longer under way and has no speed.
        gate.open()
        while await manager.store.download(added.id)?.state != .done {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await manager.speeds().isEmpty)
    }
}
