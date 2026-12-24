// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import Remotes
import WatchHistory

/// A playlist this device keeps downloaded: what it holds now and what is
/// added to it later, all at one size.
public struct KeptPlaylist: Codable, Sendable, Equatable, Identifiable {
    public let playlist: PlaylistID
    public let quality: DownloadQuality
    /// The sound a converted download keeps.
    public let sound: DownloadSound
    /// The films and episodes seen to already, by the item of the playlist
    /// they came from, under every ID they are known by. One whose download
    /// the person removed on its own does not come back; taken out of the
    /// playlist and added again, it does.
    var handled: [PlaylistItemID: Set<MovieID>] = [:]
    /// The person asked for everything at this size, titles here at another
    /// included. Only for what the playlist holds when it is asked: gone
    /// once that is queued, so nothing is fetched a second time by itself.
    var asksForEveryTitle: Bool?

    public var id: PlaylistID { playlist }

    init(playlist: PlaylistID, quality: DownloadQuality, sound: DownloadSound) {
        self.playlist = playlist
        self.quality = quality
        self.sound = sound
    }

    /// Forgets the items no longer in the playlist, and gives what it plays
    /// that was not seen to yet, in its order. An item no server has now is
    /// left for when one does.
    mutating func takeNew(items: [PlaylistItemID], rows: [PlaylistRow]) -> [PlaylistEntry] {
        handled = handled.filter { items.contains($0.key) }
        let seen = handled.values.reduce(into: Set<MovieID>()) { $0.formUnion($1) }
        let new = PlaybackQueue(rows: rows).entries.filter { !$0.allIDs.contains(where: seen.contains) }
        for row in rows {
            let ids = row.entries.flatMap(\.allIDs)
            if !ids.isEmpty { handled[row.item, default: []].formUnion(ids) }
        }
        return new
    }
}

/// Which playlists this device keeps downloaded, and at what size.
///
/// Downloads are each device's own, so this is too: kept beside them in the
/// `Downloads` folder, out of backups, and never synced.
public actor KeptPlaylists {
    private let file: URL
    private var kept: [PlaylistID: KeptPlaylist]
    private let broadcast = Broadcast<[PlaylistID: KeptPlaylist]>()

    /// `dataDirectory` is the app's data folder.
    public init(dataDirectory: URL) {
        file = dataDirectory.appending(path: "Downloads/kept-playlists.json")
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([KeptPlaylist].self, from: $0) } ?? []
        kept = Dictionary(saved.map { ($0.playlist, $0) }) { first, _ in first }
    }

    public var all: [PlaylistID: KeptPlaylist] { kept }

    /// The playlists kept now, then again each time that changes.
    public func updates() -> AsyncStream<[PlaylistID: KeptPlaylist]> {
        broadcast.stream(startingWith: kept)
    }

    /// Keeps a playlist downloaded at this size from now on. Nothing is
    /// queued yet: `pickUp` does that, for what it holds now as for what is
    /// added later. Kept already, it starts over at the new size; what is
    /// downloaded stays as it is.
    ///
    /// `scope` is for what it holds now: whether titles here at another size
    /// are fetched at this one too. What comes later is only ever fetched
    /// when the device has no version of it.
    public func keep(
        _ playlist: PlaylistID, at quality: DownloadQuality, sound: DownloadSound = .myLanguages, scope: DownloadScope = .missing
    ) {
        var new = KeptPlaylist(playlist: playlist, quality: quality, sound: sound)
        if scope == .everyTitle { new.asksForEveryTitle = true }
        kept[playlist] = new
        changed()
    }

    /// Stops keeping a playlist downloaded. Its downloads stay.
    public func stop(_ playlist: PlaylistID) {
        guard kept.removeValue(forKey: playlist) != nil else { return }
        changed()
    }

    public func stopAll() {
        guard !kept.isEmpty else { return }
        kept = [:]
        changed()
    }

    /// Queues what the kept playlists hold that was not seen to yet, each
    /// at its playlist's size. Call it when a playlist or the catalog
    /// changes. A playlist that was deleted is no longer kept.
    ///
    /// `existing` gives every download on the device; `queue` adds
    /// downloads to them.
    public func pickUp(
        from playlists: PlaylistsSnapshot, in catalog: PlaylistCatalog, existing: @Sendable () async -> [Download],
        detail: @Sendable (EpisodeEntry) -> String? = { _ in nil }, queue: @Sendable (PlaylistBatch) async -> Void
    ) async {
        guard !kept.isEmpty else { return }
        let here = Set(playlists.playlists.map(\.id))
        for id in kept.keys where !here.contains(id) { stop(id) }
        for before in kept.values.sorted(by: { $0.playlist < $1.playlist }) {
            let items = playlists.items(in: before.playlist)
            var after = before
            let new = after.takeNew(items: items, rows: catalog.rows(for: items))
            guard after != before else { continue }
            after.asksForEveryTitle = nil
            if !new.isEmpty {
                let batch = PlaylistBatch(
                    new, at: before.quality, sound: before.sound, existing: await existing(),
                    scope: before.asksForEveryTitle == true ? .everyTitle : .missing, detail: detail
                )
                if !batch.isEmpty { await queue(batch) }
            }
            // Noted once queued, so that nothing is lost if the app stops in
            // between; and only when nobody changed it meanwhile.
            guard kept[before.playlist] == before else { continue }
            kept[before.playlist] = after
            changed()
        }
    }

    private func changed() {
        broadcast.send(kept)
        guard !kept.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        guard let data = try? JSONEncoder().encode(kept.values.sorted { $0.playlist < $1.playlist }) else { return }
        try? FileProtection.createFolder(file.deletingLastPathComponent())
        try? data.write(to: file, options: FileProtection.writing)
    }
}
