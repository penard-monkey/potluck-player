// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CloudKit
import Foundation
import Merging
import Remotes
import WatchHistory

/// A playlist being played: what it plays in this sitting, in order or
/// shuffled once, and how far it has got.
struct PlaylistSitting: Equatable {
    let playlist: PlaylistID
    let queue: PlaylistQueue
    /// The entry playing now.
    let index: Int
    /// The history IDs played in this sitting, so an episode in a file of
    /// several that has played already is not played again.
    let covered: Set<MovieID>
    let isShuffled: Bool

    /// The sitting once the entry playing now has played `ids`, at the
    /// entry `index`.
    func moving(to index: Int, having ids: [MovieID]) -> PlaylistSitting {
        PlaylistSitting(
            playlist: playlist, queue: queue, index: index, covered: covered.union(ids), isShuffled: isShuffled
        )
    }
}

extension PlaylistEntry {
    /// The film's name, or the show's with the episode's number.
    var name: String {
        switch self {
        case let .film(entry): entry.movie.title
        case let .episode(entry, show): "\(show.show.title) \(entry.episode.shortLabel)"
        }
    }

    /// Why it cannot be played now, or nil when it can.
    func unavailableReason(serverName: (RemoteID) -> String) -> String? {
        switch self {
        case let .film(entry): entry.unavailableReason(serverName: serverName)
        case let .episode(entry, _): entry.unavailableReason(serverName: serverName)
        }
    }
}

/// Playlists, as the screens use them. They belong to the app: nothing is
/// read from a server's own playlists or written to one.
extension AppModel {
    // MARK: Reading

    func playlist(_ id: PlaylistID) -> Playlist? {
        playlists.playlists.first { $0.id == id }
    }

    /// What a playlist holds, as the catalog has it now.
    func rows(in id: PlaylistID) -> [PlaylistRow] {
        playlistCatalog.rows(for: playlists.items(in: id))
    }

    /// True when the playlist holds the title under any of these names.
    func playlist(_ id: PlaylistID, holds ids: [PlaylistItemID]) -> Bool {
        let items = playlists.items(in: id)
        return ids.contains(where: items.contains)
    }

    /// Every name a row's title is kept under: the one it was saved as,
    /// and the title's others.
    func itemIDs(of row: PlaylistRow) -> [PlaylistItemID] {
        let others: [PlaylistItemID] = switch row {
        case let .film(entry, _): entry.movie.playlistItemIDs
        case let .show(show, _): show.show.playlistItemIDs
        case let .season(season, show, _): show.show.playlistItemIDs(season: season.number)
        case let .episode(entry, show, _): show.show.playlistItemIDs(episode: entry.episode)
        case .missing: []
        }
        return [row.item] + others.filter { $0 != row.item }
    }

    // MARK: Changing

    /// Makes a playlist, and puts a title in it when `adding` names one.
    func createPlaylist(named name: String, adding ids: [PlaylistItemID] = []) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Task {
            let id = await playlistsStore.create(named: name)
            if !ids.isEmpty { await playlistsStore.add(ids, to: id) }
            Log.app("Made a playlist holding \(ids.isEmpty ? 0 : 1)")
            await syncPlaylists()
        }
    }

    func renamePlaylist(_ id: PlaylistID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        changePlaylists { await $0.rename(id, to: name) }
    }

    func deletePlaylist(_ id: PlaylistID) {
        changePlaylists { await $0.delete(id) }
    }

    func reorderPlaylists(_ order: [PlaylistID]) {
        changePlaylists { await $0.reorderPlaylists(order) }
    }

    func add(_ ids: [PlaylistItemID], to playlist: PlaylistID) {
        changePlaylists { await $0.add(ids, to: playlist) }
    }

    func remove(_ row: PlaylistRow, from playlist: PlaylistID) {
        let ids = itemIDs(of: row)
        changePlaylists { await $0.remove(ids, from: playlist) }
    }

    /// Takes the title out under every name it is kept under.
    func remove(_ ids: [PlaylistItemID], from playlist: PlaylistID) {
        changePlaylists { await $0.remove(ids, from: playlist) }
    }

    /// Puts a playlist's titles in this order.
    func reorder(_ rows: [PlaylistRow], in playlist: PlaylistID) {
        let order = rows.map(\.item)
        changePlaylists { await $0.reorder(order, in: playlist) }
    }

    private func changePlaylists(_ change: @escaping @Sendable (PlaylistsStore) async -> Void) {
        Task {
            await change(playlistsStore)
            await syncPlaylists()
        }
    }

    /// Syncs playlists through iCloud. A failure is only logged: until the
    /// record types are deployed to the container's production schema, a
    /// TestFlight build cannot save them, and that is no news for the
    /// screen. Playlists stay on the device meanwhile.
    func syncPlaylists() async {
        guard usesCloudKit, syncState != .syncing else { return }
        do {
            try await playlistsStore.synchronize()
            Log.sync("Playlists synced; \(await playlistsStore.snapshot.playlists.count) here")
        } catch let error as CKError {
            Log.sync("Playlists did not sync (CKError \(error.code.rawValue))")
        } catch {
            Log.sync("Playlists did not sync")
        }
    }

    // MARK: Playing

    /// True when anything in the playlist can be played now.
    func canPlay(_ id: PlaylistID) -> Bool {
        rows(in: id).contains(where: \.isPlayable)
    }

    /// Plays a playlist from its first entry that can be played, in order
    /// or shuffled once. `seed` gives the shuffle; nil picks one.
    func playPlaylist(_ id: PlaylistID, shuffled: Bool = false, seed: UInt64? = nil) {
        guard playback == nil else { return }
        let rows = rows(in: id)
        let queue = shuffled
            ? PlaylistQueue(rows: rows, shuffledWith: seed ?? UInt64.random(in: 0 ... .max))
            : PlaylistQueue(rows: rows)
        let step = queue.step(after: nil, current: playlistCatalog.current)
        guard let index = step.next, let entry = step.entry else {
            Log.playback("Nothing in the playlist can be played now")
            return
        }
        Log.playback("Playing a playlist of \(queue.entries.count)\(shuffled ? ", shuffled" : ""), from entry \(index + 1)")
        let sitting = PlaylistSitting(playlist: id, queue: queue, index: index, covered: [], isShuffled: shuffled)
        begin(entry, at: startPosition(for: entry), playlist: sitting)
    }

    /// Where a playlist's entry starts: where it was stopped partway
    /// through, else its start.
    func startPosition(for entry: PlaylistEntry) -> TimeInterval {
        #if DEBUG
        if let start = Self.playlistStart(for: entry) { return start }
        #endif
        return resumePosition(for: entry)
    }

    /// Where an entry carries on from: its place when it was stopped
    /// partway through, else its start.
    func resumePosition(for entry: PlaylistEntry) -> TimeInterval {
        switch entry {
        case let .film(film): resumePosition(for: film.movie)
        case let .episode(episode, _): resumePosition(for: episode.episode)
        }
    }
}
