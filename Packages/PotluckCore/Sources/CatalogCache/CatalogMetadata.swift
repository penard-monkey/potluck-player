// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes

/// What a person did on a film or show, as Jellyfin names it: `Actor`,
/// `Director`, `Writer`, `Producer`, `GuestStar`, `Composer` and others.
/// Kept as the server writes it, so a kind this code does not list still
/// round-trips.
public struct PersonKind: RawRepresentable, Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let actor = PersonKind(rawValue: "Actor")
    public static let guestStar = PersonKind(rawValue: "GuestStar")
    public static let director = PersonKind(rawValue: "Director")
    public static let writer = PersonKind(rawValue: "Writer")
    public static let producer = PersonKind(rawValue: "Producer")
    public static let composer = PersonKind(rawValue: "Composer")

    public var description: String { rawValue }

    public static func < (lhs: PersonKind, rhs: PersonKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// One person's part in a film or show, on one remote.
public struct PersonCredit: Codable, Sendable, Hashable {
    public var name: String
    public var kind: PersonKind
    /// The character for an actor; the job ("Screenplay") for others.
    public var role: String?
    /// The person's item on the remote. Each server numbers people itself,
    /// so it only means something together with the remote.
    public var personID: String?
    /// The tag of the person's picture on the remote, when it has one.
    public var imageTag: String?

    public init(name: String, kind: PersonKind, role: String? = nil, personID: String? = nil, imageTag: String? = nil) {
        self.name = name
        self.kind = kind
        self.role = role
        self.personID = personID
        self.imageTag = imageTag
    }
}

/// What a server knows about a film or a show beyond its title: what the
/// screens sort, filter and group by. Every field may be empty; a server
/// that has not fetched metadata knows none of it.
public struct CatalogMetadata: Codable, Sendable, Hashable {
    /// The title in the original language (`OriginalTitle`), when the
    /// server has one.
    public var originalTitle: String?
    public var genres: [String]
    /// In the server's order, which is billing order for actors.
    public var people: [PersonCredit]
    public var studios: [String]
    public var tags: [String]
    /// The age rating, such as `PG-13` or `TV-MA`.
    public var officialRating: String?
    /// The audience score, out of 10.
    public var communityRating: Double?
    /// The critics' score, out of 100.
    public var criticRating: Double?
    /// When the server added it (`DateCreated`).
    public var dateAdded: Date?
    /// When it was released (`PremiereDate`): a film's release, a show's
    /// first airing.
    public var releaseDate: Date?

    public init(
        originalTitle: String? = nil,
        genres: [String] = [],
        people: [PersonCredit] = [],
        studios: [String] = [],
        tags: [String] = [],
        officialRating: String? = nil,
        communityRating: Double? = nil,
        criticRating: Double? = nil,
        dateAdded: Date? = nil,
        releaseDate: Date? = nil
    ) {
        self.originalTitle = originalTitle
        self.genres = genres
        self.people = people
        self.studios = studios
        self.tags = tags
        self.officialRating = officialRating
        self.communityRating = communityRating
        self.criticRating = criticRating
        self.dateAdded = dateAdded
        self.releaseDate = releaseDate
    }
}

/// The picture of one file: its size and dynamic range, from the file's
/// first video stream.
public struct VideoInfo: Codable, Sendable, Hashable {
    public var width: Int?
    public var height: Int?
    /// `SDR` or `HDR`, as the server says.
    public var range: String?
    /// The kind of picture: `SDR`, `HDR10`, `HDR10Plus`, `HLG`, `DOVI` and
    /// the Dolby Vision variants (`DOVIWithHDR10` and others).
    public var rangeType: String?
    /// The shape the picture is shown in, width over height, when that is
    /// not the shape of its size: the file's pixels are not square
    /// (anamorphic). Nil for square pixels, or when the server gave none.
    public var anamorphicAspect: Double?

    public init(
        width: Int? = nil, height: Int? = nil, range: String? = nil, rangeType: String? = nil, anamorphicAspect: Double? = nil
    ) {
        self.width = width
        self.height = height
        self.anamorphicAspect = anamorphicAspect
        self.range = range
        self.rangeType = rangeType
    }

    /// True for any kind of HDR, Dolby Vision included.
    public var isHDR: Bool {
        if let range, range.caseInsensitiveCompare("HDR") == .orderedSame { return true }
        guard let type = rangeType?.uppercased(), !type.isEmpty else { return false }
        return type != "SDR" && type != "UNKNOWN"
    }

    /// True for a picture 3840 wide or more, or 2160 high or more (4K).
    /// A film cropped to a wide frame is narrower than 2160 high but still
    /// 3840 wide.
    public var is4K: Bool {
        (width ?? 0) >= 3800 || (height ?? 0) >= 2100
    }
}

/// One remote's collection (a Jellyfin BoxSet): its name, its IDs and the
/// items in it on that remote.
public struct CollectionCopy: Codable, Sendable, Hashable, Identifiable {
    /// The remote and the BoxSet item on it.
    public var id: CopyID
    public var name: String
    public var sortName: String
    /// The collection's ID at The Movie Database, when the server knows it.
    public var tmdbID: String?
    /// The tag of the collection's poster on the server.
    public var posterTag: String?
    /// What the server says the collection is about.
    public var overview: String?
    /// The items in it on this remote: films' and series' item IDs.
    public var memberItemIDs: [String]

    public var remoteID: RemoteID { id.remoteID }
    public var itemID: String { id.itemID }

    public init(
        remoteID: RemoteID,
        itemID: String,
        name: String,
        sortName: String? = nil,
        tmdbID: String? = nil,
        posterTag: String? = nil,
        overview: String? = nil,
        memberItemIDs: [String] = []
    ) {
        self.id = CopyID(remoteID: remoteID, itemID: itemID)
        self.name = name
        self.sortName = sortName ?? name.lowercased()
        self.tmdbID = tmdbID
        self.posterTag = posterTag
        self.overview = overview
        self.memberItemIDs = memberItemIDs
    }
}
