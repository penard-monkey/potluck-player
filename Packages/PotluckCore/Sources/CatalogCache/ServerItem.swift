// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import JellyfinAPI

/// Parts of the server's answer shared by films, series and episodes: the
/// files with their streams, and the metadata fields.

/// The `Fields` that bring the metadata of a film or series. The ratings
/// come without asking.
let metadataFields: [ItemFields] = [.originalTitle, .genres, .people, .studios, .tags, .dateCreated]

/// One file of an item, with its streams.
struct ServerSource: Decodable {
    struct Stream: Decodable {
        let `Type`: String?
        let Width: Int?
        let Height: Int?
        let VideoRange: String?
        let VideoRangeType: String?
        let IsAnamorphic: Bool?
        let AspectRatio: String?

        /// The shape shown, when the pixels are not square. The server
        /// gives it as "2.40:1" or "16:9", rounded to the common shapes.
        var anamorphicAspect: Double? {
            guard IsAnamorphic == true, let sides = AspectRatio?.split(separator: ":"), sides.count == 2,
                  let width = Double(sides[0]), let height = Double(sides[1]), width > 0, height > 0
            else { return nil }
            return width / height
        }
    }

    let Id: String?
    let Name: String?
    let Container: String?
    let Size: Int64?
    let MediaStreams: [Stream]?

    var source: MovieCopy.Source? {
        Id.map { MovieCopy.Source(id: $0, name: Name, container: Container, sizeInBytes: Size, video: video) }
    }

    /// The first video stream's picture.
    var video: VideoInfo? {
        guard let stream = MediaStreams?.first(where: { $0.Type?.caseInsensitiveCompare("Video") == .orderedSame })
        else { return nil }
        return VideoInfo(
            width: stream.Width, height: stream.Height, range: stream.VideoRange, rangeType: stream.VideoRangeType,
            anamorphicAspect: stream.anamorphicAspect
        )
    }
}

struct ServerPerson: Decodable {
    let Name: String?
    let Id: String?
    let Role: String?
    let `Type`: String?
    let PrimaryImageTag: String?
}

struct ServerNamed: Decodable {
    let Name: String?
}

/// An item of the server's answer that may carry metadata.
protocol ServerMetadataItem {
    var OriginalTitle: String? { get }
    var Genres: [String]? { get }
    var People: [ServerPerson]? { get }
    var Studios: [ServerNamed]? { get }
    var Tags: [String]? { get }
    var OfficialRating: String? { get }
    var CommunityRating: Double? { get }
    var CriticRating: Double? { get }
    var DateCreated: String? { get }
    var PremiereDate: String? { get }
}

extension ServerMetadataItem {
    var metadata: CatalogMetadata {
        CatalogMetadata(
            originalTitle: OriginalTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
            genres: cleaned(Genres ?? []),
            people: (People ?? []).compactMap { person in
                guard let name = person.Name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
                else { return nil }
                let kind = person.Type?.trimmingCharacters(in: .whitespaces)
                return PersonCredit(
                    name: name,
                    kind: PersonKind(rawValue: kind?.isEmpty == false ? kind! : "Unknown"),
                    role: person.Role?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
                    personID: person.Id,
                    imageTag: person.PrimaryImageTag
                )
            },
            studios: cleaned((Studios ?? []).compactMap(\.Name)),
            tags: cleaned(Tags ?? []),
            officialRating: OfficialRating?.trimmingCharacters(in: .whitespaces).nonEmpty,
            communityRating: CommunityRating,
            criticRating: CriticRating,
            dateAdded: MovieFetcher.date(DateCreated),
            releaseDate: MovieFetcher.date(PremiereDate)
        )
    }

    /// Trimmed, with empty names and repeats left out, in the server's order.
    private func cleaned(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        return names.compactMap { name in
            guard let name = name.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
                  seen.insert(name.lowercased()).inserted
            else { return nil }
            return name
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
