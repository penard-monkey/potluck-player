// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import HealthChecks
import Remotes
import Testing

/// Answers checks the way the test says, in place of real servers.
private final class FakeRemotes: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [RemoteID: ProbeResult] = [:]
    private var date = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { date } }
    var ids: [RemoteID] { lock.withLock { results.keys.sorted() } }

    func set(_ id: RemoteID, _ result: ProbeResult?) {
        lock.withLock { results[id] = result }
    }

    func result(for id: RemoteID) -> ProbeResult {
        lock.withLock { results[id] ?? .noAnswer }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { date += seconds }
    }

    func monitor(lastSeenFile: URL? = nil, settings: HealthMonitor.Settings = .init()) -> HealthMonitor {
        HealthMonitor(
            settings: settings,
            lastSeenFile: lastSeenFile,
            remoteIDs: { self.ids },
            probe: { self.result(for: $0) },
            now: { self.now }
        )
    }
}

@Suite(.timeLimit(.minutes(1))) struct HealthMonitorTests {
    typealias F = Fixtures

    @Test func aRemoteGoesOfflineAndComesBack() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        #expect(await monitor.health(of: F.a) == .unknown)

        remotes.set(F.a, .answered(in: .milliseconds(20)))
        await monitor.checkAll()
        #expect(await monitor.health(of: F.a) == .online(responseTime: .milliseconds(20)))
        let seen = remotes.now

        remotes.advance(30)
        remotes.set(F.a, .noAnswer)
        await monitor.checkAll()
        #expect(await monitor.health(of: F.a) == .reconnecting(since: remotes.now, lastResponseTime: .milliseconds(20)))
        remotes.advance(45)
        await monitor.checkAll()
        #expect(await monitor.health(of: F.a) == .offline(lastSeen: seen))

        remotes.advance(30)
        remotes.set(F.a, .answered(in: .milliseconds(25)))
        await monitor.checkAll()
        #expect(await monitor.health(of: F.a) == .online(responseTime: .milliseconds(25)))
    }

    @Test func aRemoteNeverSeenIsOfflineWithNoLastSeen() async {
        let remotes = FakeRemotes()
        remotes.set(F.a, .noAnswer)
        let monitor = remotes.monitor()
        await monitor.checkAll()
        #expect(await monitor.health(of: F.a) == .offline(lastSeen: nil))
    }

    @Test func aRefusedTokenMeansNeedsSignInUntilItIsAcceptedAgain() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        remotes.set(F.a, .refusedToken)
        await monitor.checkAll()
        #expect(await monitor.health(of: F.a) == .needsSignIn)

        remotes.set(F.a, .answered(in: .milliseconds(10)))
        await monitor.checkAll()
        #expect(await monitor.health(of: F.a).isOnline)
    }

    @Test func theResponseTimeIsTheMiddleOfTheLastFewChecks() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        for milliseconds in [20, 22, 900, 21, 19] {
            remotes.set(F.a, .answered(in: .milliseconds(milliseconds)))
            await monitor.checkAll()
        }
        // One slow answer among five does not move it.
        #expect(await monitor.health(of: F.a).responseTime == .milliseconds(21))
    }

    @Test func remotesAreCheckedSeparately() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        remotes.set(F.a, .answered(in: .milliseconds(20)))
        remotes.set(F.b, .noAnswer)
        remotes.set(F.c, .refusedToken)
        let snapshot = await monitor.checkAll()
        #expect(snapshot[F.a]?.isOnline == true)
        #expect(snapshot[F.b] == .offline(lastSeen: nil))
        #expect(snapshot[F.c] == .needsSignIn)
    }

    @Test func changesOfStateAreAnnouncedAndMovingResponseTimesAreNot() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        var updates = await monitor.updates().makeAsyncIterator()
        #expect(await updates.next() == [:])

        remotes.set(F.a, .answered(in: .milliseconds(20)))
        await monitor.checkAll()
        #expect(await updates.next()?[F.a]?.isOnline == true)

        // Still online, a little slower: nothing is announced, so the next
        // announcement is the one about reconnecting.
        remotes.set(F.a, .answered(in: .milliseconds(35)))
        await monitor.checkAll()
        remotes.set(F.a, .noAnswer)
        await monitor.checkAll()
        guard case .reconnecting = await updates.next()?[F.a] else {
            Issue.record("expected the reconnecting state to be announced next")
            return
        }
        // Still reconnecting a few checks later: nothing more is announced
        // until it goes offline.
        for _ in 0 ..< 5 {
            remotes.advance(2)
            await monitor.checkAll()
        }
        remotes.advance(40)
        await monitor.checkAll()
        guard case .offline = await updates.next()?[F.a] else {
            Issue.record("expected the offline state to be announced next")
            return
        }
    }

    @Test func aRemovedRemoteIsForgotten() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        remotes.set(F.a, .answered(in: .milliseconds(20)))
        remotes.set(F.b, .answered(in: .milliseconds(20)))
        await monitor.checkAll()
        remotes.set(F.b, nil)
        let snapshot = await monitor.checkAll()
        #expect(Set(snapshot.keys) == [F.a])
    }

    @Test func lastSeenSurvivesARelaunch() async {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "last-seen.json")
        let remotes = FakeRemotes()

        let first = remotes.monitor(lastSeenFile: file)
        remotes.set(F.a, .answered(in: .milliseconds(20)))
        await first.checkAll()
        let seen = remotes.now

        // Next launch: the remote is asleep.
        remotes.advance(3600)
        remotes.set(F.a, .noAnswer)
        let second = remotes.monitor(lastSeenFile: file)
        await second.checkAll()
        #expect(await second.health(of: F.a) == .offline(lastSeen: seen))
    }
}

/// A remote that stops answering is reconnecting for a grace window before it
/// counts as offline.
@Suite(.timeLimit(.minutes(1))) struct OfflineGraceTests {
    typealias F = Fixtures

    /// Checks `id` once and returns what the monitor says after it. Tests read
    /// the state after every check rather than the announcements, which keep
    /// only the newest snapshot and would hide a short step.
    private func check(_ monitor: HealthMonitor, _ id: RemoteID) async -> RemoteHealth {
        await monitor.checkAll()
        return await monitor.health(of: id)
    }

    @Test func aBlipThenBackIsNeverOffline() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        remotes.set(F.a, .answered(in: .milliseconds(20)))
        #expect(await check(monitor, F.a) == .online(responseTime: .milliseconds(20)))

        // Ten seconds of nothing, checked every two.
        remotes.set(F.a, .noAnswer)
        let since = remotes.now
        for _ in 0 ..< 5 {
            let health = await check(monitor, F.a)
            #expect(health == .reconnecting(since: since, lastResponseTime: .milliseconds(20)))
            #expect(health.isAvailable && !health.isOnline)
            remotes.advance(2)
        }
        remotes.set(F.a, .answered(in: .milliseconds(30)))
        #expect(await check(monitor, F.a) == .online(responseTime: .milliseconds(30)))
    }

    @Test func downForLongerThanTheWindowGoesOfflineOnce() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        remotes.set(F.a, .answered(in: .milliseconds(20)))
        _ = await check(monitor, F.a)
        let seen = remotes.now

        // Seventy seconds, checked every two: the states after each check,
        // with repeats of the same state folded together.
        remotes.set(F.a, .noAnswer)
        var steps: [RemoteHealth] = []
        for _ in 0 ... 35 {
            remotes.advance(2)
            let health = await check(monitor, F.a)
            if steps.last.map({ !$0.isSameState(as: health) }) ?? true { steps.append(health) }
        }
        #expect(steps.count == 2)
        if case .reconnecting = steps.first { } else { Issue.record("expected reconnecting first, got \(String(describing: steps.first))") }
        #expect(steps.last == .offline(lastSeen: seen))
    }

    @Test func theWindowIsASetting() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor(settings: .init(offlineAfter: .seconds(10)))
        remotes.set(F.a, .answered(in: .milliseconds(20)))
        await monitor.checkAll()
        remotes.set(F.a, .noAnswer)
        await monitor.checkAll()
        remotes.advance(9)
        await monitor.checkAll()
        #expect(await monitor.health(of: F.a).isAvailable)
        remotes.advance(1)
        await monitor.checkAll()
        guard case .offline = await monitor.health(of: F.a) else {
            Issue.record("expected offline after ten seconds")
            return
        }
    }

    @Test func aRemoteNotSeenSinceLaunchHasNoWindow() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        remotes.set(F.a, .noAnswer)
        await monitor.checkAll()
        #expect(await monitor.health(of: F.a) == .offline(lastSeen: nil))
    }

    @Test func aRemoteThatNeedsSignInHasNoWindow() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        remotes.set(F.a, .refusedToken)
        await monitor.checkAll()
        remotes.set(F.a, .noAnswer)
        await monitor.checkAll()
        guard case .offline = await monitor.health(of: F.a) else {
            Issue.record("expected offline at once")
            return
        }
    }

    @Test func aRefusedTokenEndsTheWindow() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        remotes.set(F.a, .answered(in: .milliseconds(20)))
        await monitor.checkAll()
        remotes.set(F.a, .noAnswer)
        await monitor.checkAll()
        remotes.set(F.a, .refusedToken)
        await monitor.checkAll()
        #expect(await monitor.health(of: F.a) == .needsSignIn)
    }

    @Test func recheckingAddressesStartsTheWindowToo() async {
        let remotes = FakeRemotes()
        let monitor = remotes.monitor()
        remotes.set(F.a, .answered(in: .milliseconds(20)))
        await monitor.checkAll()
        remotes.set(F.a, .noAnswer)
        await monitor.recheckAddresses()
        #expect(await monitor.health(of: F.a).isAvailable)
    }
}
