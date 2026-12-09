// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CloudKit
import Foundation

/// One zone of the private database of the app's iCloud container: reads
/// what changed in it and saves records to it. Watch history and favourites
/// each have a zone of their own.
actor CloudKitZone {
    let zoneID: CKRecordZone.ID
    private let database: CKDatabase
    private let tokenFile: URL?
    private var zoneExists = false

    /// `tokenFile` keeps the place reached in the zone's list of changes,
    /// so each fetch only brings what is new. With nil, or when the file is
    /// lost, the next fetch brings everything, which is harmless.
    init(name: String, containerIdentifier: String, tokenFile: URL?) {
        self.zoneID = CKRecordZone.ID(zoneName: name, ownerName: CKCurrentUserDefaultName)
        self.database = CKContainer(identifier: containerIdentifier).privateCloudDatabase
        self.tokenFile = tokenFile
    }

    /// The records saved or changed since the last call.
    func fetchChangedRecords() async throws -> [CKRecord] {
        var records: [CKRecord] = []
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
                records = []
                continue
            }
            for result in changes.modificationResultsByID.values {
                if let record = try? result.get().record { records.append(record) }
            }
            token = changes.changeToken
            if !changes.moreComing { break }
        }
        zoneExists = true
        save(token: token)
        return records
    }

    /// Saves records, replacing what the cloud has under their names.
    /// Creates the zone first when it is not there yet.
    func save(_ records: [CKRecord]) async throws {
        if !zoneExists {
            _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
            zoneExists = true
        }
        // CloudKit takes at most 400 records in one request.
        var remaining = records[...]
        while !remaining.isEmpty {
            let batch = remaining.prefix(300)
            remaining = remaining.dropFirst(300)
            let result = try await database.modifyRecords(
                saving: Array(batch), deleting: [], savePolicy: .allKeys, atomically: false
            )
            for saved in result.saveResults.values {
                _ = try saved.get()
            }
        }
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
