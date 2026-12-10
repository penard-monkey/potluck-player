// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import HealthChecks
import Merging
import Remotes
import Testing
import WatchHistory

/// The servers of `dev/vm-servers` (dev/README.md), which hold shows split
/// between them by season and by episode.
///
/// These tests only run when asked for, with `POTLUCK_VM_SERVERS=1`. They
/// need the machine's `dev/vm-servers.local.toml`, the servers up, and the
/// tunnel (`dev/vm-servers tunnel`), since a test run is usually refused by
/// macOS's Local Network permission. They only read: no server is taken
/// offline and nothing is written to one.
///
/// The library is the person's own, so nothing here names a show. The tests
/// check what must hold for any library shared out that way.
enum VMServers {
    static let isRequested = DevServers.environment["POTLUCK_VM_SERVERS"] == "1"

    /// The servers' addresses through the tunnel, as `dev/vm-servers
    /// remotes --tunnel` prints them.
    static func addresses() throws -> [RemoteAddress] {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "dev/vm-servers")
        let process = Process()
        let output = Pipe()
        process.executableURL = script
        process.arguments = ["remotes", "--tunnel"]
        process.standardOutput = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DevServers.Failure(message: "dev/vm-servers remotes --tunnel failed")
        }
        return text.split(whereSeparator: \.isWhitespace).compactMap { word in
            let parts = word.split(separator: ":")
            guard parts.count == 3, let port = Int(parts[1]) else { return nil }
            return RemoteAddress(host: String(parts[0]), port: port)
        }
    }
}

/// The core wired together as the app wires it, signed in to every server.
private struct VMCore {
    let store = RemoteStore(
        credentials: InMemoryCredentialStore(),
        identity: ClientIdentity(name: "Potluck Player Tests", deviceName: "tests")
    )
    let directory = Fixtures.temporaryDirectory()
    let health: HealthMonitor
    let cache: CatalogCache
    let refresher: CatalogRefresher
    let library: MergedLibrary
    let remotes: [Remote]

    init() async throws {
        health = HealthMonitor(store: store, settings: .init(interval: .seconds(1), timeout: .seconds(5)))
        cache = CatalogCache(directory: directory)
        refresher = CatalogRefresher(store: store, health: health, cache: cache)
        library = MergedLibrary(store: store, health: health, cache: cache)
        var remotes: [Remote] = []
        for address in try VMServers.addresses() {
            remotes.append(try await store.signIn(
                host: address.host, port: address.port, username: DevServers.viewer, password: DevServers.password
            ))
        }
        self.remotes = remotes
        await health.checkAll()
        await refresher.refreshAll()
    }

    func cleanUp() async {
        for remote in await store.remotes { try? await store.signOut(remote.id) }
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite(.serialized, .enabled(if: VMServers.isRequested))
struct VMServerTests {
    @Test func showsFromEveryServerMergeByIDAndEpisodeNumber() async throws {
        let core = try await VMCore()
        defer { Task { await core.cleanUp() } }
        #expect(core.remotes.count >= 2)

        let catalogs = await core.cache.catalogs
        let shows = await core.library.shows()
        #expect(!shows.isEmpty)

        // Shows match on IDs alone, and no ID is left in two shows.
        #expect(shows.allSatisfy { $0.show.copies.count == 1 || $0.show.id.isShared })
        let ids = shows.flatMap(\.show.allIDs)
        #expect(Set(ids).count == ids.count)
        #expect(shows.reduce(0) { $0 + $1.show.copies.count } == catalogs.reduce(0) { $0 + $1.shows.count })

        for entry in shows {
            let show = entry.show
            // In order, each number once.
            let numbers = show.episodes.compactMap(\.number)
            #expect(numbers == Array(Set(numbers)).sorted())

            // Every file is under each episode it holds, and nowhere else.
            for copy in show.copies {
                let held = Set(copy.episodes.flatMap(\.numbers))
                let listed = Set(show.episodes.filter { $0.remoteIDs.contains(copy.remoteID) }.compactMap(\.number))
                #expect(held.isSubset(of: listed))
                if show.copies.count(where: { $0.remoteID == copy.remoteID }) == 1 { #expect(held == listed) }
            }
            for episode in show.episodes {
                let number = try #require(episode.number)
                #expect(episode.copies.allSatisfy { $0.numbers.contains(number) })
                let id = MovieID.episode(number, of: show.id)
                #expect(episode.id == id)
            }

            // Everything is online, so everything can be played.
            #expect(entry.playableCount == entry.episodeCount)
            #expect(entry.seasons.allSatisfy { $0.isPlayable })
        }

        // The library is split by episode: some episode is on more than one
        // server, and some show has episodes that are not all in one place.
        let episodes = shows.flatMap(\.show.episodes)
        let shared = episodes.filter { $0.remoteIDs.count > 1 }
        let split = shows.filter { Set($0.show.episodes.map(\.remoteIDs)).count > 1 }
        #expect(!shared.isEmpty)
        #expect(!split.isEmpty)
    }

    @Test func metadataMergesAcrossServers() async throws {
        let core = try await VMCore()
        defer { Task { await core.cleanUp() } }
        let index = await core.library.index()
        let titles = index.movies.map(\.movie.metadata) + index.shows.map(\.show.metadata)
        let copies = index.movies.flatMap { $0.movie.copies.map(\.metadata) } + index.shows.flatMap { $0.show.copies.map(\.metadata) }
        #expect(!titles.isEmpty)

        // What any copy knows, the merged title knows.
        for movie in index.movies.map(\.movie) {
            #expect(Set(movie.copies.flatMap(\.metadata.genres).map { MatchName($0) }) == Set(movie.metadata.genres.map { MatchName($0) }))
            #expect(movie.metadata.dateAdded == movie.copies.compactMap(\.metadata.dateAdded).min())
            if movie.copies.contains(where: { !$0.metadata.people.isEmpty }) { #expect(!movie.metadata.people.isEmpty) }
        }
        // Every copy says when it was added; every show its newest episode.
        #expect(copies.allSatisfy { $0.dateAdded != nil })
        #expect(index.shows.allSatisfy { $0.show.latestEpisodeAdded != nil })
        // A person on several servers is one person with each server's ID.
        let shared = titles.flatMap(\.people).filter { Set($0.copies.map(\.remoteID)).count > 1 }
        #expect(!shared.isEmpty)
        for title in titles {
            let ids = title.people.map(\.id)
            #expect(Set(ids).count == ids.count)
        }
        // Every genre counted is found again by name.
        for genre in index.genres {
            #expect(index.movies(inGenre: genre.name).count == genre.movieCount)
            #expect(index.shows(inGenre: genre.name).count == genre.showCount)
        }
        // Each film's files say what picture they hold.
        #expect(index.movies.allSatisfy { $0.movie.video.width != nil })
    }

    @Test func availabilityFollowsTheServerHoldingEachEpisode() async throws {
        let core = try await VMCore()
        defer { Task { await core.cleanUp() } }
        let shows = await core.library.shows()
        var snapshot = await core.health.snapshot
        #expect(snapshot.values.allSatisfy { $0.isOnline })

        // Without touching a server: the same catalog, seen with one remote
        // away. Its episodes stay listed; those only it holds are greyed.
        let away = try #require(core.remotes.first { remote in
            shows.contains { $0.show.episodes.contains { $0.remoteIDs == [remote.id] } }
        })
        snapshot[away.id] = .offline(lastSeen: Date())
        for show in shows.map(\.show) {
            let entry = ShowEntry(show: show, health: snapshot)
            #expect(entry.episodeCount == show.episodeCount)
            for episode in entry.episodes {
                #expect(episode.isPlayable == (episode.episode.remoteIDs != [away.id]))
                #expect(episode.nearestCopy?.remoteID != away.id)
            }
            for season in entry.seasons {
                #expect(season.isPlayable == season.episodes.contains(where: \.isPlayable))
            }
        }
    }

    @Test func anEpisodesFileCanBeStreamedFromEachServer() async throws {
        let core = try await VMCore()
        defer { Task { await core.cleanUp() } }
        let shows = await core.library.shows()

        for remote in core.remotes {
            let copies = shows.flatMap(\.show.episodes).flatMap(\.copies).filter { $0.remoteID == remote.id }
            guard let copy = copies.first else { continue }
            let connection = try await core.store.connection(for: remote.id)
            let url = try #require(connection.directStreamURL(itemID: copy.itemID, mediaSourceID: copy.sources.first?.id))
            var request = URLRequest(url: url)
            request.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            #expect(status == 206 || status == 200)
            #expect(!data.isEmpty)
            #expect(!copy.sources.isEmpty)
            #expect((copy.runtime ?? 0) > 0)
        }
    }

    @Test func theNextEpisodeIsFoundOnAnotherServer() async throws {
        let core = try await VMCore()
        defer { Task { await core.cleanUp() } }
        let shows = await core.library.shows()

        // An episode whose follower is on a server that does not hold it.
        var found: (show: ShowEntry, watched: EpisodeEntry, next: EpisodeEntry)?
        for show in shows where found == nil {
            for episode in show.regularEpisodes {
                guard let number = episode.episode.number, let next = show.episode(after: number),
                      !next.episode.remoteIDs.isSubset(of: episode.episode.remoteIDs)
                else { continue }
                found = (show, episode, next)
                break
            }
        }
        let (show, watched, expected) = try #require(found)

        let history = WatchHistoryStore(file: nil)
        #expect(await history.nextEpisode(in: show)?.kind == .start)
        let copy = try #require(watched.nearestCopy)
        await history.record(position: (copy.runtime ?? 100) * 0.95, duration: copy.runtime ?? 100, for: watched.id)

        let next = try #require(await history.nextEpisode(in: show))
        #expect(next.kind == .next)
        #expect(next.episode.id == expected.id)
        #expect(next.episode.isPlayable)

        // With the watched episode's servers away it still plays, from one
        // that never held the watched one.
        var snapshot = await core.health.snapshot
        for id in watched.episode.remoteIDs { snapshot[id] = .offline(lastSeen: Date()) }
        let later = try #require(await history.nextEpisode(in: ShowEntry(show: show.show, health: snapshot)))
        #expect(later.episode.id == expected.id)
        #expect(later.episode.isPlayable)
        #expect(later.episode.nearestCopy.map { !watched.episode.remoteIDs.contains($0.remoteID) } == true)

        // The copy to carry on with after a failure comes from the library.
        let failed: Set = [try #require(expected.nearestCopy).id]
        let other = await core.library.nextCopy(for: expected.id, in: show.id, afterFailureOf: failed)
        #expect(other.map { !failed.contains($0.id) } ?? (expected.episode.copies.count == 1))
    }

    @Test func episodeHistoryIsReadWithoutWritingAnything() async throws {
        let core = try await VMCore()
        defer { Task { await core.cleanUp() } }
        let shows = await core.library.shows()

        let history = WatchHistoryStore(file: nil)
        let importer = WatchHistoryImporter(store: core.store, history: history)
        let outcome = await importer.importAgain()
        #expect(outcome.failed.isEmpty)
        for remote in core.remotes {
            #expect(await history.hasImported(from: remote.id))
            #expect(await history.hasImportedShows(from: remote.id))
        }

        // Whatever the account watched there is saved as imported, and
        // every episode's entry belongs to an episode of the merged catalog.
        let entries = await history.entries
        #expect(entries.allSatisfy { $0.origin == .imported })
        for entry in entries {
            guard let (showID, _) = entry.id.episode else { continue }
            let show = try #require(shows.first { $0.show.allIDs.contains(showID) })
            #expect(show.episode(for: entry.id) != nil)
        }

        // Reading the states directly agrees with what was imported.
        var watched = 0
        for remote in core.remotes {
            let states = try await ShowFetcher.playStates(from: core.store.connection(for: remote.id))
            watched += states.count
            #expect(states.allSatisfy { $0.isPlayed || $0.position > 0 })
        }
        let imported = entries.filter { $0.id.episode != nil }
        if watched == 0 { #expect(imported.isEmpty) }
    }
}
