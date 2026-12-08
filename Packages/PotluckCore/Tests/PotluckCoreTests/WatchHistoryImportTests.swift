// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

@testable import CatalogCache
import Foundation
import Merging
import Remotes
import Testing
import WatchHistory

/// Stands in for the servers' own played state: what each remote's account
/// has watched, as the test says.
private final class FakeServers: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [RemoteID: [RemotePlayState]] = [:]
    private var unreachable: Set<RemoteID> = []
    private var counts: [RemoteID: Int] = [:]

    struct Unreachable: Error {}

    func set(_ id: RemoteID, _ states: [RemotePlayState]) {
        lock.withLock { self.states[id] = states }
    }

    func setUnreachable(_ id: RemoteID, _ isUnreachable: Bool) {
        lock.withLock { _ = isUnreachable ? unreachable.insert(id).inserted : unreachable.remove(id) != nil }
    }

    func fetches(from id: RemoteID) -> Int {
        lock.withLock { counts[id] ?? 0 }
    }

    func fetch(_ id: RemoteID) throws -> [RemotePlayState] {
        try lock.withLock {
            counts[id, default: 0] += 1
            if unreachable.contains(id) { throw Unreachable() }
            return states[id] ?? []
        }
    }
}

@Suite struct WatchHistoryImportTests {
    typealias F = Fixtures

    let bunny = MovieID.tmdb("10378")
    let steel = MovieID.tmdb("133701")
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A login for one of the made-up remotes, as sign-in would save it.
    private func credential(_ server: String) -> Credential {
        Credential(
            remote: Remote(
                address: RemoteAddress(host: "127.0.0.1", port: 9),
                serverID: "server-\(server)", serverName: server, userID: "user", username: "viewer", deviceID: "tests"
            ),
            token: "token"
        )
    }

    private func remotes(_ servers: String...) -> (RemoteStore, InMemoryCredentialStore) {
        let credentials = InMemoryCredentialStore()
        for server in servers { credentials.save(credential(server)) }
        return (RemoteStore(credentials: credentials, identity: ClientIdentity(deviceName: "tests")), credentials)
    }

    private func state(
        _ remote: RemoteID, _ item: String, tmdb: String? = nil, imdb: String? = nil,
        runtime: TimeInterval? = 600, played: Bool = false, position: TimeInterval = 0, at date: Date?
    ) -> RemotePlayState {
        RemotePlayState(
            copyID: CopyID(remoteID: remote, itemID: item), tmdbID: tmdb, imdbID: imdb,
            runtime: runtime, isPlayed: played, position: position, lastPlayedAt: date
        )
    }

    /// Checks every few milliseconds until `condition` holds, for up to five
    /// seconds.
    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0 ..< 500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    // MARK: The rule

    @Test func anEntryTheAppRecordedBeatsAnImportedOneWhateverTheirDates() {
        let mine = WatchEntry(id: bunny, position: 100, updatedAt: t0)
        let newer = WatchEntry(id: bunny, position: 400, isPlayed: true, updatedAt: t0 + 3600, origin: .imported)
        let older = WatchEntry(id: bunny, position: 400, updatedAt: t0 - 3600, origin: .imported)
        for imported in [newer, older] {
            #expect(WatchEntry.winner(mine, imported) == mine)
            #expect(WatchEntry.winner(imported, mine) == mine)
        }
        // Imported entries settle among themselves by the most recent activity.
        #expect(WatchEntry.winner(newer, older) == newer)
        #expect(WatchEntry.winner(older, newer) == newer)
    }

    @Test func entriesSavedBeforeOriginsExistedAreTheAppsOwn() async throws {
        // An entry as the first version wrote it, to a file and to iCloud.
        let old = #"{"id":"tmdb:10378","position":120,"duration":600,"isPlayed":false,"updatedAt":1000}"#
        let entry = try JSONDecoder().decode(WatchEntry.self, from: Data(old.utf8))
        #expect(entry.origin == .app)
        #expect(entry.position == 120)

        // A whole history file of that version is still read, and its
        // entries are not given way to an import.
        let directory = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "history.json")
        try Data(#"{"version":1,"entries":[\#(old)],"pending":["tmdb:10378"]}"#.utf8).write(to: file)

        let store = WatchHistoryStore(file: file)
        #expect(await store.entry(for: [bunny])?.position == 120)
        #expect(await store.importedRemotes.isEmpty)
        let imported = WatchEntry(id: bunny, position: 300, updatedAt: t0, origin: .imported)
        #expect(await store.fillGaps(with: [imported]).isEmpty)
        #expect(await store.entry(for: [bunny])?.position == 120)

        // The origin survives being saved and read again.
        let round = try JSONDecoder().decode(WatchEntry.self, from: JSONEncoder().encode(imported))
        #expect(round == imported)
    }

    // MARK: Filling gaps

    @Test func anImportFillsGapsAndLeavesTheAppsEntriesAlone() async throws {
        let (remotes, _) = remotes("a")
        let servers = FakeServers()
        let history = WatchHistoryStore(file: nil, now: { t0 })
        let importer = WatchHistoryImporter(store: remotes, history: history, fetch: servers.fetch)

        // The app has its own entry for Big Buck Bunny, older than the server's.
        await history.record(position: 100, duration: 600, for: bunny)
        servers.set(F.a, [
            state(F.a, "1", tmdb: "10378", position: 400, at: t0 + 3600),
            state(F.a, "2", tmdb: "133701", played: true, at: t0 - 50),
            state(F.a, "3", tmdb: "9761", imdb: "tt0807840", position: 250, at: t0 - 100),
            // Never played: no entry.
            state(F.a, "4", tmdb: "1", at: nil),
        ])

        let changed = try await importer.importAgain(from: F.a)
        #expect(Set(changed.map(\.id)) == [steel, .tmdb("9761")])
        #expect(changed.allSatisfy { $0.origin == .imported })

        let mine = try #require(await history.entry(for: [bunny]))
        #expect(mine.position == 100)
        #expect(mine.origin == .app)

        let played = try #require(await history.entry(for: [steel]))
        #expect(played.isPlayed)
        #expect(played.position == 0)
        #expect(played.updatedAt == t0 - 50)

        // Saved under the TMDB ID, where the merged film looks first.
        #expect(await history.entry(for: [.imdb("tt0807840")]) == nil)
        let resumed = try #require(await history.entry(for: [.tmdb("9761"), .imdb("tt0807840")]))
        #expect(resumed.position == 250)
        #expect(resumed.duration == 600)
        #expect(!resumed.isPlayed)
        #expect(await history.entries.count == 3)
    }

    @Test func anEntryTheAppSavedUnderAnotherOfTheFilmsIDsCountsToo() async throws {
        let (remotes, _) = remotes("a")
        let servers = FakeServers()
        let history = WatchHistoryStore(file: nil, now: { t0 })
        let importer = WatchHistoryImporter(store: remotes, history: history, fetch: servers.fetch)

        // Recorded under the IMDb ID, before any server knew the TMDB ID.
        await history.record(position: 100, duration: 600, for: .imdb("tt1254207"))
        servers.set(F.a, [state(F.a, "1", tmdb: "10378", imdb: "tt1254207", position: 400, at: t0 + 3600)])

        #expect(try await importer.importAgain(from: F.a).isEmpty)
        #expect(await history.entries.count == 1)
        #expect(await history.entry(for: [bunny, .imdb("tt1254207")])?.position == 100)
    }

    @Test func playingAnImportedFilmInTheAppMakesTheEntryTheAppsOwn() async throws {
        let (remotes, _) = remotes("a")
        let servers = FakeServers()
        let history = WatchHistoryStore(file: nil, now: { t0 })
        let importer = WatchHistoryImporter(store: remotes, history: history, fetch: servers.fetch)
        servers.set(F.a, [state(F.a, "1", tmdb: "10378", position: 400, at: t0 + 3600)])
        try await importer.importAgain(from: F.a)

        // Older than the server's activity by its date, and still the winner.
        let mine = await history.record(position: 410, duration: 600, for: bunny)
        #expect(mine.origin == .app)
        servers.set(F.a, [state(F.a, "1", tmdb: "10378", position: 50, at: t0 + 7200)])
        #expect(try await importer.importAgain(from: F.a).isEmpty)
        #expect(await history.entry(for: [bunny]) == mine)
    }

    @Test func theAppsEntryWinsOnEveryDeviceEvenWhenTheImportedOneIsNewer() async throws {
        for iPadSyncsFirst in [true, false] {
            let cloud = FakeCloud()
            let clock = TestClock()
            let (remotes, _) = remotes("a")
            let servers = FakeServers()
            let mac = WatchHistoryStore(file: nil, sync: cloud, now: { clock.now })
            let iPad = WatchHistoryStore(file: nil, sync: cloud, now: { clock.now })

            // The Mac played the film in the app. Later the film was played
            // on the server, and the iPad, out of touch, imports that.
            await mac.record(position: 100, duration: 600, for: bunny)
            servers.set(F.a, [
                state(F.a, "1", tmdb: "10378", played: true, at: clock.now + 3600),
                state(F.a, "2", tmdb: "133701", position: 30, at: clock.now + 3600),
            ])
            let importer = WatchHistoryImporter(store: remotes, history: iPad, fetch: servers.fetch)
            #expect(try await importer.importAgain(from: F.a).count == 2)
            #expect(await iPad.entry(for: [bunny])?.isPlayed == true)

            let order = iPadSyncsFirst ? [iPad, mac, iPad, mac] : [mac, iPad, mac]
            for device in order { try await device.synchronize() }

            for device in [mac, iPad] {
                let entry = try #require(await device.entry(for: [bunny]))
                #expect(entry.origin == .app)
                #expect(entry.position == 100)
                #expect(!entry.isPlayed)
                // The gap is filled on both.
                #expect(await device.entry(for: [steel])?.position == 30)
                #expect(await device.entry(for: [steel])?.origin == .imported)
                #expect(await device.hasImported(from: F.a))
            }
            #expect(await cloud.entries[bunny]?.origin == .app)
            #expect(await cloud.entries[bunny]?.position == 100)
            #expect(await mac.entries == iPad.entries)

            // Nothing is left to send, and nothing flips back.
            let uploads = await cloud.uploads
            for device in [mac, iPad, mac] { try await device.synchronize() }
            #expect(await cloud.uploads == uploads)
        }
    }

    @Test func whenServersDisagreeTheMostRecentActivityWins() async throws {
        for aFirst in [true, false] {
            let (remotes, _) = remotes("a", "b")
            let servers = FakeServers()
            let history = WatchHistoryStore(file: nil, now: { t0 })
            let importer = WatchHistoryImporter(store: remotes, history: history, fetch: servers.fetch)
            // Halfway on a last week, finished on b yesterday. And the other
            // way round for Tears of Steel, which b knows only by its IMDb ID.
            servers.set(F.a, [
                state(F.a, "1", tmdb: "10378", position: 300, at: t0 - 7 * 86400),
                state(F.a, "2", tmdb: "133701", imdb: "tt2285752", position: 200, at: t0 - 3600),
            ])
            servers.set(F.b, [
                state(F.b, "9", tmdb: "10378", played: true, at: t0 - 86400),
                state(F.b, "8", imdb: "tt2285752", played: true, at: t0 - 86400),
            ])

            for id in aFirst ? [F.a, F.b] : [F.b, F.a] { try await importer.importAgain(from: id) }

            let entry = try #require(await history.entry(for: [bunny]))
            #expect(entry.isPlayed)
            #expect(entry.updatedAt == t0 - 86400)
            // Looked up as the merged film is, under both its IDs.
            let other = try #require(await history.entry(for: [steel, .imdb("tt2285752")]))
            #expect(other.position == 200)
            #expect(!other.isPlayed)
        }
    }

    @Test func activityWithNoDateLosesToActivityWithOne() async throws {
        let (remotes, _) = remotes("a", "b")
        let servers = FakeServers()
        let history = WatchHistoryStore(file: nil, now: { t0 })
        let importer = WatchHistoryImporter(store: remotes, history: history, fetch: servers.fetch)
        servers.set(F.a, [state(F.a, "1", tmdb: "10378", played: true, at: nil)])
        servers.set(F.b, [state(F.b, "9", tmdb: "10378", position: 120, at: t0 - 86400)])

        let outcome = await importer.importAgain()
        #expect(outcome.failed.isEmpty)
        #expect(await history.entry(for: [bunny])?.position == 120)
    }

    @Test func aFilmWithNoIDsIsImportedUnderItsCopy() async throws {
        let (remotes, _) = remotes("a", "b")
        let servers = FakeServers()
        let history = WatchHistoryStore(file: nil, now: { t0 })
        let importer = WatchHistoryImporter(store: remotes, history: history, fetch: servers.fetch)
        // The same home video on both servers: nothing says it is one film.
        servers.set(F.a, [state(F.a, "7", runtime: 60, position: 20, at: t0 - 10)])
        servers.set(F.b, [state(F.b, "7", runtime: 60, played: true, at: t0 - 20)])
        await importer.importAgain()

        let onA = MovieID.unmatched(CopyID(remoteID: F.a, itemID: "7"))
        let onB = MovieID.unmatched(CopyID(remoteID: F.b, itemID: "7"))
        #expect(onA.rawValue == "copy:server-a-user/7")
        #expect(await history.entry(for: [onA])?.position == 20)
        #expect(await history.entry(for: [onA])?.isPlayed == false)
        #expect(await history.entry(for: [onB])?.isPlayed == true)

        // It is the key the merged catalog gives the film.
        let merged = MovieMerger.merge([F.catalog(F.a, [F.copy(F.a, "7", "Home Video")])])
        #expect(merged.first?.id == onA)
    }

    @Test func playedIsTheServersFlagOrNineTenthsOfTheFilm() {
        func entry(played: Bool = false, position: TimeInterval, runtime: TimeInterval? = 600) -> WatchEntry? {
            WatchHistoryImporter.entry(from: state(F.a, "1", tmdb: "10378", runtime: runtime, played: played, position: position, at: t0))
        }
        #expect(entry(position: 0) == nil)

        let partway = entry(position: 539)
        #expect(partway?.isPlayed == false)
        #expect(partway?.position == 539)

        let nearEnd = entry(position: 540)
        #expect(nearEnd?.isPlayed == true)
        #expect(nearEnd?.position == 0)

        let flagged = entry(played: true, position: 0)
        #expect(flagged?.isPlayed == true)
        #expect(flagged?.position == 0)

        // Played before and partway through again: both are kept, as the app
        // keeps them for a film watched a second time.
        let again = entry(played: true, position: 60)
        #expect(again?.isPlayed == true)
        #expect(again?.position == 60)

        // With no length known, a position alone cannot count as played.
        let unknownLength = entry(position: 5000, runtime: nil)
        #expect(unknownLength?.isPlayed == false)
        #expect(unknownLength?.position == 5000)
    }

    @Test func importingTwiceChangesNothing() async throws {
        let cloud = FakeCloud()
        let (remotes, _) = remotes("a", "b")
        let servers = FakeServers()
        let history = WatchHistoryStore(file: nil, sync: cloud, now: { t0 })
        let importer = WatchHistoryImporter(store: remotes, history: history, fetch: servers.fetch)
        servers.set(F.a, [
            state(F.a, "1", tmdb: "10378", position: 300, at: t0 - 100),
            state(F.a, "7", runtime: 60, position: 20, at: nil),
        ])
        servers.set(F.b, [state(F.b, "9", tmdb: "10378", played: true, at: t0 - 50)])

        #expect(await importer.importAgain().changed.count == 3)
        try await history.synchronize()
        let entries = await history.entries
        let uploads = await cloud.uploads

        let again = await importer.importAgain()
        #expect(again.changed.isEmpty)
        #expect(again.failed.isEmpty)
        #expect(await history.entries == entries)
        try await history.synchronize()
        #expect(await cloud.uploads == uploads)
    }

    @Test func importingAgainBringsNewerActivityOnTheServer() async throws {
        let (remotes, _) = remotes("a")
        let servers = FakeServers()
        let history = WatchHistoryStore(file: nil, now: { t0 })
        let importer = WatchHistoryImporter(store: remotes, history: history, fetch: servers.fetch)
        servers.set(F.a, [state(F.a, "1", tmdb: "10378", position: 300, at: t0 - 100)])
        try await importer.importAgain(from: F.a)

        servers.set(F.a, [state(F.a, "1", tmdb: "10378", played: true, at: t0 + 100)])
        #expect(try await importer.importAgain(from: F.a).map(\.id) == [bunny])
        #expect(await history.entry(for: [bunny])?.isPlayed == true)
    }

    // MARK: When it runs

    @Test func itRunsOnceWhenARemoteIsAdded() async throws {
        let directory = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "history.json")
        let cloud = FakeCloud()
        let (remotes, credentials) = remotes()
        let servers = FakeServers()
        servers.set(F.a, [state(F.a, "1", tmdb: "10378", position: 300, at: t0 - 100)])
        servers.set(F.b, [state(F.b, "9", tmdb: "133701", played: true, at: t0 - 50)])

        let history = WatchHistoryStore(file: file, sync: cloud, now: { t0 })
        let importer = WatchHistoryImporter(store: remotes, history: history, retryInterval: .milliseconds(20), fetch: servers.fetch)
        await importer.start()

        // Nothing to import from yet. Then a remote is added.
        credentials.save(credential("a"))
        try await remotes.reload()
        #expect(await eventually { await history.hasImported(from: F.a) })
        #expect(await history.entry(for: [bunny])?.position == 300)
        #expect(servers.fetches(from: F.a) == 1)

        // A second remote: only that one is read.
        credentials.save(credential("b"))
        try await remotes.reload()
        #expect(await eventually { await history.hasImported(from: F.b) })
        #expect(await history.entry(for: [steel])?.isPlayed == true)

        // Later rounds, and activity on the server, bring nothing more.
        servers.set(F.a, [state(F.a, "1", tmdb: "10378", played: true, at: t0 + 100)])
        try await Task.sleep(for: .milliseconds(100))
        #expect(servers.fetches(from: F.a) == 1)
        #expect(servers.fetches(from: F.b) == 1)
        #expect(await history.entry(for: [bunny])?.position == 300)
        await importer.stop()
        // Two films, and for each remote a note for its films and one for
        // its episodes.
        #expect(await eventually { await cloud.entries.count == 6 })

        // Nor does the next launch.
        let relaunched = WatchHistoryStore(file: file, sync: cloud, now: { t0 })
        let second = WatchHistoryImporter(store: remotes, history: relaunched, retryInterval: .milliseconds(20), fetch: servers.fetch)
        await second.start()
        try await Task.sleep(for: .milliseconds(100))
        await second.stop()

        // Nor another device, which gets the logins and the history by sync.
        let iPad = WatchHistoryStore(file: nil, sync: cloud, now: { t0 })
        let third = WatchHistoryImporter(store: remotes, history: iPad, retryInterval: .milliseconds(20), fetch: servers.fetch)
        await third.start()
        #expect(await eventually { await iPad.importedRemotes == [F.a, F.b] })
        try await Task.sleep(for: .milliseconds(100))
        await third.stop()
        #expect(await iPad.entry(for: [bunny])?.position == 300)

        #expect(servers.fetches(from: F.a) == 1)
        #expect(servers.fetches(from: F.b) == 1)
        // The notes that the remotes were imported are not films' entries.
        #expect(await iPad.entries.count == 2)
    }

    @Test func aRemoteThatCannotBeReachedIsTriedAgainUntilItAnswers() async throws {
        let (remotes, _) = remotes("a", "b")
        let servers = FakeServers()
        servers.set(F.a, [state(F.a, "1", tmdb: "10378", position: 300, at: t0 - 100)])
        servers.set(F.b, [state(F.b, "9", tmdb: "133701", played: true, at: t0 - 50)])
        servers.setUnreachable(F.a, true)

        let history = WatchHistoryStore(file: nil, now: { t0 })
        let importer = WatchHistoryImporter(store: remotes, history: history, retryInterval: .milliseconds(20), fetch: servers.fetch)
        await importer.start()

        #expect(await eventually { await history.hasImported(from: F.b) && servers.fetches(from: F.a) >= 2 })
        #expect(await !history.hasImported(from: F.a))
        #expect(await history.entry(for: [bunny]) == nil)

        // On request it fails out loud, and says which remote.
        await #expect(throws: FakeServers.Unreachable.self) { try await importer.importAgain(from: F.a) }
        #expect(await importer.importAgain().failed == [F.a])

        servers.setUnreachable(F.a, false)
        #expect(await eventually { await history.hasImported(from: F.a) })
        #expect(await history.entry(for: [bunny])?.position == 300)
        await importer.stop()
        #expect(servers.fetches(from: F.b) == 2)
    }

    // MARK: Reading the server

    @Test func jellyfinsDatesAreRead() throws {
        let expected = try Date("2026-12-07T15:04:05Z", strategy: .iso8601)
        #expect(MovieFetcher.date("2026-12-07T15:04:05Z") == expected)
        #expect(MovieFetcher.date("2026-12-07T15:04:05") == expected)
        #expect(MovieFetcher.date("2026-12-07T10:04:05-05:00") == expected)
        let fine = try #require(MovieFetcher.date("2026-12-07T15:04:05.1234567Z"))
        #expect(abs(fine.timeIntervalSince(expected) - 0.1234567) < 0.000_001)
        #expect(MovieFetcher.date("2026-12-07T15:04:05.5") == expected + 0.5)
        #expect(MovieFetcher.date(nil) == nil)
        #expect(MovieFetcher.date("") == nil)
        #expect(MovieFetcher.date("yesterday") == nil)
    }
}
