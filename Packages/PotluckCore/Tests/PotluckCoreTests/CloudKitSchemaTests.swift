// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import CloudKit
import Foundation
import Merging
import Testing
@testable import WatchHistory

/// The records the sync code writes must match `cloudkit/schema.ckdb`, the
/// schema committed for the iCloud container: the same fields, of the same
/// types. Building a `CKRecord` needs no iCloud account, so this runs in
/// `swift test` and in CI.
struct CloudKitSchemaTests {
    private static let zoneID = CKRecordZone.ID(zoneName: "Test", ownerName: CKCurrentUserDefaultName)

    @Test func watchEntryRecordMatchesTheSchema() throws {
        let entry = WatchEntry(
            id: MovieID(rawValue: "tmdb:10378"),
            position: 61.5,
            duration: 596,
            isPlayed: true,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            origin: .imported
        )
        let record = CloudKitWatchHistorySync.record(from: entry, in: Self.zoneID)
        try expectRecord(record, matches: CloudKitWatchHistorySync.recordType)
        #expect(CloudKitWatchHistorySync.entry(from: record) == entry)
    }

    @Test func favouriteRecordMatchesTheSchema() throws {
        let favourite = Favourite(
            id: FavouriteID(rawValue: "film/tmdb:10378"),
            isFavourite: true,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let record = CloudKitFavouritesSync.record(from: favourite, in: Self.zoneID)
        try expectRecord(record, matches: CloudKitFavouritesSync.recordType)
        #expect(CloudKitFavouritesSync.favourite(from: record) == favourite)
    }

    @Test func playlistRecordsMatchTheSchema() throws {
        let playlist = Playlist(
            id: PlaylistID(rawValue: "6f1c"),
            name: "Night",
            position: 2.5,
            isDeleted: true,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let record = CloudKitPlaylistsSync.record(from: playlist, in: Self.zoneID)
        try expectRecord(record, matches: CloudKitPlaylistsSync.playlistType)
        #expect(CloudKitPlaylistsSync.playlist(from: record) == playlist)
        #expect(CloudKitPlaylistsSync.item(from: record) == nil)

        let item = PlaylistItem(
            playlist: playlist.id,
            item: .episode(EpisodeNumber(season: 1, episode: 3), of: ShowID(rawValue: "tmdb:1399")),
            position: 1.25,
            isRemoved: true,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_001)
        )
        let itemRecord = CloudKitPlaylistsSync.record(from: item, in: Self.zoneID)
        try expectRecord(itemRecord, matches: CloudKitPlaylistsSync.itemType)
        #expect(CloudKitPlaylistsSync.item(from: itemRecord) == item)
        #expect(CloudKitPlaylistsSync.playlist(from: itemRecord) == nil)
    }

    /// Every record type the code writes is in the file, and the file has no
    /// record type of the app's that the code does not write.
    @Test func schemaHasNoOtherRecordTypes() throws {
        let written = [
            CloudKitWatchHistorySync.recordType, CloudKitFavouritesSync.recordType,
            CloudKitPlaylistsSync.playlistType, CloudKitPlaylistsSync.itemType,
        ]
        // `Users` is CloudKit's own, in every container.
        #expect(Set(try Self.schema().keys) == Set(written + ["Users"]))
    }

    // MARK: Helpers

    private func expectRecord(_ record: CKRecord, matches recordType: String) throws {
        #expect(record.recordType == recordType)
        let fields = try #require(try Self.schema()[recordType], "no record type \(recordType) in cloudkit/schema.ckdb")
        #expect(Set(record.allKeys()) == Set(fields.keys), "fields of \(recordType)")
        for key in record.allKeys() {
            guard let type = fields[key] else { continue }
            #expect(Self.schemaType(of: record[key]) == type, "type of \(recordType).\(key)")
        }
    }

    /// The schema's type for a value the code puts in a record.
    private static func schemaType(of value: (any CKRecordValueProtocol)?) -> String? {
        switch value {
        case is String: return "STRING"
        case is Date: return "TIMESTAMP"
        case let number as NSNumber:
            switch String(cString: number.objCType) {
            case "d", "f": return "DOUBLE"
            default: return "INT64"
            }
        default: return nil
        }
    }

    /// The app's fields of each record type in `cloudkit/schema.ckdb`, by
    /// name, with their types. CloudKit's own fields (`___…`) and grants are
    /// left out.
    private static func schema() throws -> [String: [String: String]] {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // PotluckCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // PotluckCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repository
            .appending(path: "cloudkit/schema.ckdb")
        let text = try String(contentsOf: file, encoding: .utf8)
        var types: [String: [String: String]] = [:]
        var current: String?
        for rawLine in text.split(separator: "\n") {
            var line = Substring(rawLine)
            if let comment = line.range(of: "//") { line = line[..<comment.lowerBound] }
            let words = line.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" }).map(String.init)
            guard let first = words.first else { continue }
            if words.count >= 3, words[0] == "RECORD", words[1] == "TYPE" {
                current = words[2]
                types[words[2]] = [:]
            } else if first.hasPrefix(")") {
                current = nil
            } else if let current, first != "GRANT", !first.hasPrefix("\"___"), words.count >= 2 {
                types[current]?[first.trimmingCharacters(in: CharacterSet(charactersIn: "\""))] = words[1]
            }
        }
        return types
    }
}
