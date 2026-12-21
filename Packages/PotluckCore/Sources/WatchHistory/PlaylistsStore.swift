// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import Remotes

/// What changed in the cloud, or is to be sent to it.
public struct PlaylistChanges: Sendable, Equatable {
    public var playlists: [Playlist]
    public var items: [PlaylistItem]

    public init(playlists: [Playlist] = [], items: [PlaylistItem] = []) {
        self.playlists = playlists
        self.items = items
    }

    public var isEmpty: Bool { playlists.isEmpty && items.isEmpty }
}

/// Where playlists are synced to. The app uses `CloudKitPlaylistsSync`.
public protocol PlaylistsSync: Sendable {
    /// What changed in the cloud since the last call.
    func fetchChanges() async throws -> PlaylistChanges
    /// Saves playlists and items to the cloud, replacing what is there.
    func upload(_ changes: PlaylistChanges) async throws
}

/// Every playlist and what each holds, as screens read it.
public struct PlaylistsSnapshot: Sendable, Equatable {
    /// The playlists, deleted ones left out, in the person's order.
    public var playlists: [Playlist]
    /// What each holds, removed items left out, in the playlist's order.
    public var items: [PlaylistID: [PlaylistItemID]]

    public init(playlists: [Playlist] = [], items: [PlaylistID: [PlaylistItemID]] = [:]) {
        self.playlists = playlists
        self.items = items
    }

    public func items(in playlist: PlaylistID) -> [PlaylistItemID] { items[playlist] ?? [] }
}

/// The person's playlists: saved on the device and synced through iCloud,
/// like favourites.
///
/// The app owns them. None is imported from a server's own playlists and
/// nothing is ever written to a server. A playlist and each item in it are
/// settled apart, the most recent change winning (`Playlist.winner`,
/// `PlaylistItem.winner`), so two devices adding to one playlist both
/// keep what they added. Deleting a playlist and taking an item out are
/// kept as marks, so they sync. Order is a position per playlist and per
/// item: a move changes only what moved.
public actor PlaylistsStore {
    private struct File: Codable {
        var version = 1
        var playlists: [Playlist]
        var items: [PlaylistItem]
        /// Changed here and not in the cloud yet.
        var pendingPlaylists: [PlaylistID]
        var pendingItems: [PlaylistItem.Key]
    }

    private let file: URL?
    private let sync: (any PlaylistsSync)?
    private let now: @Sendable () -> Date
    private var playlists: [PlaylistID: Playlist] = [:]
    private var items: [PlaylistItem.Key: PlaylistItem] = [:]
    private var pendingPlaylists: Set<PlaylistID> = []
    private var pendingItems: Set<PlaylistItem.Key> = []
    private let changes = Broadcast<PlaylistsSnapshot>()

    /// `file` is where playlists are kept on the device; nil keeps them in
    /// memory only. `sync` is where they are synced to; nil means none.
    public init(file: URL?, sync: (any PlaylistsSync)? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.file = file
        self.sync = sync
        self.now = now
        if let file, let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode(File.self, from: data), decoded.version == 1
        {
            playlists = Dictionary(decoded.playlists.map { ($0.id, $0) }, uniquingKeysWith: Playlist.winner)
            items = Dictionary(decoded.items.map { ($0.id, $0) }, uniquingKeysWith: PlaylistItem.winner)
            pendingPlaylists = Set(decoded.pendingPlaylists)
            pendingItems = Set(decoded.pendingItems)
        }
    }

    // MARK: Reading

    public var snapshot: PlaylistsSnapshot {
        let shown = playlists.values.filter { !$0.isDeleted }.sorted(by: Self.inOrder)
        let ids = Set(shown.map(\.id))
        var contents: [PlaylistID: [PlaylistItem]] = [:]
        for item in items.values where !item.isRemoved && ids.contains(item.playlist) {
            contents[item.playlist, default: []].append(item)
        }
        return PlaylistsSnapshot(
            playlists: shown,
            items: contents.mapValues { $0.sorted(by: Self.inOrder).map(\.item) }
        )
    }

    /// Every playlist, deleted ones included.
    public var allPlaylists: [Playlist] { playlists.values.sorted { $0.id < $1.id } }

    /// Every item, removed ones included.
    public var allItems: [PlaylistItem] { items.values.sorted { $0.id < $1.id } }

    /// The snapshot now, then again each time anything changes, here or
    /// through syncing.
    public func updates() -> AsyncStream<PlaylistsSnapshot> {
        changes.stream(startingWith: snapshot)
    }

    // MARK: Playlists

    /// Makes a playlist, after the others. Returns its ID.
    @discardableResult
    public func create(named name: String) -> PlaylistID {
        let id = PlaylistID.make()
        let last = playlists.values.filter { !$0.isDeleted }.map(\.position).max() ?? 0
        put(Playlist(id: id, name: name, position: last + 1, updatedAt: now()))
        changed()
        return id
    }

    public func rename(_ id: PlaylistID, to name: String) {
        guard var playlist = playlists[id], !playlist.isDeleted, playlist.name != name else { return }
        playlist.name = name
        playlist.updatedAt = now()
        put(playlist)
        changed()
    }

    public func delete(_ id: PlaylistID) {
        guard var playlist = playlists[id], !playlist.isDeleted else { return }
        playlist.isDeleted = true
        playlist.updatedAt = now()
        put(playlist)
        changed()
    }

    /// Puts the playlists in this order. Those left out keep their place
    /// after the ones given.
    public func reorderPlaylists(_ order: [PlaylistID]) {
        let current = snapshot.playlists.map(\.id)
        let wanted = order.filter(current.contains) + current.filter { !order.contains($0) }
        let positions = Self.positions(for: wanted, current: playlists.mapValues(\.position))
        let date = now()
        for (id, position) in zip(wanted, positions) where playlists[id]!.position != position {
            playlists[id]!.position = position
            playlists[id]!.updatedAt = date
            pendingPlaylists.insert(id)
        }
        changed()
    }

    // MARK: Items

    /// Adds a title at the end of a playlist. `ids` are every name of the
    /// title, the one to save under first; nothing changes when the
    /// playlist already holds it under any of them.
    public func add(_ ids: [PlaylistItemID], to playlist: PlaylistID) {
        guard let first = ids.first, playlists[playlist]?.isDeleted == false,
              !ids.contains(where: { contains($0, in: playlist) })
        else { return }
        let last = items.values.filter { $0.playlist == playlist && !$0.isRemoved }.map(\.position).max() ?? 0
        put(PlaylistItem(playlist: playlist, item: first, position: last + 1, updatedAt: now()))
        changed()
    }

    /// Takes a title out of a playlist, under every name it is kept under.
    public func remove(_ ids: [PlaylistItemID], from playlist: PlaylistID) {
        let date = now()
        var any = false
        for id in ids {
            let key = PlaylistItem.Key(playlist: playlist, item: id)
            guard var item = items[key], !item.isRemoved else { continue }
            item.isRemoved = true
            item.updatedAt = date
            put(item)
            any = true
        }
        guard any else { return }
        changed()
    }

    /// True when the playlist holds the title under this name.
    public func contains(_ id: PlaylistItemID, in playlist: PlaylistID) -> Bool {
        items[PlaylistItem.Key(playlist: playlist, item: id)].map { !$0.isRemoved } ?? false
    }

    /// Puts a playlist's items in this order. Only items whose place moved
    /// change; those left out keep their place after the ones given.
    public func reorder(_ order: [PlaylistItemID], in playlist: PlaylistID) {
        let current = snapshot.items(in: playlist)
        let wanted = order.filter(current.contains) + current.filter { !order.contains($0) }
        var old: [PlaylistItemID: Double] = [:]
        for id in current { old[id] = items[PlaylistItem.Key(playlist: playlist, item: id)]?.position ?? 0 }
        let positions = Self.positions(for: wanted, current: old)
        let date = now()
        var any = false
        for (id, position) in zip(wanted, positions) {
            let key = PlaylistItem.Key(playlist: playlist, item: id)
            guard var item = items[key], item.position != position else { continue }
            item.position = position
            item.updatedAt = date
            put(item)
            any = true
        }
        guard any else { return }
        changed()
    }

    /// Positions for `wanted`, a new order of items whose positions now
    /// are `current`, changing as few as it can: the longest run that
    /// keeps its order stays put, and every other item gets a position
    /// between its new neighbours. When there is no room left between two,
    /// every item is numbered again from 1.
    static func positions<ID: Hashable>(for wanted: [ID], current: [ID: Double]) -> [Double] {
        let old = wanted.map { current[$0] ?? 0 }
        let kept = longestIncreasingRun(old)
        var result = [Double?](repeating: nil, count: wanted.count)
        for index in kept { result[index] = old[index] }
        var index = 0
        while index < wanted.count {
            guard result[index] == nil else {
                index += 1
                continue
            }
            // A gap of items to place, from `index` up to the next kept one.
            var end = index
            while end < wanted.count, result[end] == nil { end += 1 }
            let count = Double(end - index)
            let lower = index > 0 ? result[index - 1] : nil
            let upper = end < wanted.count ? result[end] : nil
            for offset in 0 ..< (end - index) {
                let step = Double(offset + 1)
                result[index + offset] = switch (lower, upper) {
                case let (lower?, upper?): lower + (upper - lower) * step / (count + 1)
                case let (lower?, nil): lower + step
                case let (nil, upper?): upper - (count + 1 - step)
                case (nil, nil): step
                }
            }
            index = end
        }
        let positions = result.map { $0 ?? 0 }
        let roomy = zip(positions, positions.dropFirst()).allSatisfy { $1 - $0 > 1e-9 }
        return roomy ? positions : wanted.indices.map { Double($0 + 1) }
    }

    /// The indices of the longest strictly increasing run in `values`,
    /// not necessarily next to each other, the earliest such run on a tie.
    static func longestIncreasingRun(_ values: [Double]) -> [Int] {
        guard !values.isEmpty else { return [] }
        var length = [Int](repeating: 1, count: values.count)
        var previous = [Int?](repeating: nil, count: values.count)
        for i in values.indices {
            for j in 0 ..< i where values[j] < values[i] && length[j] + 1 > length[i] {
                length[i] = length[j] + 1
                previous[i] = j
            }
        }
        var index: Int? = length.indices.max { length[$0] < length[$1] || (length[$0] == length[$1] && $0 > $1) }
        var run: [Int] = []
        while let current = index {
            run.append(current)
            index = previous[current]
        }
        return run.reversed()
    }

    // MARK: Syncing

    /// Takes in what another device changed; for each playlist and item
    /// the most recent change wins. Returns true when anything changed
    /// here.
    @discardableResult
    public func merge(_ incoming: PlaylistChanges) -> Bool {
        var any = false
        for playlist in incoming.playlists {
            let mine = playlists[playlist.id]
            let winner = mine.map { Playlist.winner($0, playlist) } ?? playlist
            if winner == playlist { pendingPlaylists.remove(playlist.id) }
            if winner != mine {
                playlists[playlist.id] = winner
                any = true
            }
        }
        for item in incoming.items {
            let mine = items[item.id]
            let winner = mine.map { PlaylistItem.winner($0, item) } ?? item
            if winner == item { pendingItems.remove(item.id) }
            if winner != mine {
                items[item.id] = winner
                any = true
            }
        }
        save()
        if any { changes.send(snapshot) }
        return any
    }

    /// Syncs with the cloud: takes in what changed there, then sends what
    /// changed here. Does nothing when the store has no sync.
    public func synchronize() async throws {
        guard let sync else { return }
        merge(try await sync.fetchChanges())

        let outgoing = PlaylistChanges(
            playlists: pendingPlaylists.sorted().compactMap { playlists[$0] },
            items: pendingItems.sorted().compactMap { items[$0] }
        )
        guard !outgoing.isEmpty else { return }
        try await sync.upload(outgoing)
        // Only what was sent is settled; anything changed during the
        // upload stays pending for the next sync.
        for playlist in outgoing.playlists where playlists[playlist.id] == playlist {
            pendingPlaylists.remove(playlist.id)
        }
        for item in outgoing.items where items[item.id] == item {
            pendingItems.remove(item.id)
        }
        save()
    }

    // MARK: Helpers

    private func put(_ playlist: Playlist) {
        playlists[playlist.id] = playlist
        pendingPlaylists.insert(playlist.id)
    }

    private func put(_ item: PlaylistItem) {
        items[item.id] = item
        pendingItems.insert(item.id)
    }

    private func changed() {
        save()
        changes.send(snapshot)
    }

    private static func inOrder(_ a: Playlist, _ b: Playlist) -> Bool {
        (a.position, a.id) < (b.position, b.id)
    }

    private static func inOrder(_ a: PlaylistItem, _ b: PlaylistItem) -> Bool {
        (a.position, a.item) < (b.position, b.item)
    }

    private func save() {
        guard let file else { return }
        let contents = File(
            playlists: allPlaylists, items: allItems,
            pendingPlaylists: pendingPlaylists.sorted(), pendingItems: pendingItems.sorted()
        )
        guard let data = try? JSONEncoder().encode(contents) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
