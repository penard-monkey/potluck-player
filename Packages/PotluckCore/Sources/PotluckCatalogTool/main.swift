// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

// potluck-catalog: lists the merged catalog from the command line: each film
// with its availability, then each show with its seasons, how many episodes
// can be played now and how many each server holds. It wires the core
// together the way the app does, and is the quickest way to watch a server
// go offline and come back.
//
//   swift run --package-path Packages/PotluckCore potluck-catalog
//   swift run --package-path Packages/PotluckCore potluck-catalog --watch
//   swift run --package-path Packages/PotluckCore potluck-catalog --watch 60
//   swift run --package-path Packages/PotluckCore potluck-catalog --remote 127.0.0.1:8196:viewer
//   swift run --package-path Packages/PotluckCore potluck-catalog --stats
//
// --stats prints no titles: for each remote, how long fetching its catalog
// takes (the median of three fetches) and how big the saved file is, then
// counts of what the merged catalog holds. It is safe to run against
// servers whose titles stay out of the repository.
//
// With no --remote it uses the two dev servers and their throwaway viewer
// account (dev/README.md). For any other server give --remote host:port:name
// and put the password in POTLUCK_PASSWORD; it is never taken from the
// command line, where it would end up in the shell history. Logins are kept
// in memory only and signed out at the end.

import CatalogCache
import Foundation
import HealthChecks
import Merging
import Remotes

struct Login {
    var host: String
    var port: Int
    var username: String
    var password: String
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("potluck-catalog: \(message)\n".utf8))
    exit(1)
}

// MARK: Arguments

let environment = ProcessInfo.processInfo.environment
var logins: [Login] = []
var watch = false
var stats = false
var watchSeconds: Int?

var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--watch":
        watch = true
        if let next = arguments.first, let seconds = Int(next) {
            watchSeconds = seconds
            arguments.removeFirst()
        }
    case "--stats":
        stats = true
    case "--remote":
        guard !arguments.isEmpty else { fail("--remote needs host:port:name") }
        let parts = arguments.removeFirst().split(separator: ":").map(String.init)
        guard parts.count == 3, let port = Int(parts[1]) else { fail("--remote needs host:port:name") }
        guard let password = environment["POTLUCK_PASSWORD"] else { fail("set POTLUCK_PASSWORD for --remote") }
        logins.append(Login(host: parts[0], port: port, username: parts[2], password: password))
    default:
        fail("unknown argument \(argument); see the top of Sources/PotluckCatalogTool/main.swift")
    }
}

if logins.isEmpty {
    // The dev servers' throwaway account, which exists on this machine only.
    let viewer = environment["POTLUCK_DEV_VIEWER"] ?? "viewer"
    let password = environment["POTLUCK_DEV_PASSWORD"] ?? "potluck-dev"
    for variable in ["POTLUCK_DEV_PORT_A": 8196, "POTLUCK_DEV_PORT_B": 8296].sorted(by: { $0.value < $1.value }) {
        let port = Int(environment[variable.key] ?? "") ?? variable.value
        logins.append(Login(host: "127.0.0.1", port: port, username: viewer, password: password))
    }
}

// MARK: The core, wired as the app wires it

let directory = FileManager.default.temporaryDirectory.appending(path: "potluck-catalog-\(UUID().uuidString)")
let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: ClientIdentity(name: "potluck-catalog", deviceName: "command line"))
let health = HealthMonitor(store: store, settings: .init(interval: .seconds(2), timeout: .seconds(3)))
let cache = CatalogCache(directory: directory)
let refresher = CatalogRefresher(store: store, health: health, cache: cache)
let library = MergedLibrary(store: store, health: health, cache: cache)

for login in logins {
    do {
        try await store.signIn(host: login.host, port: login.port, username: login.username, password: login.password)
    } catch {
        fail("could not sign in to \(login.host):\(login.port) as \(login.username): \(error)")
    }
}
let remotes = Dictionary(uniqueKeysWithValues: await store.remotes.map { ($0.id, $0) })

// MARK: Printing

let clockFormat = Date.FormatStyle(date: .omitted, time: .standard)

func describe(_ state: RemoteHealth) -> String {
    switch state {
    case .unknown:
        "not checked yet"
    case .online:
        "online"
    case let .reconnecting(since, _):
        "reconnecting since " + since.formatted(clockFormat)
    case let .offline(lastSeen):
        "OFFLINE, last seen " + (lastSeen?.formatted(clockFormat) ?? "never")
    case .needsSignIn:
        "NEEDS SIGN-IN"
    }
}

func name(_ id: RemoteID) -> String {
    remotes[id].map { "\($0.firstAddress)" } ?? id.rawValue
}

/// One show: a line for the show and one for each season, with the episodes
/// each server holds of it.
func render(_ entry: ShowEntry) -> [String] {
    func counts(_ episodes: [EpisodeEntry]) -> String {
        var held: [RemoteID: (count: Int, isOnline: Bool)] = [:]
        for episode in episodes {
            // A server with two files of one episode holds it once.
            var seen: Set<RemoteID> = []
            for status in episode.copies where seen.insert(status.copy.remoteID).inserted {
                held[status.copy.remoteID, default: (0, status.health.isAvailable)].count += 1
            }
        }
        let servers = held.sorted { $0.key < $1.key }
            .map { "\(name($0.key)) \($0.value.count)" + ($0.value.isOnline ? "" : " (off)") }
        return "\(episodes.count) episodes, \(episodes.count(where: \.isPlayable)) playable  (\(servers.joined(separator: ", ")))"
    }

    let show = entry.show
    let title = show.title + (show.year.map { " (\($0))" } ?? "")
    let id = show.id.isShared ? show.id.rawValue : "no IDs"
    let status = entry.isPlayable
        ? "\(entry.playableCount) of \(entry.episodeCount) episodes playable"
        : "UNAVAILABLE, last seen " + (entry.lastSeen?.formatted(clockFormat) ?? "never")
    var lines = ["  \(entry.isPlayable ? "+" : "-") \(title)  [\(id)]  \(status)"]
    for season in entry.seasons {
        let name = season.isSpecials ? "specials" : "season \(season.number)"
        lines.append("      \(season.isPlayable ? "+" : "-") \(name): \(counts(season.episodes))")
    }
    if !entry.unnumbered.isEmpty {
        lines.append("      \(entry.unnumbered.contains(where: \.isPlayable) ? "+" : "-") no number: \(counts(entry.unnumbered))")
    }
    return lines
}

/// The catalog as text. Response times are left out of the film lines, so
/// the text only changes when something a screen would show changes.
func render(_ entries: [LibraryEntry], _ shows: [ShowEntry], _ snapshot: HealthSnapshot) -> String {
    var lines: [String] = []
    for id in remotes.keys.sorted() {
        lines.append("  remote \(name(id)): \(describe(snapshot[id] ?? .unknown))")
    }
    for entry in entries {
        let title = entry.movie.title + (entry.movie.year.map { " (\($0))" } ?? "")
        let where_ = entry.copies.map { name($0.copy.remoteID) + ($0.health.isAvailable ? "" : " (off)") }.joined(separator: ", ")
        let status = entry.nearestCopy.map { "plays from \(name($0.remoteID))" }
            ?? "UNAVAILABLE, last seen " + (entry.lastSeen?.formatted(clockFormat) ?? "never")
        let id = entry.movie.id.isShared ? entry.movie.id.rawValue : "no IDs"
        lines.append("  \(entry.isPlayable ? "+" : "-") \(title)  [\(id)]  \(status)  (copies: \(where_))")
    }
    if !shows.isEmpty { lines.append("  shows:") }
    for show in shows { lines += render(show) }
    return lines.joined(separator: "\n")
}

func printCatalog(_ entries: [LibraryEntry], _ shows: [ShowEntry]) async {
    let snapshot = await health.snapshot
    let times = remotes.keys.sorted().compactMap { id in
        snapshot[id]?.responseTime.map { "\(name(id)) \(Int(($0.seconds * 1000).rounded())) ms" }
    }
    let episodes = shows.reduce(0) { $0 + $1.episodeCount }
    let playable = shows.reduce(0) { $0 + $1.playableCount }
    print("[\(Date().formatted(clockFormat))] \(entries.count) films, \(entries.filter(\.isPlayable).count) playable; "
        + "\(shows.count) shows, \(episodes) episodes, \(playable) playable"
        + (times.isEmpty ? "" : "  (response: \(times.joined(separator: ", ")))"))
    print(render(entries, shows, snapshot))
    fflush(stdout)
}

// MARK: Measuring

/// Fetches each remote's catalog three times and prints the median time and
/// the size of the saved file, then what the merged catalog holds. No title
/// is printed.
func printStats() async {
    for id in remotes.keys.sorted() {
        guard let connection = try? await store.connection(for: id) else { continue }
        var times: [Double] = []
        var catalog: RemoteCatalog?
        for _ in 0 ..< 3 {
            let start = ContinuousClock.now
            do {
                catalog = try await cache.refresh(from: connection)
            } catch {
                print("  \(name(id)): fetch failed: \(error)")
                break
            }
            let elapsed = ContinuousClock.now - start
            times.append(Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        }
        guard let catalog, !times.isEmpty else { continue }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let size = files
            .filter { $0.lastPathComponent.hasPrefix(String(id.rawValue.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })) }
            .compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
            .reduce(0, +)
        let median = times.sorted()[times.count / 2]
        let episodes = catalog.shows.reduce(0) { $0 + $1.episodes.count }
        print("  \(name(id)): \(catalog.movies.count) films, \(catalog.shows.count) shows, \(episodes) episodes; "
            + "fetch \(String(format: "%.2f", median)) s (\(times.map { String(format: "%.2f", $0) }.joined(separator: ", "))); "
            + "cache \(size / 1024) KiB")
    }
    let index = await library.index()
    let films = index.movies.map(\.movie)
    let series = index.shows.map(\.show)
    let metadata = films.map(\.metadata) + series.map(\.metadata)
    func share(_ count: Int) -> String { "\(count)/\(metadata.count)" }
    let people = Set(metadata.flatMap(\.people).map(\.id))
    let credits = metadata.reduce(0) { $0 + $1.people.count }
    let pictured = metadata.flatMap(\.people).filter { $0.copies.contains { $0.imageTag != nil } }.count
    let multiServer = metadata.flatMap(\.people).filter { Set($0.copies.map(\.remoteID)).count > 1 }.count
    let ratings = Dictionary(grouping: metadata.compactMap(\.officialRating), by: { $0 }).mapValues(\.count)
    print("  merged: \(films.count) films, \(series.count) shows")
    print("  genres: \(index.genres.count) (\(index.genres.map { "\($0.movieCount)+\($0.showCount)" }.joined(separator: " ")))")
    print("  with genres \(share(metadata.count { !$0.genres.isEmpty })), studios \(share(metadata.count { !$0.studios.isEmpty })), "
        + "tags \(share(metadata.count { !$0.tags.isEmpty })), age rating \(share(metadata.count { $0.officialRating != nil })), "
        + "community \(share(metadata.count { $0.communityRating != nil })), critic \(share(metadata.count { $0.criticRating != nil })), "
        + "added \(share(metadata.count { $0.dateAdded != nil })), released \(share(metadata.count { $0.releaseDate != nil }))")
    print("  people: \(people.count) distinct (name+kind), \(credits) credits, \(pictured) with a picture, \(multiServer) on several servers")
    print("  age ratings: \(ratings.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
    print("  pictures: \(films.count { $0.video.has4K }) films 4K, \(films.count { $0.video.hasHDR }) HDR, \(films.count { $0.video.width == nil }) unknown")
    print("  collections: \(index.collections.count) (\(index.collections.filter { $0.collection.name == nil }.count) unnamed), "
        + "members \(index.collections.map { "\($0.movies.count)+\($0.shows.count)" }.joined(separator: " "))")
    // Where the copies of one title disagree, which is what the merge rules
    // settle.
    let shared = films.filter { $0.copies.count > 1 }.map { $0.copies.map(\.metadata) }
        + series.filter { $0.copies.count > 1 }.map { $0.copies.map(\.metadata) }
    func differ<T: Hashable>(_ value: (CatalogMetadata) -> T) -> Int {
        shared.count { Set($0.map(value)).count > 1 }
    }
    let day = Date.FormatStyle(date: .numeric, time: .omitted, timeZone: TimeZone(identifier: "UTC")!)
    print("  on several servers: \(shared.count); differing in genres \(differ { Set($0.genres.map { MatchName($0) }) }), "
        + "people \(differ { Set($0.people.map { MergedPerson.ID(name: MatchName($0.name), kind: $0.kind) }) }), "
        + "age rating \(differ(\.officialRating)), community \(differ(\.communityRating)), "
        + "release day \(differ { $0.releaseDate?.formatted(day) }), date added \(differ(\.dateAdded))")
    let newest = series.compactMap(\.latestEpisodeAdded).count
    print("  shows with a newest-episode date: \(newest)/\(series.count)")
    fflush(stdout)
}

// MARK: Running

if stats {
    await health.checkAll()
    await printStats()
} else if watch {
    await health.start()
    await refresher.start()
    let printing = Task {
        var last = ""
        for await entries in library.updates() {
            let shows = await library.shows()
            let text = await render(entries, shows, health.snapshot)
            guard text != last else { continue }
            last = text
            await printCatalog(entries, shows)
        }
    }
    if let watchSeconds {
        try? await Task.sleep(for: .seconds(watchSeconds))
    } else {
        // Until interrupted. The logins are in memory and the tokens are
        // left to expire on the dev servers.
        while true { try? await Task.sleep(for: .seconds(3600)) }
    }
    printing.cancel()
    await health.stop()
    await refresher.stop()
} else {
    await health.checkAll()
    await refresher.refreshAll()
    await printCatalog(await library.entries(), await library.shows())
}

for id in remotes.keys { try? await store.signOut(id) }
try? FileManager.default.removeItem(at: directory)
