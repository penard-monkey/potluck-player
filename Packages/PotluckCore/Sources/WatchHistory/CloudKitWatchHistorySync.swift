// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CloudKit
import Foundation
import Merging

/// Syncs watch history through the person's iCloud account.
///
/// Entries live in the private database of the app's container, one record
/// per film in a zone of their own, named by the film's ID. It needs the
/// app's iCloud entitlement and a signed-in iCloud account, so it works in
/// the signed app and not in `swift test` or an ad-hoc build.
///
/// An upload replaces the record in the cloud. The store takes in the
/// cloud's changes just before uploading and only sends entries that won
/// (see `WatchEntry.winner`), so the winning entry is the one that stays.
public actor CloudKitWatchHistorySync: WatchHistorySync {
    public static let appContainer = "iCloud.com.penard.potluckplayer"

    private static let recordType = "WatchEntry"
    private let zone: CloudKitZone

    /// `tokenFile` keeps the place reached in the cloud's list of changes,
    /// so each fetch only brings what is new. With nil, or when the file is
    /// lost, the next fetch brings everything, which is harmless.
    public init(containerIdentifier: String = CloudKitWatchHistorySync.appContainer, tokenFile: URL?) {
        zone = CloudKitZone(name: "WatchHistory", containerIdentifier: containerIdentifier, tokenFile: tokenFile)
    }

    public func fetchChanges() async throws -> [WatchEntry] {
        try await zone.fetchChangedRecords().compactMap(Self.entry(from:))
    }

    public func upload(_ entries: [WatchEntry]) async throws {
        let zoneID = zone.zoneID
        try await zone.save(entries.map { Self.record(from: $0, in: zoneID) })
    }

    // MARK: Records

    private static func record(from entry: WatchEntry, in zoneID: CKRecordZone.ID) -> CKRecord {
        let record = CKRecord(
            recordType: recordType,
            recordID: CKRecord.ID(recordName: entry.id.rawValue, zoneID: zoneID)
        )
        record["position"] = entry.position
        record["duration"] = entry.duration
        record["isPlayed"] = entry.isPlayed ? 1 : 0
        record["updatedAt"] = entry.updatedAt
        record["origin"] = entry.origin.rawValue
        return record
    }

    private static func entry(from record: CKRecord) -> WatchEntry? {
        guard record.recordType == recordType, let updatedAt = record["updatedAt"] as? Date else { return nil }
        return WatchEntry(
            id: MovieID(rawValue: record.recordID.recordName),
            position: record["position"] as? Double ?? 0,
            duration: record["duration"] as? Double,
            isPlayed: (record["isPlayed"] as? Int ?? 0) != 0,
            updatedAt: updatedAt,
            // Records saved before origins existed were recorded by the app.
            origin: (record["origin"] as? String).flatMap(WatchEntry.Origin.init) ?? .app
        )
    }
}
