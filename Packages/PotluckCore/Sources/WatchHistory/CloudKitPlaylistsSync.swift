// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CloudKit
import Foundation
import Merging

/// Syncs playlists through the person's iCloud account, in the same
/// container as watch history and favourites.
///
/// The zone `Playlists` holds one record of type `Playlist` per playlist,
/// named by its `PlaylistID`, and one of type `PlaylistItem` per title in
/// a playlist, named by the playlist's ID and the title's
/// (`<playlist>|<item>`). A deleted playlist and a title taken out are
/// records too, marked, so they reach the other devices. Like favourites,
/// it works in the signed app only, and only once the record types are
/// deployed to the container's production schema.
public actor CloudKitPlaylistsSync: PlaylistsSync {
    static let playlistType = "Playlist"
    static let itemType = "PlaylistItem"
    private let zone: CloudKitZone

    /// `tokenFile` works as for `CloudKitWatchHistorySync`, and must be a
    /// file of its own.
    public init(containerIdentifier: String = CloudKitWatchHistorySync.appContainer, tokenFile: URL?) {
        zone = CloudKitZone(name: "Playlists", containerIdentifier: containerIdentifier, tokenFile: tokenFile)
    }

    public func fetchChanges() async throws -> PlaylistChanges {
        let records = try await zone.fetchChangedRecords()
        return PlaylistChanges(
            playlists: records.compactMap(Self.playlist(from:)),
            items: records.compactMap(Self.item(from:))
        )
    }

    public func upload(_ changes: PlaylistChanges) async throws {
        let zoneID = zone.zoneID
        try await zone.save(
            changes.playlists.map { Self.record(from: $0, in: zoneID) }
                + changes.items.map { Self.record(from: $0, in: zoneID) }
        )
    }

    static func record(from playlist: Playlist, in zoneID: CKRecordZone.ID) -> CKRecord {
        let record = CKRecord(
            recordType: playlistType,
            recordID: CKRecord.ID(recordName: playlist.id.rawValue, zoneID: zoneID)
        )
        record["name"] = playlist.name
        record["position"] = playlist.position
        record["isDeleted"] = playlist.isDeleted ? 1 : 0
        record["updatedAt"] = playlist.updatedAt
        return record
    }

    static func playlist(from record: CKRecord) -> Playlist? {
        guard record.recordType == playlistType, let updatedAt = record["updatedAt"] as? Date else { return nil }
        return Playlist(
            id: PlaylistID(rawValue: record.recordID.recordName),
            name: record["name"] as? String ?? "",
            position: record["position"] as? Double ?? 0,
            isDeleted: (record["isDeleted"] as? Int ?? 0) != 0,
            updatedAt: updatedAt
        )
    }

    static func record(from item: PlaylistItem, in zoneID: CKRecordZone.ID) -> CKRecord {
        let record = CKRecord(
            recordType: itemType,
            recordID: CKRecord.ID(recordName: "\(item.playlist.rawValue)|\(item.item.rawValue)", zoneID: zoneID)
        )
        record["playlist"] = item.playlist.rawValue
        record["item"] = item.item.rawValue
        record["position"] = item.position
        record["isRemoved"] = item.isRemoved ? 1 : 0
        record["updatedAt"] = item.updatedAt
        return record
    }

    static func item(from record: CKRecord) -> PlaylistItem? {
        guard record.recordType == itemType,
              let playlist = record["playlist"] as? String,
              let item = record["item"] as? String,
              let updatedAt = record["updatedAt"] as? Date
        else { return nil }
        return PlaylistItem(
            playlist: PlaylistID(rawValue: playlist),
            item: PlaylistItemID(rawValue: item),
            position: record["position"] as? Double ?? 0,
            isRemoved: (record["isRemoved"] as? Int ?? 0) != 0,
            updatedAt: updatedAt
        )
    }
}
