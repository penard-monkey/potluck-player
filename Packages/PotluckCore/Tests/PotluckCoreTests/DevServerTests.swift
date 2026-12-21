// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import AVFoundation
import CatalogCache
import Downloads
import Foundation
import HealthChecks
import JellyfinAPI
import Merging
import Remotes
import Synchronization
import Testing
import WatchHistory

/// The dev servers of dev/README.md, for the tests below.
///
/// These tests only run when asked for, with `POTLUCK_DEV_SERVERS=1`, because
/// they need Docker and take server a offline for a while, which every
/// worktree on the machine notices.
enum DevServers {
    static let environment = ProcessInfo.processInfo.environment
    static let isRequested = environment["POTLUCK_DEV_SERVERS"] == "1"

    static let host = "127.0.0.1"
    static let portA = Int(environment["POTLUCK_DEV_PORT_A"] ?? "") ?? 8196
    static let portB = Int(environment["POTLUCK_DEV_PORT_B"] ?? "") ?? 8296
    // Throwaway accounts that exist only on the local dev servers.
    static let admin = environment["POTLUCK_DEV_ADMIN"] ?? "admin"
    static let viewer = environment["POTLUCK_DEV_VIEWER"] ?? "viewer"
    static let password = environment["POTLUCK_DEV_PASSWORD"] ?? "potluck-dev"

    /// Runs `dev/servers` with the given arguments and waits for it.
    static func run(_ arguments: String...) throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "dev/servers")
        let process = Process()
        process.executableURL = script
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw Failure(message: "dev/servers \(arguments.joined(separator: " ")) failed")
        }
    }

    struct Failure: Error {
        let message: String
    }
}

/// The core wired together as the app wires it, signed in to both servers.
private struct Core {
    let store = RemoteStore(
        credentials: InMemoryCredentialStore(),
        identity: ClientIdentity(name: "Potluck Player Tests", deviceName: "tests")
    )
    let directory = Fixtures.temporaryDirectory()
    let health: HealthMonitor
    let cache: CatalogCache
    let refresher: CatalogRefresher
    let library: MergedLibrary
    let a: Remote
    let b: Remote

    /// The grace window before a server counts as offline, short for tests.
    static let offlineAfter: Duration = .seconds(6)

    init() async throws {
        health = HealthMonitor(
            store: store, settings: .init(interval: .seconds(1), timeout: .seconds(2), offlineAfter: Self.offlineAfter)
        )
        cache = CatalogCache(directory: directory)
        refresher = CatalogRefresher(store: store, health: health, cache: cache)
        library = MergedLibrary(store: store, health: health, cache: cache)
        a = try await store.signIn(
            host: DevServers.host, port: DevServers.portA, username: DevServers.viewer, password: DevServers.password
        )
        b = try await store.signIn(
            host: DevServers.host, port: DevServers.portB, username: DevServers.viewer, password: DevServers.password
        )
    }

    /// Checks health and fetches both catalogs once.
    func load() async {
        await health.checkAll()
        await refresher.refreshAll()
    }

    func cleanUp() async {
        await health.stop()
        await refresher.stop()
        for remote in await store.remotes { try? await store.signOut(remote.id) }
        try? FileManager.default.removeItem(at: directory)
    }

    /// The films dev/README.md lists. Other lanes add films of their own to
    /// the shared servers, so tests look for these and ignore the rest.
    static let films: Set = ["Big Buck Bunny", "Elephants Dream", "Potluck Test Pattern", "Tears of Steel"]

    func titles(of remote: Remote) async -> Set<String> {
        Set(await cache.catalog(for: remote.id)?.movies.map(\.title) ?? [])
    }

    func entry(_ title: String) async throws -> LibraryEntry {
        try #require(await library.entries().first { $0.movie.title == title })
    }

    /// Checks again each second until `remote` is in the wanted state.
    func waitUntil(_ remote: Remote, within seconds: Int = 90, is wanted: (RemoteHealth) -> Bool) async -> RemoteHealth {
        for _ in 0 ..< seconds {
            let state = await health.checkAll()[remote.id] ?? .unknown
            if wanted(state) { return state }
            try? await Task.sleep(for: .seconds(1))
        }
        return await health.health(of: remote.id)
    }
}

@Suite(.serialized, .enabled(if: DevServers.isRequested))
struct DevServerTests {
    // MARK: Signing in

    @Test func signingInSavesALoginAndSigningOutRevokesIt() async throws {
        let credentials = InMemoryCredentialStore()
        let store = RemoteStore(credentials: credentials, identity: ClientIdentity(name: "Potluck Player Tests", deviceName: "tests"))

        let remote = try await store.signIn(
            host: DevServers.host, port: DevServers.portA, username: DevServers.viewer, password: DevServers.password
        )
        #expect(remote.username == DevServers.viewer)
        #expect(remote.id == RemoteID(serverID: remote.serverID, userID: remote.userID))
        #expect(await store.remotes == [remote])
        let saved = try #require(credentials.all().first)
        #expect(saved.remote == remote)
        #expect(!saved.token.isEmpty)

        // The saved token is accepted.
        let connection = try await store.connection(for: remote.id)
        try await connection.checkToken(timeout: .seconds(5))

        // Signing in again is the same remote, not a second one.
        try await store.signIn(
            host: DevServers.host, port: DevServers.portA, username: DevServers.viewer, password: DevServers.password
        )
        #expect(await store.remotes.count == 1)

        // The server says which Jellyfin it runs.
        let version = try #require(try await store.jellyfinVersion(of: remote.id))
        #expect(version.split(separator: ".").count >= 3)

        try await store.signOut(remote.id)
        #expect(await store.remotes.isEmpty)
        #expect(credentials.all().isEmpty)
        // The server no longer accepts the token.
        await #expect(throws: RemoteError.unauthorized) { try await connection.checkToken(timeout: .seconds(5)) }
    }

    @Test func aWrongPasswordOrADeadAddressIsReported() async throws {
        let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: ClientIdentity(deviceName: "tests"))
        await #expect(throws: RemoteError.unauthorized) {
            try await store.signIn(host: DevServers.host, port: DevServers.portA, username: DevServers.viewer, password: "wrong")
        }
        do {
            // Nothing listens on port 9: the connection is refused.
            try await store.signIn(host: DevServers.host, port: 9, username: DevServers.viewer, password: DevServers.password, timeout: .seconds(3))
            Issue.record("signing in to a dead address should fail")
        } catch let error as RemoteError {
            guard case .unreachable = error else {
                Issue.record("expected unreachable, got \(error)")
                return
            }
        }
        #expect(await store.remotes.isEmpty)
    }

    @Test func aProfileCanHoldSeveralAccountsAndServers() async throws {
        let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: ClientIdentity(deviceName: "tests"))
        for (port, name) in [(DevServers.portA, DevServers.viewer), (DevServers.portA, DevServers.admin), (DevServers.portB, DevServers.viewer)] {
            try await store.signIn(host: DevServers.host, port: port, username: name, password: DevServers.password)
        }
        let remotes = await store.remotes
        #expect(remotes.count == 3)
        #expect(Set(remotes.map(\.serverID)).count == 2)
        for remote in remotes { try await store.signOut(remote.id) }
    }

    // MARK: Quick Connect and schemes

    @Test func quickConnectSignsInOnceTheCodeIsApproved() async throws {
        let identity = ClientIdentity(name: "Potluck Player Tests", deviceName: "tests")
        let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: identity)
        let address = RemoteAddress(host: DevServers.host, port: DevServers.portA)
        #expect(try await RemoteConnection.quickConnectEnabled(at: address, identity: identity))
        let request = try await store.startQuickConnect(at: address)
        #expect(!request.code.isEmpty)

        // The viewer approves the code from "another device": a sign-in of
        // its own, as Jellyfin's web interface would be.
        let approver = RemoteStore(credentials: InMemoryCredentialStore(), identity: ClientIdentity(deviceName: "approver"))
        let viewer = try await approver.signIn(
            host: DevServers.host, port: DevServers.portA, username: DevServers.viewer, password: DevServers.password
        )
        let waiting = Task { try await store.finishQuickConnect(request, interval: .milliseconds(500)) }
        try await approver.connection(for: viewer.id).approveQuickConnect(code: request.code)
        let remote = try await waiting.value

        #expect(remote.id == viewer.id)
        #expect(remote.username == DevServers.viewer)
        try await store.connection(for: remote.id).checkToken(timeout: .seconds(5))
        try await store.signOut(remote.id)
        try await approver.signOut(viewer.id)
    }

    @Test func httpsToTheDevServersPlainPortSaysToUseHTTP() async throws {
        let address = RemoteAddress(scheme: .https, host: DevServers.host, port: DevServers.portA)
        await #expect(throws: RemoteError.wrongScheme(expected: .http)) {
            try await RemoteConnection.serverInfo(at: address, identity: ClientIdentity(deviceName: "tests"), timeout: .seconds(5))
        }
    }

    // MARK: Several addresses

    /// This Mac's own name on the local network, read at run time: it is the
    /// person's, and never goes in the repository.
    private static var localName: String? {
        let name = ProcessInfo.processInfo.hostName.lowercased()
        if name.hasSuffix(".local") { return name }
        guard let short = name.split(separator: ".").first, !short.isEmpty, short != "localhost" else { return nil }
        return "\(short).local"
    }

    @Test func signingInAtAnotherAddressAddsItToTheSameRemote() async throws {
        let credentials = InMemoryCredentialStore()
        let store = RemoteStore(credentials: credentials, identity: ClientIdentity(name: "Potluck Player Tests", deviceName: "tests"))
        let first = try await store.signIn(
            host: DevServers.host, port: DevServers.portA, username: DevServers.viewer, password: DevServers.password
        )
        let second = try await store.signIn(
            host: "localhost", port: DevServers.portA, username: DevServers.viewer, password: DevServers.password
        )
        #expect(second.id == first.id)
        #expect(second.deviceID == first.deviceID)
        #expect(second.addresses == [
            RemoteAddress(host: DevServers.host, port: DevServers.portA),
            RemoteAddress(host: "localhost", port: DevServers.portA),
        ])
        #expect(await store.remotes.count == 1)
        #expect(credentials.all().first?.remote.addresses == second.addresses)
        // The new token works at either address.
        for address in second.addresses {
            try await store.connection(for: second.id, at: address).checkToken(timeout: .seconds(5))
        }

        // Server b at the same host is another server: another remote.
        try await store.signIn(host: "localhost", port: DevServers.portB, username: DevServers.viewer, password: DevServers.password)
        #expect(await store.remotes.count == 2)
        for remote in await store.remotes { try await store.signOut(remote.id) }
    }

    @Test func anAddressIsAddedOnlyWhenTheSameServerAnswersThere() async throws {
        let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: ClientIdentity(deviceName: "tests"))
        let remote = try await store.signIn(
            host: DevServers.host, port: DevServers.portA, username: DevServers.viewer, password: DevServers.password
        )
        do {
            try await store.addAddress(host: "localhost", port: DevServers.portB, to: remote.id, timeout: .seconds(3))
            Issue.record("server b's address should not be added to server a")
        } catch let error as RemoteError {
            guard case .differentServer = error else {
                Issue.record("expected differentServer, got \(error)")
                return
            }
        }
        do {
            try await store.addAddress(host: DevServers.host, port: 9, to: remote.id, timeout: .seconds(3))
            Issue.record("a dead address should not be added")
        } catch let error as RemoteError {
            guard case .unreachable = error else {
                Issue.record("expected unreachable, got \(error)")
                return
            }
        }
        var added = try await store.addAddress(host: "localhost", port: DevServers.portA, to: remote.id, timeout: .seconds(3))
        if let name = Self.localName {
            // The Mac's own name answers only once the terminal may use the
            // local network; leave it out when it does not.
            if let withName = try? await store.addAddress(host: name, port: DevServers.portA, to: remote.id, timeout: .seconds(3)) {
                added = withName
                #expect(added.addresses.count == 3)
            }
        }
        #expect(added.addresses.first == RemoteAddress(host: DevServers.host, port: DevServers.portA))
        #expect(added.addresses.contains(RemoteAddress(host: "localhost", port: DevServers.portA)))
        try await store.signOut(remote.id)
    }

    @Test func aDeadAddressFallsBackToOneThatAnswers() async throws {
        let credentials = InMemoryCredentialStore()
        let signedIn = RemoteStore(credentials: credentials, identity: ClientIdentity(deviceName: "tests"))
        let remote = try await signedIn.signIn(
            host: DevServers.host, port: DevServers.portA, username: DevServers.viewer, password: DevServers.password
        )
        // A login whose first address is dead: nothing listens on port 9.
        let dead = RemoteAddress(host: DevServers.host, port: 9)
        let live = RemoteAddress(host: "localhost", port: DevServers.portA)
        var credential = try #require(credentials.all().first)
        credential.remote = try #require(Remote(
            addresses: [dead, live], serverID: remote.serverID, serverName: remote.serverName,
            userID: remote.userID, username: remote.username, deviceID: remote.deviceID
        ))
        credentials.save(credential)

        let store = RemoteStore(credentials: credentials, identity: ClientIdentity(deviceName: "tests"))
        let health = HealthMonitor(store: store, settings: .init(interval: .seconds(1), timeout: .seconds(2)))
        #expect(await store.currentAddress(of: remote.id) == dead)
        let snapshot = await health.checkAll()
        #expect(snapshot[remote.id]?.isOnline == true)
        #expect(await store.currentAddress(of: remote.id) == live)
        #expect(try await store.connection(for: remote.id).address == live)
        try await store.signOut(remote.id)
    }

    // MARK: Catalog and merge

    @Test func bothServersMergeIntoOneCatalog() async throws {
        let core = try await Core()
        await core.load()

        #expect(await core.titles(of: core.a).isSuperset(of: ["Big Buck Bunny", "Tears of Steel"]))
        #expect(await core.titles(of: core.b).isSuperset(of: ["Big Buck Bunny", "Elephants Dream", "Potluck Test Pattern"]))

        let entries = await core.library.entries()
        #expect(Set(entries.map(\.movie.title)).isSuperset(of: Core.films))
        #expect(entries.map(\.movie.sortTitle) == entries.map(\.movie.sortTitle).sorted())
        #expect(entries.allSatisfy { $0.isPlayable })
        // Every copy on either server is in exactly one entry.
        let copies = await core.cache.catalogs.flatMap(\.movies)
        #expect(entries.flatMap(\.movie.copies).count == copies.count)
        #expect(entries.count < copies.count)

        // Big Buck Bunny is on both servers and is one entry with two copies.
        let bunny = try await core.entry("Big Buck Bunny")
        #expect(bunny.movie.id == .tmdb("10378"))
        #expect(bunny.movie.remoteIDs == [core.a.id, core.b.id])
        #expect(bunny.copies.allSatisfy { $0.health.isOnline })
        // The nearest copy is the one on the faster remote.
        let fastest = try #require(await core.health.snapshot.min { ($0.value.responseTime ?? .zero) < ($1.value.responseTime ?? .zero) })
        #expect(bunny.nearestCopy?.remoteID == fastest.key)

        // The test pattern has no IDs: an entry of its own, keyed by its copy.
        let pattern = try await core.entry("Potluck Test Pattern")
        #expect(!pattern.movie.id.isShared)
        #expect(pattern.movie.copies.map(\.remoteID) == [core.b.id])

        await core.cleanUp()
    }

    @Test func theBlenderFilmsCarryTheirMetadata() async throws {
        let core = try await Core()
        await core.load()

        let bunny = try await core.entry("Big Buck Bunny").movie
        let metadata = bunny.metadata
        #expect(metadata.hasGenre("Animation"))
        #expect(!metadata.people(.director).isEmpty)
        #expect(metadata.studios.contains { MatchName($0) == MatchName("Blender Foundation") })
        #expect(metadata.officialRating != nil)
        // Added to each server at its own time: the earliest is kept.
        #expect(metadata.dateAdded == bunny.copies.compactMap(\.metadata.dateAdded).min())
        #expect(metadata.dateAdded != nil)
        #expect(bunny.video.width != nil)
        #expect(!bunny.video.hasHDR)

        let index = await core.library.index()
        #expect(index.genres.contains { MatchName($0.name) == MatchName("Animation") })
        #expect(index.movies(inGenre: "animation").contains { $0.id == bunny.id })
        let director = try #require(metadata.people(.director).first)
        #expect(index.movies(with: director.name, as: .director).contains { $0.id == bunny.id })
        #expect(!index.copies(of: director.name).isEmpty)
        #expect(index.recentlyAddedMovies().count == index.movies.count { $0.movie.metadata.dateAdded != nil })

        await core.cleanUp()
    }

    /// Server a's Dolby Vision films, and what its stock settings do to
    /// them: no hardware acceleration, so Jellyfin's software tone mapping
    /// converts both with the right colours (AGENTS.md, "HDR and Dolby
    /// Vision").
    @Test func theDolbyVisionFilmsAreToneMappedByAStockServer() async throws {
        let core = try await Core()
        await core.load()
        let encoding = try await core.store.connection(for: core.a.id).encoding()
        #expect(encoding.hardwareAcceleration == "none")
        for (title, rangeType) in [("Dolby Vision 5", "DOVI"), ("Dolby Vision 8.1", "DOVIWithHDR10")] {
            let movie = try await core.entry("Potluck Awkward - \(title)").movie
            let video = try #require(movie.copies.first?.sources.first?.video)
            #expect(video.rangeType == rangeType)
            #expect(video.isHDR)
            #expect(video.converted(by: encoding) == .toneMapped)
            #expect(video.converted(by: ServerEncoding(hardwareAcceleration: "videotoolbox")) == (title.hasSuffix("5") ? .wrongColours : .faded))
        }
        await core.cleanUp()
    }

    @Test func theBackgroundLoopsFillTheCatalogOnTheirOwn() async throws {
        let core = try await Core()
        await core.health.start()
        await core.refresher.start()

        let filled = Task {
            for await entries in core.library.updates()
                where Set(entries.map(\.movie.title)).isSuperset(of: Core.films) && entries.allSatisfy({ $0.isPlayable })
            {
                return true
            }
            return false
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(30))
            filled.cancel()
        }
        #expect(await filled.value)
        timeout.cancel()
        await core.cleanUp()
    }

    // MARK: Offline and back

    @Test func aServerThatRefusesConnectionsIsReconnectingThenOfflineUntilItComesBack() async throws {
        try await offlineAndBack(hang: false)
    }

    @Test func aServerThatHangsIsReconnectingThenOfflineUntilItComesBack() async throws {
        try await offlineAndBack(hang: true)
    }

    private func offlineAndBack(hang: Bool) async throws {
        let core = try await Core()
        await core.load()
        let bunnyOnA = try #require(try await core.entry("Big Buck Bunny").movie.copies.first { $0.remoteID == core.a.id })
        let before = Date()
        let listed = await core.library.entries().map(\.id)
        let savedFromA = try #require(await core.cache.catalog(for: core.a.id))

        if hang { try DevServers.run("offline", "a", "--hang") } else { try DevServers.run("offline", "a") }
        do {
            // One round of checks notices, and a hanging server does not
            // hold it up for longer than the timeout.
            let clock = ContinuousClock()
            let started = clock.now
            let snapshot = await core.health.checkAll()
            #expect(clock.now - started < .seconds(4))

            // Inside the grace window: reconnecting, its titles still play,
            // but playback never carries on to it.
            guard case .reconnecting = snapshot[core.a.id] else {
                throw DevServers.Failure(message: "server a should be reconnecting, is \(String(describing: snapshot[core.a.id]))")
            }
            #expect(snapshot[core.b.id]?.isOnline == true)
            let steelInWindow = try await core.entry("Tears of Steel")
            #expect(steelInWindow.isPlayable)
            #expect(steelInWindow.nearestCopy?.remoteID == core.a.id)
            #expect(await core.library.nextCopy(
                for: steelInWindow.movie.id, afterFailureOf: [steelInWindow.movie.copies[0].id]
            ) == nil)
            #expect(await core.library.nextCopy(for: steelInWindow.movie.id, afterFailureOf: []) == nil)

            // Past the window: offline.
            let state = await core.waitUntil(core.a, within: 20) { if case .offline = $0 { true } else { false } }
            guard case let .offline(lastSeen) = state else {
                throw DevServers.Failure(message: "server a should be offline, is \(state)")
            }
            #expect(clock.now - started >= Core.offlineAfter)
            #expect(try #require(lastSeen) <= Date())
            #expect(try #require(lastSeen) >= before.addingTimeInterval(-60))
            #expect(await core.health.health(of: core.b.id).isOnline)

            // The saved catalog is still served: every film is still listed.
            #expect(await core.library.entries().map(\.id) == listed)
            // Only on a: listed, not playable, with a last-seen time.
            let steel = try await core.entry("Tears of Steel")
            #expect(!steel.isPlayable)
            #expect(steel.lastSeen == lastSeen)
            // On both: still playable, from b.
            let bunny = try await core.entry("Big Buck Bunny")
            #expect(bunny.isPlayable)
            #expect(bunny.nearestCopy?.remoteID == core.b.id)
            // A refresh that fails leaves the saved catalog alone.
            await core.refresher.refreshAll()
            await #expect(throws: RemoteError.self) {
                try await core.cache.refresh(from: core.store.connection(for: core.a.id))
            }
            #expect(await core.cache.catalog(for: core.a.id) == savedFromA)

            // Playback that was on a's copy carries on with b's.
            let next = await core.library.nextCopy(for: bunny.movie.id, afterFailureOf: [bunnyOnA.id])
            #expect(next?.remoteID == core.b.id)
            // Tears of Steel has no other copy.
            #expect(await core.library.nextCopy(for: steel.movie.id, afterFailureOf: [steel.movie.copies[0].id]) == nil)
        } catch {
            try DevServers.run("online", "a")
            await core.cleanUp()
            throw error
        }
        try DevServers.run("online", "a")

        let after = await core.waitUntil(core.a) { $0.isOnline }
        #expect(after.isOnline)
        #expect(try await core.entry("Tears of Steel").isPlayable)
        #expect(await core.library.entries().allSatisfy { $0.isPlayable })
        await core.cleanUp()
    }

    // MARK: Needs sign-in

    @Test func aRevokedTokenNeedsSignInAndSigningInAgainRepairsIt() async throws {
        let core = try await Core()
        await core.load()

        // Revoke the token behind the store's back, as an administrator
        // ending the session would.
        try await core.store.connection(for: core.a.id).signOut()

        let listed = await core.library.entries().map(\.id)
        let snapshot = await core.health.checkAll()
        #expect(snapshot[core.a.id] == .needsSignIn)
        #expect(snapshot[core.b.id]?.isOnline == true)
        // Its films stay listed and cannot be played from it.
        #expect(await core.library.entries().map(\.id) == listed)
        #expect(try await !core.entry("Tears of Steel").isPlayable)
        #expect(try await core.entry("Big Buck Bunny").nearestCopy?.remoteID == core.b.id)

        // Signing in again is the same remote with a new token.
        let again = try await core.store.signIn(
            host: DevServers.host, port: DevServers.portA, username: DevServers.viewer, password: DevServers.password
        )
        #expect(again.id == core.a.id)
        #expect(await core.health.checkAll()[core.a.id]?.isOnline == true)
        #expect(try await core.entry("Tears of Steel").isPlayable)
        await core.cleanUp()
    }

    @Test func aRemovedAccountNeedsSignIn() async throws {
        struct User: Decodable {
            let Id: String
        }

        let identity = ClientIdentity(name: "Potluck Player Tests", deviceName: "tests")
        let admins = RemoteStore(credentials: InMemoryCredentialStore(), identity: identity)
        let admin = try await admins.signIn(
            host: DevServers.host, port: DevServers.portB, username: DevServers.admin, password: DevServers.password
        )
        let adminConnection = try await admins.connection(for: admin.id)

        // A short-lived account on dev server b, removed again below.
        let name = "potluck-test-\(UUID().uuidString.prefix(8).lowercased())"
        let user: User = try await adminConnection.decoded(
            for: Paths.createUserByName(.init(name: name, password: DevServers.password))
        )

        let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: identity)
        let health = HealthMonitor(store: store, settings: .init(timeout: .seconds(2)))
        do {
            let remote = try await store.signIn(
                host: DevServers.host, port: DevServers.portB, username: name, password: DevServers.password
            )
            #expect(await health.checkAll()[remote.id]?.isOnline == true)

            try await adminConnection.send(Paths.deleteUser(userID: user.Id))
            #expect(await health.checkAll()[remote.id] == .needsSignIn)
        } catch {
            try? await adminConnection.send(Paths.deleteUser(userID: user.Id))
            try? await admins.signOut(admin.id)
            throw error
        }
        try await admins.signOut(admin.id)
    }

    // MARK: Playback

    @Test func playbackIsReportedToTheServerAndRememberedByTheApp() async throws {
        let core = try await Core()
        await core.load()
        let history = WatchHistoryStore(file: nil)
        let bunny = try await core.entry("Big Buck Bunny")
        let copy = try #require(bunny.nearestCopy)
        let connection = try await core.store.connection(for: copy.remoteID)

        // The file itself can be fetched, as a player engine would.
        let url = try #require(connection.directStreamURL(itemID: copy.itemID, mediaSourceID: copy.sources.first?.id))
        var request = URLRequest(url: url)
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 206)
        #expect(data.count == 1024)

        // So can the converted version an AirPlay receiver is given.
        let hls = try #require(connection.airPlayStreamURL(itemID: copy.itemID, mediaSourceID: copy.sources.first?.id))
        let (playlist, hlsResponse) = try await URLSession.shared.data(from: hls)
        #expect((hlsResponse as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: playlist, as: UTF8.self).hasPrefix("#EXTM3U"))

        let session = PlaybackSession(movie: bunny.movie, copy: copy, connection: connection, history: history, reportInterval: .zero)
        #expect(await session.started(at: .zero))
        #expect(await session.progressed(to: .seconds(20)))
        #expect(await session.progressed(to: .seconds(25), isPaused: true))
        #expect(await session.stopped(at: .seconds(30)))

        // History is the app's, under the film's TMDB ID.
        let entry = try #require(await history.entry(for: bunny.movie))
        #expect(entry.id == .tmdb("10378"))
        #expect(entry.position == 30)
        #expect(!entry.isPlayed)

        // Carrying on from the other copy starts from the same position.
        let other = try #require(await core.library.nextCopy(for: bunny.movie.id, afterFailureOf: [copy.id]))
        #expect(other.remoteID != copy.remoteID)
        let resumed = PlaybackSession(
            movie: bunny.movie, copy: other, connection: try await core.store.connection(for: other.remoteID),
            history: history, reportInterval: .zero
        )
        #expect(await resumed.started(at: .seconds(entry.position)))
        #expect(await resumed.stopped(at: .seconds(45)))
        #expect(await history.entry(for: bunny.movie)?.position == 45)
        await core.cleanUp()
    }

    // MARK: Importing history

    /// Sets what the server remembers about the viewer account watching one
    /// film. The server's answer is not read.
    private func setPlayState(
        of copy: MovieCopy, through connection: RemoteConnection,
        played: Bool = false, position: TimeInterval = 0, at date: Date? = nil
    ) async throws {
        let state = UpdateUserItemDataDto(
            isPlayed: played, lastPlayedDate: date, playbackPositionTicks: Int(position * 10_000_000)
        )
        _ = try await connection.data(for: Paths.updateItemUserData(itemID: copy.itemID, state))
    }

    @Test func historyOnTheServersIsImportedWhenTheirRemotesAreAdded() async throws {
        let core = try await Core()
        await core.load()
        let a = try await core.store.connection(for: core.a.id)
        let b = try await core.store.connection(for: core.b.id)

        func copy(_ title: String, on remote: Remote) async throws -> MovieCopy {
            try #require(await core.cache.catalog(for: remote.id)?.movies.first { $0.title == title })
        }
        let bunnyOnA = try await copy("Big Buck Bunny", on: core.a)
        let bunnyOnB = try await copy("Big Buck Bunny", on: core.b)
        let steel = try await copy("Tears of Steel", on: core.a)
        let dream = try await copy("Elephants Dream", on: core.b)
        let pattern = try await copy("Potluck Test Pattern", on: core.b)
        let steelLength = try #require(steel.runtime)
        let dreamLength = try #require(dream.runtime)
        let touched = [(bunnyOnA, a), (bunnyOnB, b), (steel, a), (dream, b), (pattern, b)]

        // Whole seconds, so the dates come back from the server as sent.
        let yesterday = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 86400).rounded(.down))
        let lastWeek = yesterday - 6 * 86400

        do {
            // The servers disagree about Big Buck Bunny; b's is more recent.
            try await setPlayState(of: bunnyOnA, through: a, position: 100, at: lastWeek)
            try await setPlayState(of: bunnyOnB, through: b, position: 200, at: yesterday)
            // Nearly at the end, with no played flag.
            try await setPlayState(of: steel, through: a, position: steelLength * 0.95, at: lastWeek)
            try await setPlayState(of: dream, through: b, played: true, at: yesterday)
            // No TMDB or IMDb ID.
            try await setPlayState(of: pattern, through: b, played: true, at: lastWeek)

            // What the importer is given to read.
            let onB = try await MovieFetcher.playStates(from: b)
            let bunnyState = try #require(onB.first { $0.copyID == bunnyOnB.id })
            #expect(bunnyState.tmdbID == "10378")
            #expect(abs(bunnyState.position - 200) < 0.001)
            #expect(abs(try #require(bunnyState.lastPlayedAt).timeIntervalSince(yesterday)) < 1)
            #expect(onB.first { $0.copyID == pattern.id }?.isPlayed == true)

            // The app already has an entry of its own for Elephants Dream.
            let history = WatchHistoryStore(file: nil)
            let dreamID = try await core.entry("Elephants Dream").movie.id
            let own = await history.record(position: 30, duration: dreamLength, for: dreamID)

            // Both remotes are in the store, so starting imports from both.
            let importer = WatchHistoryImporter(store: core.store, history: history)
            await importer.start()
            for _ in 0 ..< 300 {
                if await history.importedRemotes == [core.a.id, core.b.id] { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            await importer.stop()
            #expect(await history.importedRemotes == [core.a.id, core.b.id])

            let bunny = try #require(await history.entry(for: try await core.entry("Big Buck Bunny").movie))
            #expect(bunny.id == .tmdb("10378"))
            #expect(bunny.origin == .imported)
            #expect(abs(bunny.position - 200) < 0.001)
            #expect(!bunny.isPlayed)
            #expect(abs(bunny.updatedAt.timeIntervalSince(yesterday)) < 1)

            let steelEntry = try #require(await history.entry(for: try await core.entry("Tears of Steel").movie))
            #expect(steelEntry.isPlayed)
            #expect(steelEntry.position == 0)

            let patternEntry = try #require(await history.entry(for: try await core.entry("Potluck Test Pattern").movie))
            #expect(patternEntry.id == .unmatched(pattern.id))
            #expect(patternEntry.isPlayed)

            // The app's own entry stands, though the server's is played.
            #expect(await history.entry(for: [dreamID]) == own)

            // Again on request: nothing changes, here or on the servers.
            let again = await importer.importAgain()
            #expect(again.changed.isEmpty)
            #expect(again.failed.isEmpty)
            #expect(try await MovieFetcher.playStates(from: b).first { $0.copyID == bunnyOnB.id } == bunnyState)
        } catch {
            for (copy, connection) in touched { try? await setPlayState(of: copy, through: connection) }
            await core.cleanUp()
            throw error
        }
        // Put the viewer account back to having watched none of them.
        for (copy, connection) in touched { try await setPlayState(of: copy, through: connection) }
        await core.cleanUp()
    }
}

// MARK: Downloads

extension DevServerTests {
    /// Downloads a film as it is and one converted by server a, as the app
    /// does, and checks the files are what was asked for.
    @Test func filmsDownloadAsTheyAreAndConverted() async throws {
        let core = try await Core()
        await core.load()
        let configuration = URLSessionConfiguration.ephemeral
        let store = DownloadStore(dataDirectory: core.directory)
        let manager = DownloadManager(
            store: store, sources: LibrarySources(library: core.library, store: core.store, health: core.health),
            configuration: configuration
        )
        await manager.start()

        let bunny = try await core.entry("Big Buck Bunny")
        let original = await manager.download(.film(bunny.id), title: bunny.movie.title, quality: .original)
        let chapters = try await core.entry("Potluck Awkward - Languages and Chapters")
        let converted = await manager.download(.film(chapters.id), title: chapters.movie.title, quality: .p480)

        for _ in 0 ..< 240 {
            let states = await [store.download(original.id)?.state, store.download(converted.id)?.state]
            if states.allSatisfy({ $0 == .done || { if case .failed = $0 { true } else { false } }($0) }) { break }
            try await Task.sleep(for: .milliseconds(500))
        }

        let first = try #require(await store.download(original.id))
        #expect(first.state == .done)
        #expect(first.resolvedQuality == .original)
        let firstFile = try #require(await store.file(for: [bunny.id]))
        let size = try firstFile.resourceValues(forKeys: [.fileSizeKey]).fileSize
        // The whole file of the copy it came from.
        let source = bunny.movie.copies.first { $0.id == first.copyID }?.sources.first
        #expect(size.map(Int64.init) == source?.sizeInBytes)

        let second = try #require(await store.download(converted.id))
        #expect(second.state == .done)
        #expect(second.resolvedQuality == .p480)
        let secondFile = try #require(await store.file(for: [chapters.id]))
        #expect(secondFile.pathExtension == "mp4")
        // Far smaller than the original file, and an MP4 ("ftyp" at byte 4).
        let head = try FileHandle(forReadingFrom: secondFile).read(upToCount: 12) ?? Data()
        #expect(String(decoding: head.dropFirst(4).prefix(4), as: UTF8.self) == "ftyp")
        let convertedSize = try secondFile.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        #expect(Int64(convertedSize) < (chapters.movie.copies.first?.sources.first?.sizeInBytes ?? 0) / 2)
        // Made from HLS segments, joined into one file that plays: as long
        // as the film, with a picture within the size asked for.
        // 180.7 s in segments of 30.
        #expect(second.segmentCount == 7)
        try await expectPlayable(secondFile, length: 180.7, maxHeight: 480)

        await manager.removeAll()
        await core.cleanUp()
    }

    /// A converted download from server a while the server goes away for
    /// a few seconds and comes back: it carries on from the segments it
    /// has, and the file plays to the film's length.
    @Test func aConvertedDownloadSurvivesTheServerGoingAway() async throws {
        let core = try await Core()
        await core.load()
        let lines = Mutex<[String]>([])
        let store = DownloadStore(dataDirectory: core.directory)
        let manager = DownloadManager(
            store: store, sources: LibrarySources(library: core.library, store: core.store, health: core.health),
            configuration: .ephemeral, retryDelay: .milliseconds(500), maxRetryDelay: .seconds(4),
            recheckInterval: .seconds(3), log: { line in lines.withLock { $0.append(line) } }
        )
        await manager.start()
        let steel = try await core.entry("Tears of Steel")
        let download = await manager.download(.film(steel.id), title: steel.movie.title, quality: .p480)

        for _ in 0 ..< 240 where (await store.download(download.id)?.segmentsDone ?? 0) < 15 {
            try await Task.sleep(for: .milliseconds(250))
        }
        let before = try #require(await store.download(download.id))
        #expect(before.state == .downloading)
        #expect(before.resolvedQuality == .p480)
        try DevServers.run("offline", "a")
        try await Task.sleep(for: .seconds(6))
        try DevServers.run("online", "a")

        for _ in 0 ..< 600 {
            let state = await store.download(download.id)?.state
            if state == .done || { if case .failed = state { true } else { false } }() { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let done = try #require(await store.download(download.id))
        #expect(done.state == .done)
        let file = try #require(await store.file(for: [steel.id]))
        if let keep = ProcessInfo.processInfo.environment["POTLUCK_KEEP_DOWNLOAD"] {
            try? FileManager.default.copyItem(at: file, to: URL(fileURLWithPath: keep))
        }
        try await expectPlayable(file, length: 734.2, maxHeight: 480)
        let log = lines.withLock { $0 }
        #expect(log.contains { $0.contains("carrying on with") })
        #expect(log.contains { $0.contains("B/s") })
        #expect(!log.contains { $0.contains("127.0.0.1") || $0.contains("Tears") || $0.contains("ApiKey") })

        await manager.removeAll()
        await core.cleanUp()
    }

    /// AVFoundation opens the file and finds it as long as `length`, with a
    /// picture no taller than `maxHeight`.
    private func expectPlayable(_ file: URL, length: TimeInterval, maxHeight: Int) async throws {
        let asset = AVURLAsset(url: file)
        #expect(try await asset.load(.isPlayable))
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - length) < 1.5, "duration \(duration)")
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await video.load(.naturalSize)
        #expect(Int(size.height) <= maxHeight)
    }
}
