// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Downloads
import Foundation
import HealthChecks
import Merging
import Remotes
import Testing

/// A remote reconnecting within its grace window still plays and downloads,
/// but playback never carries on to it after a copy fails.
@Suite(.timeLimit(.minutes(1))) struct OfflineGraceSourcesTests {
    /// Two remotes holding the same film, with answers the test sets.
    private final class Setup: @unchecked Sendable {
        let lock = NSLock()
        var answers: [RemoteID: ProbeResult] = [:]
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        let directory = Fixtures.temporaryDirectory()
        let store: RemoteStore
        var health: HealthMonitor!
        var library: MergedLibrary!
        var a: RemoteID!
        var b: RemoteID!

        init() {
            let credentials = InMemoryCredentialStore()
            for server in ["a", "b"] {
                credentials.save(Credential(
                    remote: Remote(
                        address: RemoteAddress(host: "127.0.0.1", port: 9),
                        serverID: "server-\(server)", serverName: server, userID: "user", username: "viewer", deviceID: "tests"
                    ),
                    token: "token"
                ))
            }
            store = RemoteStore(credentials: credentials, identity: ClientIdentity(deviceName: "tests"))
        }

        func set(_ id: RemoteID, _ result: ProbeResult) { lock.withLock { answers[id] = result } }
        func answer(_ id: RemoteID) -> ProbeResult { lock.withLock { answers[id] ?? .noAnswer } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
        var now: Date { lock.withLock { date } }

        func start() async throws {
            let ids = await store.remotes.map(\.id).sorted()
            a = ids[0]
            b = ids[1]
            let store = store
            health = HealthMonitor(
                remoteAddresses: { Dictionary(uniqueKeysWithValues: await store.remotes.map { ($0.id, $0.addresses) }) },
                probe: { id, _ in self.answer(id) },
                now: { self.now }
            )
            let cache = CatalogCache(directory: directory)
            try await cache.save(Fixtures.catalog(a, [Fixtures.copy(a, "a1", "Big Buck Bunny", tmdb: "10378")]))
            try await cache.save(Fixtures.catalog(b, [Fixtures.copy(b, "b1", "Big Buck Bunny", tmdb: "10378")]))
            library = MergedLibrary(store: store, health: health, cache: cache)
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    /// a answered fast and has just stopped; b answers, slower.
    private func aReconnecting() async throws -> Setup {
        let setup = Setup()
        try await setup.start()
        setup.set(setup.a, .answered(in: .milliseconds(10)))
        setup.set(setup.b, .answered(in: .milliseconds(80)))
        await setup.health.checkAll()
        setup.set(setup.a, .noAnswer)
        setup.advance(2)
        await setup.health.checkAll()
        guard case .reconnecting = await setup.health.health(of: setup.a) else {
            Issue.record("expected a to be reconnecting")
            return setup
        }
        return setup
    }

    @Test func aTitleOnlyOnAReconnectingRemoteStaysPlayable() async throws {
        let setup = try await aReconnecting()
        setup.set(setup.b, .noAnswer)
        setup.advance(2)
        await setup.health.checkAll()
        // b had answered too, so both are reconnecting: nothing greys out.
        let entry = try #require(await setup.library.entries().first)
        #expect(entry.isPlayable)
        #expect(entry.nearestCopy?.remoteID == setup.a)
    }

    @Test func anOnlineRemoteComesBeforeAReconnectingOne() async throws {
        let setup = try await aReconnecting()
        let entry = try #require(await setup.library.entries().first)
        #expect(entry.nearestCopy?.remoteID == setup.b)
        #expect(entry.copies.map(\.copy.remoteID) == [setup.b, setup.a])
    }

    @Test func aReconnectingRemoteIsStillADownloadSource() async throws {
        let setup = try await aReconnecting()
        let sources = LibrarySources(library: setup.library, store: setup.store, health: setup.health)
        let id = try #require(await setup.library.entries().first).id

        #expect(await sources.copies(of: .film(id)).map(\.id.remoteID) == [setup.b, setup.a])
        setup.set(setup.b, .noAnswer)
        await setup.health.checkAll()
        #expect(await sources.copies(of: .film(id)).map(\.id.remoteID) == [setup.a, setup.b])

        // Past the window, neither is a source.
        setup.advance(60)
        await setup.health.checkAll()
        #expect(await sources.copies(of: .film(id)).isEmpty)
    }

    @Test func playbackDoesNotCarryOnToAReconnectingRemote() async throws {
        let setup = try await aReconnecting()
        let id = try #require(await setup.library.entries().first).id
        let b1 = CopyID(remoteID: setup.b, itemID: "b1")

        // b's copy failed; a is reconnecting: nothing to carry on to yet.
        #expect(await setup.library.nextCopy(for: id, afterFailureOf: [b1]) == nil)

        // a answers again: playback carries on from it.
        setup.set(setup.a, .answered(in: .milliseconds(10)))
        #expect(await setup.library.nextCopy(for: id, afterFailureOf: [b1])?.remoteID == setup.a)
    }
}
