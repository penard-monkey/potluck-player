// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import Remotes
import WatchHistory

/// One size a playlist is kept downloaded at, and how far that has come.
public struct KeptSize: Codable, Sendable, Equatable {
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

    init(quality: DownloadQuality, sound: DownloadSound) {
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

/// A playlist this device keeps downloaded: what it holds now and what is
/// added to it later, at one size or at two.
///
/// Saved as versions up to 0.9.5 did, with the first size's fields beside the
/// playlist's, and the second, which they did not have, in a field of its own.
public struct KeptPlaylist: Codable, Sendable, Equatable, Identifiable {
    /// How many sizes one can be kept at.
    public static let most = 2

    public let playlist: PlaylistID
    /// One or two, the lighter first: every title is fetched at the first
    /// before any is at the second.
    public internal(set) var sizes: [KeptSize]

    public var id: PlaylistID { playlist }
    public var qualities: [DownloadQuality] { sizes.map(\.quality) }

    init(playlist: PlaylistID, sizes: [KeptSize]) {
        self.playlist = playlist
        self.sizes = sizes.sorted { $0.quality.rank < $1.quality.rank }
    }

    /// Which titles a size asks for: with two, sound alone does not pass for
    /// a picture.
    func scope(of size: KeptSize) -> DownloadScope {
        size.asksForEveryTitle == true ? .everyTitle : sizes.count > 1 ? .missingSize : .missing
    }

    private enum CodingKeys: String, CodingKey {
        case playlist, second
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let second = try container.decodeIfPresent(KeptSize.self, forKey: .second)
        self.init(playlist: try container.decode(PlaylistID.self, forKey: .playlist), sizes: [try KeptSize(from: decoder)] + (second.map { [$0] } ?? []))
    }

    public func encode(to encoder: any Encoder) throws {
        try sizes[0].encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(playlist, forKey: .playlist)
        if sizes.count > 1 { try container.encode(sizes[1], forKey: .second) }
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

    /// Keeps a playlist downloaded at these sizes from now on, one or two.
    /// Nothing is queued yet: `pickUp` does that, for what it holds now as
    /// for what is added later. Kept already, it starts over at the new
    /// sizes; what is downloaded stays as it is.
    ///
    /// `scope` is for what it holds now: whether titles here at another size
    /// are fetched at these too. What comes later is only ever fetched when
    /// the device has no version of it that will do.
    public func keep(
        _ playlist: PlaylistID, at qualities: [DownloadQuality], sound: DownloadSound = .myLanguages, scope: DownloadScope = .missing
    ) {
        let sizes = DownloadQuality.lighterFirst(qualities).prefix(KeptPlaylist.most).map { quality in
            var size = KeptSize(quality: quality, sound: sound)
            if scope == .everyTitle { size.asksForEveryTitle = true }
            return size
        }
        guard !sizes.isEmpty else { return }
        kept[playlist] = KeptPlaylist(playlist: playlist, sizes: sizes)
        changed()
    }

    /// Keeps a playlist at `quality` beside the one size it is kept at, which
    /// goes on as it was: what was seen to at that one is not fetched again.
    public func keepAlso(
        _ playlist: PlaylistID, at quality: DownloadQuality, sound: DownloadSound = .myLanguages, scope: DownloadScope = .missing
    ) {
        guard let before = kept[playlist], before.sizes.count < KeptPlaylist.most, !before.qualities.contains(quality) else {
            keep(playlist, at: [quality], sound: sound, scope: scope)
            return
        }
        var size = KeptSize(quality: quality, sound: sound)
        if scope == .everyTitle { size.asksForEveryTitle = true }
        kept[playlist] = KeptPlaylist(playlist: playlist, sizes: before.sizes + [size])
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
    /// at its playlist's sizes. Call it when a playlist or the catalog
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
            let rows = catalog.rows(for: items)
            // Every title at the first size, then every title at the second.
            for index in after.sizes.indices {
                let size = before.sizes[index]
                let new = after.sizes[index].takeNew(items: items, rows: rows)
                guard after.sizes[index] != size else { continue }
                after.sizes[index].asksForEveryTitle = nil
                guard !new.isEmpty else { continue }
                let batch = PlaylistBatch(
                    new, at: size.quality, sound: size.sound, existing: await existing(), scope: before.scope(of: size), detail: detail
                )
                if !batch.isEmpty { await queue(batch) }
            }
            guard after != before else { continue }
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
