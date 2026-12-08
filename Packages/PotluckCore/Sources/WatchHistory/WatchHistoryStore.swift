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
/// The app owns it. Nothing here is read from or written to a server's own
/// played state.
public actor WatchHistoryStore {
    private struct File: Codable {
        var version = 1
        var entries: [WatchEntry]
        /// Entries changed here that the cloud does not have yet.
        var pending: [MovieID]
    }

    private let file: URL?
    private let sync: (any WatchHistorySync)?
    private let now: @Sendable () -> Date
    private var saved: [MovieID: WatchEntry] = [:]
    private var pending: Set<MovieID> = []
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
        }
    }

    // MARK: Reading

    /// Every entry, most recently changed first.
    public var entries: [WatchEntry] {
        saved.values.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
    }

    /// The entry for a film, looked up under every ID the film is known by.
    /// When more than one is found the most recent wins.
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

    // MARK: Syncing

    /// Takes in entries from another device. For each film the most recent
    /// update wins. Returns the entries that changed here.
    @discardableResult
    public func merge(_ incoming: [WatchEntry]) -> [WatchEntry] {
        var changed: [WatchEntry] = []
        for entry in incoming {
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
    /// takes in the other's version: the most recent update wins on both.
    public func synchronize() async throws {
        guard let sync else { return }
        merge(try await sync.fetchChanges())

        let outgoing = pending.compactMap { saved[$0] }
        guard !outgoing.isEmpty else { return }
        try await sync.upload(outgoing)
        // Only what was sent is settled; an entry changed during the upload
        // stays pending for the next sync.
        for entry in outgoing where saved[entry.id] == entry {
            pending.remove(entry.id)
        }
        save()
    }

    private func save() {
        guard let file else { return }
        let contents = File(entries: saved.values.sorted { $0.id < $1.id }, pending: pending.sorted())
        guard let data = try? JSONEncoder().encode(contents) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
