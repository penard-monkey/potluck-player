// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CloudKit
import Foundation
import Merging

/// Syncs favourites through the person's iCloud account, in the same
/// container as watch history.
///
/// One record of type `Favourite` per film or show, named by its
/// `FavouriteID`, in the zone `Favourites`. A removal is a record too,
/// with `isFavourite` 0, so it reaches the other devices. Like watch
/// history, it works in the signed app only.
public actor CloudKitFavouritesSync: FavouritesSync {
    private static let recordType = "Favourite"
    private let zone: CloudKitZone

    /// `tokenFile` works as for `CloudKitWatchHistorySync`, and must be a
    /// file of its own.
    public init(containerIdentifier: String = CloudKitWatchHistorySync.appContainer, tokenFile: URL?) {
        zone = CloudKitZone(name: "Favourites", containerIdentifier: containerIdentifier, tokenFile: tokenFile)
    }

    public func fetchChanges() async throws -> [Favourite] {
        try await zone.fetchChangedRecords().compactMap(Self.favourite(from:))
    }

    public func upload(_ favourites: [Favourite]) async throws {
        let zoneID = zone.zoneID
        try await zone.save(favourites.map { Self.record(from: $0, in: zoneID) })
    }

    private static func record(from favourite: Favourite, in zoneID: CKRecordZone.ID) -> CKRecord {
        let record = CKRecord(
            recordType: recordType,
            recordID: CKRecord.ID(recordName: favourite.id.rawValue, zoneID: zoneID)
        )
        record["isFavourite"] = favourite.isFavourite ? 1 : 0
        record["updatedAt"] = favourite.updatedAt
        return record
    }

    private static func favourite(from record: CKRecord) -> Favourite? {
        guard record.recordType == recordType, let updatedAt = record["updatedAt"] as? Date else { return nil }
        return Favourite(
            id: FavouriteID(rawValue: record.recordID.recordName),
            isFavourite: (record["isFavourite"] as? Int ?? 0) != 0,
            updatedAt: updatedAt
        )
    }
}
