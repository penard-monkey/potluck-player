// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes

/// Identifies a film across remotes. It is what watch history is keyed by.
///
/// There are three kinds, written `tmdb:10378`, `imdb:tt1254207` and
/// `copy:<remote>/<item>`. The last is for a film with neither ID: it names
/// the one copy, since nothing says which other copies are the same film.
public struct MovieID: RawRepresentable, Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static func tmdb(_ id: String) -> MovieID {
        MovieID(rawValue: "tmdb:\(id)")
    }

    public static func imdb(_ id: String) -> MovieID {
        MovieID(rawValue: "imdb:\(id.lowercased())")
    }

    public static func unmatched(_ copy: CopyID) -> MovieID {
        MovieID(rawValue: "copy:\(copy.remoteID.rawValue)/\(copy.itemID)")
    }

    /// False for a film with no TMDB or IMDb ID.
    public var isShared: Bool { !rawValue.hasPrefix("copy:") }

    public var description: String { rawValue }

    public static func < (lhs: MovieID, rhs: MovieID) -> Bool {
        // Shorter first, so numeric IDs sort by value: tmdb:999 before tmdb:1000.
        (lhs.rawValue.count, lhs.rawValue) < (rhs.rawValue.count, rhs.rawValue)
    }
}

/// One film in the merged catalog, with its copies on one or more remotes.
public struct MergedMovie: Identifiable, Sendable, Hashable {
    /// The ID history is saved under: the TMDB one when any copy has it,
    /// else the IMDb one, else the single copy's own.
    public let id: MovieID
    /// Every ID the film is known by, `id` first. History is looked up under
    /// all of them, so it is still found when a server learns an ID later.
    public let allIDs: [MovieID]
    public let title: String
    public let sortTitle: String
    public let year: Int?
    /// The film's length in seconds.
    public let runtime: TimeInterval?
    public let overview: String?
    /// The copies, in a stable order. Never empty.
    public let copies: [MovieCopy]
    /// Genres, people, ratings, dates, merged from the copies. See
    /// `MergedMetadata` for the rules.
    public let metadata: MergedMetadata

    public init(
        id: MovieID,
        allIDs: [MovieID],
        title: String,
        sortTitle: String,
        year: Int?,
        runtime: TimeInterval?,
        overview: String?,
        copies: [MovieCopy],
        metadata: MergedMetadata = MergedMetadata()
    ) {
        self.id = id
        self.allIDs = allIDs
        self.title = title
        self.sortTitle = sortTitle
        self.year = year
        self.runtime = runtime
        self.overview = overview
        self.copies = copies
        self.metadata = metadata
    }

    /// The best picture among every copy's files.
    public var video: VideoSummary {
        VideoSummary(copies.flatMap(\.sources))
    }

    /// The TMDB IDs of the collection the film belongs to, as its copies
    /// give them. Usually one; empty when no server knows.
    public var tmdbCollectionIDs: [String] {
        var seen: Set<String> = []
        return copies.compactMap { $0.tmdbCollectionID?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The remotes that hold a copy.
    public var remoteIDs: Set<RemoteID> {
        Set(copies.map(\.remoteID))
    }
}
