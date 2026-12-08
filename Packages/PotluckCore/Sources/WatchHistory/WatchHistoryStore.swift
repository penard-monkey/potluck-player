// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import Remotes

/// Where watch history is synced to. The app uses `CloudKitWatchHistorySync`.
public protocol WatchHistorySync: Sendable {
    /// The entries changed in the cloud since the last call.
    func fetchChanges() async throws -> [WatchEntry]
    /// Saves entries to the cloud, replacing what is there.
    func upload(_ entries: [WatchEntry]) async throws
}

/// The app's watch history: saved on the device and synced through iCloud.
///
/// The app owns it. Nothing is ever written to a server's own played state.
/// A server's played state is read only by `WatchHistoryImporter`, whose
/// entries fill gaps and never replace one the app recorded: see
/// `WatchEntry.winner`.
public actor WatchHistoryStore {
    private struct File: Codable {
        var version = 1
        var entries: [WatchEntry]
        /// Entries changed here that the cloud does not have yet.
        var pending: [MovieID]
        /// The remotes whose history was imported, and when. Missing in
        /// files saved before importing existed.
        var imports: [String: Date]?
        var pendingImports: [String]?
    }

    private let file: URL?
    private let sync: (any WatchHistorySync)?
    private let now: @Sendable () -> Date
    private var saved: [MovieID: WatchEntry] = [:]
    private var pending: Set<MovieID> = []
    private var imports: [RemoteID: Date] = [:]
    private var pendingImports: Set<RemoteID> = []
    private let changes = Broadcast<[WatchEntry]>()

    /// `file` is where history is kept on the device; nil keeps it in memory
    /// only. `sync` is where it is synced to; nil means no syncing.
    public init(file: URL?, sync: (any WatchHistorySync)? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.file = file
        self.sync = sync
        self.now = now
        if let file, let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode(File.self, from: data), decoded.version == 1
        {
            saved = Dictionary(decoded.entries.map { ($0.id, $0) }, uniquingKeysWith: WatchEntry.winner)
            pending = Set(decoded.pending)
            for (id, date) in decoded.imports ?? [:] { imports[RemoteID(rawValue: id)] = date }
            pendingImports = Set((decoded.pendingImports ?? []).map(RemoteID.init(rawValue:)))
        }
    }

    // MARK: Reading

    /// Every entry, most recently changed first.
    public var entries: [WatchEntry] {
        saved.values.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
    }

    /// The entry for a film, looked up under every ID the film is known by.
    /// When more than one is found, `WatchEntry.winner` chooses.
    public func entry(for movie: MergedMovie) -> WatchEntry? {
        entry(for: movie.allIDs)
    }

    public func entry(for ids: [MovieID]) -> WatchEntry? {
        ids.compactMap { saved[$0] }.reduce(nil) { best, entry in
            best.map { WatchEntry.winner($0, entry) } ?? entry
        }
    }

    /// The entries now, then again each time one changes, here or through
    /// syncing.
    public func updates() -> AsyncStream<[WatchEntry]> {
        changes.stream(startingWith: entries)
    }

    // MARK: Changing

    /// Remembers where playback of a film has got to.
    ///
    /// Past nine tenths of the film it counts as played, and the next play
    /// starts from the beginning.
    @discardableResult
    public func record(position: TimeInterval, duration: TimeInterval?, for id: MovieID) -> WatchEntry {
        let previous = saved[id]
        let length = duration ?? previous?.duration
        var entry = WatchEntry(
            id: id,
            position: max(0, position),
            duration: length,
            isPlayed: previous?.isPlayed ?? false,
            updatedAt: now()
        )
        if let length, length > 0, position >= length * WatchEntry.playedFraction {
            entry.isPlayed = true
            entry.position = 0
        }
        store(entry)
        return entry
    }

    /// Marks a film played or unplayed. Either way the next play starts from
    /// the beginning.
    @discardableResult
    public func setPlayed(_ isPlayed: Bool, for id: MovieID) -> WatchEntry {
        let entry = WatchEntry(id: id, position: 0, duration: saved[id]?.duration, isPlayed: isPlayed, updatedAt: now())
        store(entry)
        return entry
    }

    private func store(_ entry: WatchEntry) {
        saved[entry.id] = entry
        pending.insert(entry.id)
        save()
        changes.send(entries)
    }

    // MARK: Importing

    /// Adds entries read from a server's own played state, where the app has
    /// none of its own. Returns the entries that changed here.
    ///
    /// An entry is left out when the app recorded one for the film, under
    /// the entry's ID or any of `otherIDs[id]`, the film's other IDs. Against
    /// an entry imported earlier, the most recent activity wins.
    @discardableResult
    public func fillGaps(with imported: [WatchEntry], otherIDs: [MovieID: [MovieID]] = [:]) -> [WatchEntry] {
        var changed: [WatchEntry] = []
        for var entry in imported where entry.markedRemote == nil {
            entry.origin = .imported
            let ids = [entry.id] + (otherIDs[entry.id] ?? [])
            if ids.contains(where: { saved[$0]?.origin == .app }) { continue }
            if let mine = saved[entry.id], WatchEntry.winner(mine, entry) == mine { continue }
            saved[entry.id] = entry
            pending.insert(entry.id)
            changed.append(entry)
        }
        if !changed.isEmpty {
            save()
            changes.send(entries)
        }
        return changed
    }

    /// The remotes whose history has been imported, on this device or on
    /// another one that has synced since.
    public var importedRemotes: Set<RemoteID> { Set(imports.keys) }

    public func hasImported(from id: RemoteID) -> Bool {
        imports[id] != nil
    }

    /// Remembers that a remote's history was imported, here and, after the
    /// next sync, on the person's other devices. It stays remembered when
    /// the remote is signed out and added again.
    public func markImported(from id: RemoteID) {
        guard imports[id] == nil else { return }
        imports[id] = now()
        pendingImports.insert(id)
        save()
    }

    // MARK: Syncing

    /// Takes in entries from another device. For each film
    /// `WatchEntry.winner` chooses: an entry the app recorded over an
    /// imported one, else the most recent update. Returns the entries that
    /// changed here.
    @discardableResult
    public func merge(_ incoming: [WatchEntry]) -> [WatchEntry] {
        var changed: [WatchEntry] = []
        for entry in incoming {
            if let remote = entry.markedRemote {
                // Another device imported this remote's history. The earlier
                // date is kept so every device ends up with the same one.
                if imports[remote].map({ entry.updatedAt <= $0 }) ?? true {
                    imports[remote] = entry.updatedAt
                    pendingImports.remove(remote)
                }
                continue
            }
            guard let mine = saved[entry.id] else {
                saved[entry.id] = entry
                changed.append(entry)
                continue
            }
            let winner = WatchEntry.winner(mine, entry)
            if winner == entry {
                // The cloud's version stands, so there is nothing to send.
                pending.remove(entry.id)
            }
            if winner != mine {
                saved[entry.id] = winner
                changed.append(winner)
            }
        }
        save()
        if !changed.isEmpty { changes.send(entries) }
        return changed
    }

    /// Syncs with the cloud: takes in what changed there, then sends what
    /// changed here. Does nothing when the store has no sync.
    ///
    /// A film changed on two devices between two syncs is settled when each
    /// takes in the other's version: the same entry wins on both.
    public func synchronize() async throws {
        guard let sync else { return }
        merge(try await sync.fetchChanges())

        let outgoing = pending.compactMap { saved[$0] }
        let markers = pendingImports.compactMap { id in imports[id].map { WatchEntry.importMarker(for: id, at: $0) } }
        guard !outgoing.isEmpty || !markers.isEmpty else { return }
        try await sync.upload(outgoing + markers)
        // Only what was sent is settled; an entry changed during the upload
        // stays pending for the next sync.
        for entry in outgoing where saved[entry.id] == entry {
            pending.remove(entry.id)
        }
        for marker in markers {
            if let id = marker.markedRemote { pendingImports.remove(id) }
        }
        save()
    }

    private func save() {
        guard let file else { return }
        let contents = File(
            entries: saved.values.sorted { $0.id < $1.id },
            pending: pending.sorted(),
            imports: Dictionary(uniqueKeysWithValues: imports.map { ($0.key.rawValue, $0.value) }),
            pendingImports: pendingImports.map(\.rawValue).sorted()
        )
        guard let data = try? JSONEncoder().encode(contents) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
