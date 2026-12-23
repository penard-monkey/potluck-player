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

/// The app's watch history, of films and of episodes: saved on the device
/// and synced through iCloud.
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
        /// The same for the remotes' episodes. Missing in files saved
        /// before the app knew shows.
        var showImports: [String: Date]?
        var pendingShowImports: [String]?
    }

    private let file: URL?
    private let sync: (any WatchHistorySync)?
    private let now: @Sendable () -> Date
    private var saved: [MovieID: WatchEntry] = [:]
    private var pending: Set<MovieID> = []
    private typealias Part = WatchEntry.ImportedPart
    private var imports: [Part: [RemoteID: Date]] = [:]
    private var pendingImports: [Part: Set<RemoteID>] = [:]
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
            for (id, date) in decoded.imports ?? [:] { imports[.films, default: [:]][RemoteID(rawValue: id)] = date }
            for (id, date) in decoded.showImports ?? [:] { imports[.shows, default: [:]][RemoteID(rawValue: id)] = date }
            pendingImports[.films] = Set((decoded.pendingImports ?? []).map(RemoteID.init(rawValue:)))
            pendingImports[.shows] = Set((decoded.pendingShowImports ?? []).map(RemoteID.init(rawValue:)))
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

    /// The entry for an episode, looked up under every ID of its show.
    public func entry(for episode: MergedEpisode) -> WatchEntry? {
        entry(for: episode.allIDs)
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
    /// starts from the beginning. One played before stays played, also when
    /// that was kept under another of its IDs (`otherIDs`).
    @discardableResult
    public func record(
        position: TimeInterval, duration: TimeInterval?, for id: MovieID, otherIDs: [MovieID] = []
    ) -> WatchEntry {
        let previous = entry(for: [id] + otherIDs)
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

    /// Marks several episodes played or unplayed at once: a season, a whole
    /// show, or the episodes of one file.
    @discardableResult
    public func setPlayed(_ isPlayed: Bool, for ids: [MovieID]) -> [WatchEntry] {
        guard !ids.isEmpty else { return [] }
        let date = now()
        let entries = ids.map {
            WatchEntry(id: $0, position: 0, duration: saved[$0]?.duration, isPlayed: isPlayed, updatedAt: date)
        }
        for entry in entries {
            saved[entry.id] = entry
            pending.insert(entry.id)
        }
        save()
        changes.send(self.entries)
        return entries
    }

    /// Remembers where playback of an episode's file has got to.
    ///
    /// `ids` are the history IDs of every episode in the file, the one being
    /// played first (`MergedEpisode.historyIDs(playing:)`). The position is
    /// kept under the first. Once the file counts as played, every episode
    /// in it does, and none keeps a place in it. `otherIDs` are the first
    /// one's own, as for a film.
    @discardableResult
    public func record(
        position: TimeInterval, duration: TimeInterval?, forEpisodes ids: [MovieID], otherIDs: [MovieID] = []
    ) -> WatchEntry? {
        guard let first = ids.first else { return nil }
        let entry = record(position: position, duration: duration, for: first, otherIDs: otherIDs)
        // Only at its end: played before and started again, or partway
        // through, says nothing of the rest.
        if entry.isPlayed, entry.position == 0, position > 0 {
            let rest = ids.dropFirst().filter {
                saved[$0]?.isPlayed != true || saved[$0]?.origin != .app || saved[$0]?.position != 0
            }
            setPlayed(true, for: Array(rest))
        }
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

    /// The remotes whose films' history has been imported, on this device
    /// or on another one that has synced since.
    public var importedRemotes: Set<RemoteID> { Set((imports[.films] ?? [:]).keys) }

    /// The remotes whose episodes' history has been imported.
    public var importedShowRemotes: Set<RemoteID> { Set((imports[.shows] ?? [:]).keys) }

    public func hasImported(from id: RemoteID) -> Bool {
        imports[.films]?[id] != nil
    }

    public func hasImportedShows(from id: RemoteID) -> Bool {
        imports[.shows]?[id] != nil
    }

    /// Remembers that a remote's films' history was imported, here and,
    /// after the next sync, on the person's other devices. It stays
    /// remembered when the remote is signed out and added again.
    public func markImported(from id: RemoteID) {
        mark(.films, from: id)
    }

    /// The same for a remote's episodes.
    public func markShowsImported(from id: RemoteID) {
        mark(.shows, from: id)
    }

    private func mark(_ part: Part, from id: RemoteID) {
        guard imports[part]?[id] == nil else { return }
        imports[part, default: [:]][id] = now()
        pendingImports[part, default: []].insert(id)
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
            if let (remote, part) = entry.importMark {
                // Another device imported this remote's history. The earlier
                // date is kept so every device ends up with the same one.
                if imports[part]?[remote].map({ entry.updatedAt <= $0 }) ?? true {
                    imports[part, default: [:]][remote] = entry.updatedAt
                    pendingImports[part]?.remove(remote)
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
        let markers = pendingImports.flatMap { part, ids in
            ids.compactMap { id in imports[part]?[id].map { WatchEntry.importMarker(for: id, part: part, at: $0) } }
        }
        guard !outgoing.isEmpty || !markers.isEmpty else { return }
        try await sync.upload(outgoing + markers)
        // Only what was sent is settled; an entry changed during the upload
        // stays pending for the next sync.
        for entry in outgoing where saved[entry.id] == entry {
            pending.remove(entry.id)
        }
        for marker in markers {
            if let (id, part) = marker.importMark { pendingImports[part]?.remove(id) }
        }
        save()
    }

    private func save() {
        guard let file else { return }
        let contents = File(
            entries: saved.values.sorted { $0.id < $1.id },
            pending: pending.sorted(),
            imports: dates(.films),
            pendingImports: (pendingImports[.films] ?? []).map(\.rawValue).sorted(),
            showImports: dates(.shows),
            pendingShowImports: (pendingImports[.shows] ?? []).map(\.rawValue).sorted()
        )
        guard let data = try? JSONEncoder().encode(contents) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    private func dates(_ part: Part) -> [String: Date] {
        Dictionary(uniqueKeysWithValues: (imports[part] ?? [:]).map { ($0.key.rawValue, $0.value) })
    }
}
