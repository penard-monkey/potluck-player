// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import Testing
import WatchHistory

/// A stand-in for iCloud: one shared set of entries that several stores sync
/// with, as several devices would.
private actor FakeCloud: WatchHistorySync {
    private(set) var entries: [MovieID: WatchEntry] = [:]
    private(set) var uploads = 0
    private var failing = false

    struct Unavailable: Error {}

    func setFailing(_ failing: Bool) { self.failing = failing }

    func fetchChanges() async throws -> [WatchEntry] {
        if failing { throw Unavailable() }
        return Array(entries.values)
    }

    func upload(_ entries: [WatchEntry]) async throws {
        if failing { throw Unavailable() }
        uploads += 1
        for entry in entries { self.entries[entry.id] = entry }
    }
}

/// A clock the test moves by hand.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { date } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { date += seconds }
    }
}

@Suite struct WatchHistoryTests {
    let bunny = MovieID.tmdb("10378")
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Conflicts

    @Test func theMostRecentUpdateWins() {
        let older = WatchEntry(id: bunny, position: 500, updatedAt: t0)
        let newer = WatchEntry(id: bunny, position: 120, updatedAt: t0 + 5)
        #expect(WatchEntry.winner(older, newer) == newer)
        #expect(WatchEntry.winner(newer, older) == newer)
    }

    @Test func updatesAtTheSameInstantAreSettledTheSameWayOnEveryDevice() {
        let played = WatchEntry(id: bunny, position: 0, isPlayed: true, updatedAt: t0)
        let halfway = WatchEntry(id: bunny, position: 300, updatedAt: t0)
        let further = WatchEntry(id: bunny, position: 400, updatedAt: t0)
        #expect(WatchEntry.winner(played, halfway) == played)
        #expect(WatchEntry.winner(halfway, played) == played)
        #expect(WatchEntry.winner(halfway, further) == further)
        #expect(WatchEntry.winner(further, halfway) == further)
    }

    @Test func mergingTakesTheNewerEntryAndKeepsTheLocalOneWhenItIsNewer() async {
        let store = WatchHistoryStore(file: nil, now: { t0 })
        await store.record(position: 100, duration: 600, for: bunny)

        let stale = WatchEntry(id: bunny, position: 50, duration: 600, updatedAt: t0 - 60)
        #expect(await store.merge([stale]).isEmpty)
        #expect(await store.entry(for: [bunny])?.position == 100)

        let fresh = WatchEntry(id: bunny, position: 400, duration: 600, updatedAt: t0 + 60)
        #expect(await store.merge([fresh]) == [fresh])
        #expect(await store.entry(for: [bunny]) == fresh)
    }

    @Test func twoDevicesEndUpWithTheSameHistoryWhicheverSyncsFirst() async throws {
        for iPadSyncsFirst in [true, false] {
            let cloud = FakeCloud()
            let clock = TestClock()
            let mac = WatchHistoryStore(file: nil, sync: cloud, now: { clock.now })
            let iPad = WatchHistoryStore(file: nil, sync: cloud, now: { clock.now })
            let steel = MovieID.tmdb("133701")

            // Both watch the same film while out of touch; the iPad last.
            await mac.record(position: 100, duration: 600, for: bunny)
            await mac.record(position: 30, duration: 700, for: steel)
            clock.advance(60)
            await iPad.record(position: 250, duration: 600, for: bunny)

            let order = iPadSyncsFirst ? [iPad, mac, iPad] : [mac, iPad, mac]
            for device in order { try await device.synchronize() }

            for device in [mac, iPad] {
                #expect(await device.entry(for: [bunny])?.position == 250)
                #expect(await device.entry(for: [steel])?.position == 30)
            }
            #expect(await cloud.entries[bunny]?.position == 250)
            #expect(await mac.entries == iPad.entries)
        }
    }

    @Test func aFailedUploadIsSentAtTheNextSync() async throws {
        let cloud = FakeCloud()
        let store = WatchHistoryStore(file: nil, sync: cloud, now: { t0 })
        await store.record(position: 100, duration: 600, for: bunny)

        await cloud.setFailing(true)
        await #expect(throws: FakeCloud.Unavailable.self) { try await store.synchronize() }
        #expect(await cloud.entries.isEmpty)

        await cloud.setFailing(false)
        try await store.synchronize()
        #expect(await cloud.entries[bunny]?.position == 100)

        // Nothing left to send.
        try await store.synchronize()
        #expect(await cloud.uploads == 1)
    }

    // MARK: Recording

    @Test func aFilmWatchedNearlyToTheEndCountsAsPlayed() async {
        let store = WatchHistoryStore(file: nil, now: { t0 })

        let partway = await store.record(position: 300, duration: 600, for: bunny)
        #expect(partway.position == 300)
        #expect(!partway.isPlayed)

        let nearEnd = await store.record(position: 560, duration: 600, for: bunny)
        #expect(nearEnd.isPlayed)
        #expect(nearEnd.position == 0)

        // Watching it again keeps it played and remembers the new position.
        let again = await store.record(position: 60, duration: 600, for: bunny)
        #expect(again.isPlayed)
        #expect(again.position == 60)

        let unplayed = await store.setPlayed(false, for: bunny)
        #expect(!unplayed.isPlayed)
        #expect(unplayed.position == 0)
    }

    @Test func historyIsFoundUnderAnyOfAFilmsIDs() async {
        let clock = TestClock()
        let store = WatchHistoryStore(file: nil, now: { clock.now })
        // Saved under the IMDb ID, before any server knew the TMDB ID.
        await store.record(position: 120, duration: 600, for: .imdb("tt1254207"))
        #expect(await store.entry(for: [.tmdb("10378"), .imdb("tt1254207")])?.position == 120)

        // Later saved under the TMDB ID too: the most recent is the answer.
        clock.advance(10)
        await store.record(position: 200, duration: 600, for: .tmdb("10378"))
        #expect(await store.entry(for: [.tmdb("10378"), .imdb("tt1254207")])?.position == 200)
        #expect(await store.entry(for: [.tmdb("9761")]) == nil)
    }

    @Test func historyAndWhatIsStillToSendSurviveARelaunch() async throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "history.json")
        let cloud = FakeCloud()

        let first = WatchHistoryStore(file: file, now: { t0 })
        await first.record(position: 321, duration: 600, for: bunny)

        let second = WatchHistoryStore(file: file, sync: cloud, now: { t0 })
        #expect(await second.entry(for: [bunny])?.position == 321)
        try await second.synchronize()
        #expect(await cloud.entries[bunny]?.position == 321)
    }

    @Test func listenersHearAboutChanges() async {
        let store = WatchHistoryStore(file: nil, now: { t0 })
        var updates = await store.updates().makeAsyncIterator()
        #expect(await updates.next() == [])
        await store.record(position: 10, duration: 600, for: bunny)
        #expect(await updates.next()?.first?.position == 10)
    }
}
