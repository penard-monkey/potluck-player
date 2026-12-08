// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

// potluck-catalog: lists the merged catalog from the command line, with each
// film's availability. It wires the core together the way the app does, and
// is the quickest way to watch a server go offline and come back.
//
//   swift run --package-path Packages/PotluckCore potluck-catalog
//   swift run --package-path Packages/PotluckCore potluck-catalog --watch
//   swift run --package-path Packages/PotluckCore potluck-catalog --watch 60
//   swift run --package-path Packages/PotluckCore potluck-catalog --remote 127.0.0.1:8196:viewer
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
    case let .offline(lastSeen):
        "OFFLINE, last seen " + (lastSeen?.formatted(clockFormat) ?? "never")
    case .needsSignIn:
        "NEEDS SIGN-IN"
    }
}

func name(_ id: RemoteID) -> String {
    remotes[id].map { "\($0.address)" } ?? id.rawValue
}

/// The catalog as text. Response times are left out of the film lines, so
/// the text only changes when something a screen would show changes.
func render(_ entries: [LibraryEntry], _ snapshot: HealthSnapshot) -> String {
    var lines: [String] = []
    for id in remotes.keys.sorted() {
        lines.append("  remote \(name(id)): \(describe(snapshot[id] ?? .unknown))")
    }
    for entry in entries {
        let title = entry.movie.title + (entry.movie.year.map { " (\($0))" } ?? "")
        let where_ = entry.copies.map { name($0.copy.remoteID) + ($0.health.isOnline ? "" : " (off)") }.joined(separator: ", ")
        let status = entry.nearestCopy.map { "plays from \(name($0.remoteID))" }
            ?? "UNAVAILABLE, last seen " + (entry.lastSeen?.formatted(clockFormat) ?? "never")
        let id = entry.movie.id.isShared ? entry.movie.id.rawValue : "no IDs"
        lines.append("  \(entry.isPlayable ? "+" : "-") \(title)  [\(id)]  \(status)  (copies: \(where_))")
    }
    return lines.joined(separator: "\n")
}

func printCatalog(_ entries: [LibraryEntry]) async {
    let snapshot = await health.snapshot
    let times = remotes.keys.sorted().compactMap { id in
        snapshot[id]?.responseTime.map { "\(name(id)) \(Int(($0.seconds * 1000).rounded())) ms" }
    }
    print("[\(Date().formatted(clockFormat))] \(entries.count) films, \(entries.filter(\.isPlayable).count) playable"
        + (times.isEmpty ? "" : "  (response: \(times.joined(separator: ", ")))"))
    print(render(entries, snapshot))
    fflush(stdout)
}

// MARK: Running

if watch {
    await health.start()
    await refresher.start()
    let printing = Task {
        var last = ""
        for await entries in library.updates() {
            let text = await render(entries, health.snapshot)
            guard text != last else { continue }
            last = text
            await printCatalog(entries)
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
    await printCatalog(await library.entries())
}

for id in remotes.keys { try? await store.signOut(id) }
try? FileManager.default.removeItem(at: directory)
