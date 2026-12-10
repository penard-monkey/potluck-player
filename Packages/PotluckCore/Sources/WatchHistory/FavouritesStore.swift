// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import Remotes

/// Where favourites are synced to. The app uses `CloudKitFavouritesSync`.
public protocol FavouritesSync: Sendable {
    /// The favourites changed in the cloud since the last call.
    func fetchChanges() async throws -> [Favourite]
    /// Saves favourites to the cloud, replacing what is there.
    func upload(_ favourites: [Favourite]) async throws
}

/// The person's favourite films and shows: saved on the device and synced
/// through iCloud, like watch history.
///
/// The app owns them. None is imported from a server's own favourites and
/// nothing is ever written to a server. A favourite taken away is kept as a
/// removal (`Favourite.isFavourite` false) so the change syncs; two
/// versions of one favourite are settled by `Favourite.winner`.
public actor FavouritesStore {
    private struct File: Codable {
        var version = 1
        var favourites: [Favourite]
        /// Favourites changed here that the cloud does not have yet.
        var pending: [FavouriteID]
    }

    private let file: URL?
    private let sync: (any FavouritesSync)?
    private let now: @Sendable () -> Date
    private var saved: [FavouriteID: Favourite] = [:]
    private var pending: Set<FavouriteID> = []
    private let changes = Broadcast<[Favourite]>()

    /// `file` is where favourites are kept on the device; nil keeps them in
    /// memory only. `sync` is where they are synced to; nil means no
    /// syncing.
    public init(file: URL?, sync: (any FavouritesSync)? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.file = file
        self.sync = sync
        self.now = now
        if let file, let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode(File.self, from: data), decoded.version == 1
        {
            saved = Dictionary(decoded.favourites.map { ($0.id, $0) }, uniquingKeysWith: Favourite.winner)
            pending = Set(decoded.pending)
        }
    }

    // MARK: Reading

    /// Every entry, removals included, most recently changed first.
    public var all: [Favourite] {
        saved.values.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
    }

    /// The favourites, most recently added first.
    public var favourites: [Favourite] {
        all.filter(\.isFavourite)
    }

    /// The entry for a title, looked up under every name it may be kept
    /// under. When more than one is found, the most recent change wins.
    public func favourite(for ids: [FavouriteID]) -> Favourite? {
        Self.resolve(ids.compactMap { saved[$0] })
    }

    public func isFavourite(_ movie: MergedMovie) -> Bool {
        favourite(for: movie.favouriteIDs)?.isFavourite == true
    }

    public func isFavourite(_ show: MergedShow) -> Bool {
        favourite(for: show.favouriteIDs)?.isFavourite == true
    }

    /// Settles the entries of one title found under several of its names.
    public static func resolve(_ found: [Favourite]) -> Favourite? {
        found.reduce(nil) { best, entry in best.map { Favourite.winner($0, entry) } ?? entry }
    }

    /// Every entry now, removals included, then again each time one
    /// changes, here or through syncing.
    public func updates() -> AsyncStream<[Favourite]> {
        changes.stream(startingWith: all)
    }

    // MARK: Changing

    public func setFavourite(_ isFavourite: Bool, for movie: MergedMovie) {
        set(isFavourite, ids: movie.favouriteIDs)
    }

    public func setFavourite(_ isFavourite: Bool, for show: MergedShow) {
        set(isFavourite, ids: show.favouriteIDs)
    }

    /// Adds or takes away a favourite. `ids` are every name of one title,
    /// the one to save a new favourite under first.
    ///
    /// Adding saves it under the first. Taking it away saves the removal
    /// there and under every other name that holds the favourite, so it
    /// is not found again under one of those.
    public func set(_ isFavourite: Bool, ids: [FavouriteID]) {
        guard let first = ids.first else { return }
        let date = now()
        var names = [first]
        if !isFavourite {
            names += ids.dropFirst().filter { saved[$0]?.isFavourite == true }
        }
        for id in names {
            saved[id] = Favourite(id: id, isFavourite: isFavourite, updatedAt: date)
            pending.insert(id)
        }
        save()
        changes.send(all)
    }

    // MARK: Syncing

    /// Takes in favourites from another device; for each the most recent
    /// change wins. Returns the entries that changed here.
    @discardableResult
    public func merge(_ incoming: [Favourite]) -> [Favourite] {
        var changed: [Favourite] = []
        for entry in incoming {
            guard let mine = saved[entry.id] else {
                saved[entry.id] = entry
                changed.append(entry)
                continue
            }
            let winner = Favourite.winner(mine, entry)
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
        if !changed.isEmpty { changes.send(all) }
        return changed
    }

    /// Syncs with the cloud: takes in what changed there, then sends what
    /// changed here. Does nothing when the store has no sync.
    public func synchronize() async throws {
        guard let sync else { return }
        merge(try await sync.fetchChanges())

        let outgoing = pending.compactMap { saved[$0] }
        guard !outgoing.isEmpty else { return }
        try await sync.upload(outgoing)
        // Only what was sent is settled; a favourite changed during the
        // upload stays pending for the next sync.
        for entry in outgoing where saved[entry.id] == entry {
            pending.remove(entry.id)
        }
        save()
    }

    private func save() {
        guard let file else { return }
        let contents = File(favourites: saved.values.sorted { $0.id < $1.id }, pending: pending.sorted())
        guard let data = try? JSONEncoder().encode(contents) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
