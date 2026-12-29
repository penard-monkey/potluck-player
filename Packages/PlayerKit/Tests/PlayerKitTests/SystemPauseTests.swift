// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if !os(tvOS) && DEBUG && canImport(Libmpv)
import Foundation
@testable import PlayerKit
import Testing

/// Notes a player's events as they come.
@MainActor final class EventListener {
    private(set) var events: [PlayerEvent] = []
    private var task: Task<Void, Never>?

    init(_ player: any Player) {
        let stream = player.events
        task = Task { [weak self] in
            for await event in stream { self?.events.append(event) }
        }
    }

    func waits(seconds: Double, for match: (PlayerEvent) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if events.contains(where: match) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    func forget() { events = [] }

    static func isPosition(_ event: PlayerEvent) -> Bool {
        if case .position = event { true } else { false }
    }
}

// Inside EngineTrackTests, so that the two never run side by side: the
// rehearsal stops every engine's clock in the process.
extension EngineTrackTests {
    /// The system stops an engine without asking it (headphones unplugged, a
    /// call): the engine must say so, or the app goes on showing "playing"
    /// over a picture that stands still. And what the app asks for itself, a
    /// seek or the end of a stream must not be taken for it.
    ///
    /// Left out with the dev servers' tests, which play at the same time.
    @MainActor
    @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["POTLUCK_DEV_SERVERS"] != "1"))
    struct SystemPauseTests {
        private let file = Bundle.module.url(forResource: "Resources/languages-and-chapters", withExtension: "mkv")!

        @Test func mpvSaysTheSystemStoppedItAndPlaysOnWhenAsked() async throws {
            try await stopsAndPlaysOn(missingStarts: false)
        }

        /// A clock whose start was never heard of still counts when it stops.
        @Test func mpvSaysSoWhenItNeverHeardItsClockStart() async throws {
            try await stopsAndPlaysOn(missingStarts: true)
        }

        private func stopsAndPlaysOn(missingStarts: Bool) async throws {
            SystemPauseRehearsal.shared.prepare()
            _ = SystemPauseRehearsal.shared.whatWasTold()
            let player = try #require(PlayerEngine.mpv.makePlayer() as? MPVPlayer)
            player.missesStarts = missingStarts
            defer { player.stop() }
            let listener = EventListener(player)
            player.play(file, from: .zero)
            #expect(await listener.waits(seconds: 10, for: EventListener.isPosition))
            try await Task.sleep(for: .milliseconds(300))

            #expect(SystemPauseRehearsal.shared.stopClocks() == 1)
            let saidSo = await listener.waits(seconds: 6) { $0 == .paused }
            let told = SystemPauseRehearsal.shared.whatWasTold()
            print("Told of the clocks: \(told)")
            #expect(saidSo, "mpv never said it was stopped; told of: \(told)")
            let stoppedAt = player.position
            try await Task.sleep(for: .milliseconds(500))
            #expect(player.position == stoppedAt)

            listener.forget()
            player.resume()
            #expect(await listener.waits(seconds: 10) { $0 == .ended }, "mpv did not play on")
            #expect(!listener.events.contains(.paused))
        }

        @Test func mpvDoesNotTakeTheAppsOwnPauseOrASeekForIt() async throws {
            SystemPauseRehearsal.shared.prepare()
            let player = try #require(PlayerEngine.mpv.makePlayer())
            defer { player.stop() }
            let listener = EventListener(player)
            player.play(file, from: .zero)
            #expect(await listener.waits(seconds: 10, for: EventListener.isPosition))
            await player.seek(to: .seconds(2))
            try await Task.sleep(for: .milliseconds(200))
            player.pause()
            try await Task.sleep(for: .milliseconds(1200))
            player.resume()
            await player.seek(to: .zero)
            #expect(await listener.waits(seconds: 10) { $0 == .ended })
            #expect(!listener.events.contains(.paused))
        }
    }
}

/// Whose clock a stop is, when the system tells of every engine's.
@Suite struct ClockOwnerTests {
    private final class Clock { var runs = true }

    private func heeds(_ owner: ClockOwner, _ clock: Clock) -> Bool {
        owner.heeds(clock) { ($0 as? Clock)?.runs == true }
    }

    @Test func aStopCountsWhenNoStartWasHeard() {
        #expect(heeds(ClockOwner(others: []), Clock()))
    }

    @Test func theClockOfTheEntryBeforeNeverCounts() {
        let before = Clock(), own = Clock()
        var owner = ClockOwner(others: [WeakClock(clock: before)])
        #expect(!heeds(owner, before), "before this player's own has started")
        owner.started(before)
        #expect(!heeds(owner, before), "another's start makes it no one else's")
        owner.started(own)
        #expect(!heeds(owner, before))
        #expect(heeds(owner, own))
        own.runs = false
        #expect(!heeds(owner, before))
    }

    @Test func anotherClockCountsOnlyWhileItsOwnStandsStill() {
        let own = Clock(), next = Clock()
        var owner = ClockOwner(others: [])
        owner.started(own)
        #expect(!heeds(owner, next))
        // The output changed, and the start of the new clock was not heard.
        own.runs = false
        #expect(heeds(owner, next))
    }
}
#endif
