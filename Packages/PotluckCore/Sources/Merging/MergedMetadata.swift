// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes

/// A name as it is matched across servers: case, accents and spacing set
/// aside, so `Sci-Fi`, `sci-fi` and `Sci-fi ` are one genre and `Penélope`
/// is `Penelope`. The spelling shown is kept apart.
public struct MatchName: RawRepresentable, Hashable, Codable, Sendable, Comparable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ name: String) {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        rawValue = folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func < (lhs: MatchName, rhs: MatchName) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Where a person's details live on one remote: the person's item there and
/// the tag of their picture. Each server numbers people itself.
public struct PersonCopy: Hashable, Sendable {
    public let remoteID: RemoteID
    public let personID: String
    public let imageTag: String?

    public init(remoteID: RemoteID, personID: String, imageTag: String?) {
        self.remoteID = remoteID
        self.personID = personID
        self.imageTag = imageTag
    }
}

extension PersonCopy {
    /// The address of the person's picture on `remote`, which must be this
    /// copy's remote. Nil when that remote has no picture of them.
    public func imageURL(on remote: Remote, at address: RemoteAddress? = nil, maxHeight: Int? = nil) -> URL? {
        guard remote.id == remoteID else { return nil }
        return remote.personImageURL(personID: personID, tag: imageTag, at: address, maxHeight: maxHeight)
    }
}

/// One person's part in a merged film or show.
public struct MergedPerson: Hashable, Sendable, Identifiable {
    /// A person is the same on two servers when the name matches and the
    /// part is the same kind.
    public struct ID: Hashable, Sendable {
        public let name: MatchName
        public let kind: PersonKind

        public init(name: MatchName, kind: PersonKind) {
            self.name = name
            self.kind = kind
        }
    }

    public let name: String
    public let kind: PersonKind
    /// The character for an actor; the job for others.
    public let role: String?
    /// The person on each remote that lists them. A picture can come from
    /// whichever is online; one with an image tag is listed before one
    /// without.
    public let copies: [PersonCopy]

    public var id: ID { ID(name: MatchName(name), kind: kind) }

    public init(name: String, kind: PersonKind, role: String?, copies: [PersonCopy]) {
        self.name = name
        self.kind = kind
        self.role = role
        self.copies = copies
    }
}

/// A film's or show's metadata, merged from its copies.
///
/// - **Original titles**: every copy's, matched by `MatchName`.
/// - **Genres, studios and tags**: every copy's, matched by `MatchName`,
///   in the order first seen; the first spelling met is kept.
/// - **People**: matched by name and kind (person IDs differ between
///   servers), in the order first seen, which is billing order. Each keeps
///   every remote's person ID and picture tag.
/// - **Age rating**: the one most copies give; on a tie, the first copy's.
///   "Not rated" (`NR`, `Unrated`…) is only kept when no copy gives
///   another.
/// - **Scores**: the average of the copies that have one.
/// - **Date added**: the earliest. A film arriving on a second server is
///   not new.
/// - **Release date**: the day most copies give; on a tie, the earliest.
public struct MergedMetadata: Hashable, Sendable {
    /// Every copy's original title, the first spelling of each kept.
    public let originalTitles: [String]
    public let genres: [String]
    public let people: [MergedPerson]
    public let studios: [String]
    public let tags: [String]
    public let officialRating: String?
    /// Out of 10.
    public let communityRating: Double?
    /// Out of 100.
    public let criticRating: Double?
    public let dateAdded: Date?
    public let releaseDate: Date?

    public init(
        originalTitles: [String] = [],
        genres: [String] = [],
        people: [MergedPerson] = [],
        studios: [String] = [],
        tags: [String] = [],
        officialRating: String? = nil,
        communityRating: Double? = nil,
        criticRating: Double? = nil,
        dateAdded: Date? = nil,
        releaseDate: Date? = nil
    ) {
        self.originalTitles = originalTitles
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

    /// The people of one kind, in order.
    public func people(_ kind: PersonKind) -> [MergedPerson] {
        people.filter { $0.kind == kind }
    }

    /// True when a genre matches `genre`, whatever its spelling.
    public func hasGenre(_ genre: String) -> Bool {
        let name = MatchName(genre)
        return genres.contains { MatchName($0) == name }
    }

    /// True when the person is credited, as any kind when `kind` is nil.
    public func credits(_ person: String, as kind: PersonKind? = nil) -> Bool {
        let name = MatchName(person)
        return people.contains { MatchName($0.name) == name && (kind == nil || $0.kind == kind) }
    }

    /// Merges the metadata of copies, given in the merged item's copy order.
    public static func merge(_ copies: [(remoteID: RemoteID, metadata: CatalogMetadata)]) -> MergedMetadata {
        let all = copies.map(\.metadata)
        return MergedMetadata(
            originalTitles: union(all.map { $0.originalTitle.map { [$0] } ?? [] }),
            genres: union(all.map(\.genres)),
            people: people(copies),
            studios: union(all.map(\.studios)),
            tags: union(all.map(\.tags)),
            officialRating: ageRating(all.compactMap(\.officialRating)),
            communityRating: average(all.compactMap(\.communityRating)),
            criticRating: average(all.compactMap(\.criticRating)),
            dateAdded: all.compactMap(\.dateAdded).min(),
            releaseDate: releaseDate(all.compactMap(\.releaseDate))
        )
    }

    static func union(_ lists: [[String]]) -> [String] {
        var seen: Set<MatchName> = []
        return lists.joined().filter { seen.insert(MatchName($0)).inserted }
    }

    private static func people(_ copies: [(remoteID: RemoteID, metadata: CatalogMetadata)]) -> [MergedPerson] {
        var order: [MergedPerson.ID] = []
        var found: [MergedPerson.ID: (name: String, role: String?, copies: [PersonCopy])] = [:]
        for (remoteID, metadata) in copies {
            for credit in metadata.people {
                let id = MergedPerson.ID(name: MatchName(credit.name), kind: credit.kind)
                var person = found[id] ?? {
                    order.append(id)
                    return (credit.name, nil, [])
                }()
                if person.role == nil { person.role = credit.role }
                if let personID = credit.personID,
                   !person.copies.contains(where: { $0.remoteID == remoteID && $0.personID == personID }) {
                    person.copies.append(PersonCopy(remoteID: remoteID, personID: personID, imageTag: credit.imageTag))
                }
                found[id] = person
            }
        }
        return order.map { id in
            let person = found[id]!
            // Copies with a picture first, keeping the order otherwise.
            let copies = person.copies.filter { $0.imageTag != nil } + person.copies.filter { $0.imageTag == nil }
            return MergedPerson(name: person.name, kind: id.kind, role: person.role, copies: copies)
        }
    }

    /// What servers write for a title with no rating.
    static let unrated: Set<String> = ["NR", "NOT RATED", "UNRATED", "UR", "TV-NR"]

    static func ageRating(_ values: [String]) -> String? {
        let rated = values.filter { !unrated.contains($0.uppercased()) }
        return mostGiven(rated.isEmpty ? values : rated)
    }

    /// The value given most often, compared without case; on a tie, the one
    /// given first.
    static func mostGiven(_ values: [String]) -> String? {
        var counts: [String: Int] = [:]
        for value in values { counts[value.uppercased(), default: 0] += 1 }
        guard let most = counts.values.max() else { return nil }
        return values.first { counts[$0.uppercased()] == most }
    }

    static func average(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// The day most copies give, compared in UTC; on a tie, the earliest.
    /// Servers in different time zones may write the same day at different
    /// hours, so dates are grouped by day.
    static func releaseDate(_ dates: [Date]) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let days = Dictionary(grouping: dates) { calendar.startOfDay(for: $0) }
        guard let most = days.values.map(\.count).max() else { return nil }
        return days.filter { $0.value.count == most }.values.compactMap { $0.min() }.min()
    }
}

/// The best picture among some files.
public struct VideoSummary: Hashable, Sendable {
    /// The largest picture, by width.
    public let width: Int?
    public let height: Int?
    /// True when any file is HDR.
    public let hasHDR: Bool
    /// True when any file is 4K.
    public let has4K: Bool

    public init(_ sources: [MovieCopy.Source]) {
        let videos = sources.compactMap(\.video)
        let largest = videos.max { ($0.width ?? 0, $0.height ?? 0) < ($1.width ?? 0, $1.height ?? 0) }
        width = largest?.width
        height = largest?.height
        hasHDR = videos.contains(where: \.isHDR)
        has4K = videos.contains(where: \.is4K)
    }
}
