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
    private let zoneID = CKRecordZone.ID(zoneName: "WatchHistory", ownerName: CKCurrentUserDefaultName)
    private let database: CKDatabase
    private let tokenFile: URL?
    private var zoneExists = false

    /// `tokenFile` keeps the place reached in the cloud's list of changes,
    /// so each fetch only brings what is new. With nil, or when the file is
    /// lost, the next fetch brings everything, which is harmless.
    public init(containerIdentifier: String = CloudKitWatchHistorySync.appContainer, tokenFile: URL?) {
        self.database = CKContainer(identifier: containerIdentifier).privateCloudDatabase
        self.tokenFile = tokenFile
    }

    public func fetchChanges() async throws -> [WatchEntry] {
        var entries: [WatchEntry] = []
        var token = savedToken()
        while true {
            let changes: (
                modificationResultsByID: [CKRecord.ID: Result<CKDatabase.RecordZoneChange.Modification, any Error>],
                deletions: [CKDatabase.RecordZoneChange.Deletion],
                changeToken: CKServerChangeToken,
                moreComing: Bool
            )
            do {
                changes = try await database.recordZoneChanges(inZoneWith: zoneID, since: token)
            } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
                // Nothing has been saved from any device yet.
                save(token: nil)
                return []
            } catch let error as CKError where error.code == .changeTokenExpired {
                token = nil
                entries = []
                continue
            }
            for result in changes.modificationResultsByID.values {
                if let record = try? result.get().record, let entry = Self.entry(from: record) {
                    entries.append(entry)
                }
            }
            token = changes.changeToken
            if !changes.moreComing { break }
        }
        zoneExists = true
        save(token: token)
        return entries
    }

    public func upload(_ entries: [WatchEntry]) async throws {
        if !zoneExists {
            _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
            zoneExists = true
        }
        // CloudKit takes at most 400 records in one request.
        var remaining = entries[...]
        while !remaining.isEmpty {
            let batch = remaining.prefix(300)
            remaining = remaining.dropFirst(300)
            let result = try await database.modifyRecords(
                saving: batch.map(record(from:)), deleting: [], savePolicy: .allKeys, atomically: false
            )
            for saved in result.saveResults.values {
                _ = try saved.get()
            }
        }
    }

    // MARK: Records

    private func record(from entry: WatchEntry) -> CKRecord {
        let record = CKRecord(
            recordType: Self.recordType,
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

    // MARK: Change token

    private func savedToken() -> CKServerChangeToken? {
        guard let tokenFile, let data = try? Data(contentsOf: tokenFile) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
    }

    private func save(token: CKServerChangeToken?) {
        guard let tokenFile else { return }
        guard let token,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
        else {
            try? FileManager.default.removeItem(at: tokenFile)
            return
        }
        try? FileManager.default.createDirectory(
            at: tokenFile.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: tokenFile, options: .atomic)
    }
}
