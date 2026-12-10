// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import CatalogCache
import Merging

/// What a screen asks of the catalog: words to find, filters and an order.
///
/// A plain value, `Codable`, so a screen can keep the last one it used.
/// `SearchCatalog.run` answers it. The empty query lists everything by
/// name.
public struct LibraryQuery: Codable, Hashable, Sendable {
    /// Words to find. Every word must be found, anywhere in the title, a
    /// person's name, a genre, a studio, a collection, a tag or the
    /// overview; case and accents are set aside. Empty finds everything.
    public var text: String
    public var filters: LibraryFilters
    public var sort: LibrarySort

    public init(text: String = "", filters: LibraryFilters = LibraryFilters(), sort: LibrarySort = LibrarySort()) {
        self.text = text
        self.filters = filters
        self.sort = sort
    }

    /// True when the query has words to find.
    public var hasText: Bool { !SearchText.words(text).isEmpty }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        text = try values.decodeIfPresent(String.self, forKey: .text) ?? ""
        filters = try values.decodeIfPresent(LibraryFilters.self, forKey: .filters) ?? LibraryFilters()
        sort = try values.decodeIfPresent(LibrarySort.self, forKey: .sort) ?? LibrarySort()
    }
}

/// A lower and an upper limit, both included; either may be left open.
public struct Bounds<Value: Comparable & Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    public var lower: Value?
    public var upper: Value?

    public init(_ lower: Value? = nil, _ upper: Value? = nil) {
        self.lower = lower
        self.upper = upper
    }

    public init(_ range: ClosedRange<Value>) {
        self.init(range.lowerBound, range.upperBound)
    }

    public func contains(_ value: Value) -> Bool {
        if let lower, value < lower { return false }
        if let upper, value > upper { return false }
        return true
    }

    /// True when neither limit is set.
    public var isOpen: Bool { lower == nil && upper == nil }
}

/// Which titles a query keeps. Every filter that is set must hold; a title
/// that lacks the value a filter looks at (no score, no year) is left out
/// by that filter.
///
/// Names (genres, people, studios) are compared through `MatchName`, so
/// spelling, case and accents do not matter.
public struct LibraryFilters: Codable, Hashable, Sendable {
    public enum Kinds: String, Codable, Hashable, Sendable, CaseIterable {
        case films, shows, both
    }

    /// What the app's history says about a title. A show is watched when
    /// every episode outside the specials is, in progress when some of it
    /// is, unwatched when none is.
    public enum WatchState: String, Codable, Hashable, Sendable, CaseIterable {
        case unwatched
        case inProgress
        case watched
    }

    public enum Availability: String, Codable, Hashable, Sendable, CaseIterable {
        /// Every title, greyed out or not.
        case everything
        /// Only titles with a copy online now: for a show, an episode.
        case onlineNow
    }

    /// A person, as any kind of credit when `kind` is nil.
    public struct Person: Codable, Hashable, Sendable {
        public var name: String
        public var kind: PersonKind?

        public init(name: String, kind: PersonKind? = nil) {
            self.name = name
            self.kind = kind
        }
    }

    public var kinds: Kinds
    /// Titles with any of these genres. Empty keeps every title.
    public var genres: [String]
    /// Titles with none of these genres.
    public var excludedGenres: [String]
    /// The year it came out: the release date's year, else the server's
    /// production year.
    public var years: Bounds<Int>?
    /// The release date (a show's first airing); a title with only a year
    /// counts from the 1st of January of it.
    public var released: Bounds<Date>?
    /// The lowest audience score kept, out of 10.
    public var minCommunityRating: Double?
    /// The lowest critics' score kept, out of 100.
    public var minCriticRating: Double?
    /// Titles with any of these age ratings, compared without case. Empty
    /// keeps every title.
    public var ageRatings: [String]
    /// The length in seconds; for a show, an episode's usual length.
    public var runtime: Bounds<TimeInterval>?
    /// Titles in any of these states. Empty keeps every title.
    public var watchStates: Set<WatchState>
    public var favouritesOnly: Bool
    public var availability: Availability
    /// Only titles with a 4K file: for a show, any episode's.
    public var only4K: Bool
    /// Only titles with an HDR file (Dolby Vision included).
    public var onlyHDR: Bool
    public var person: Person?
    public var studio: String?
    public var collection: CollectionID?

    public init(
        kinds: Kinds = .both,
        genres: [String] = [],
        excludedGenres: [String] = [],
        years: Bounds<Int>? = nil,
        released: Bounds<Date>? = nil,
        minCommunityRating: Double? = nil,
        minCriticRating: Double? = nil,
        ageRatings: [String] = [],
        runtime: Bounds<TimeInterval>? = nil,
        watchStates: Set<WatchState> = [],
        favouritesOnly: Bool = false,
        availability: Availability = .everything,
        only4K: Bool = false,
        onlyHDR: Bool = false,
        person: Person? = nil,
        studio: String? = nil,
        collection: CollectionID? = nil
    ) {
        self.kinds = kinds
        self.genres = genres
        self.excludedGenres = excludedGenres
        self.years = years
        self.released = released
        self.minCommunityRating = minCommunityRating
        self.minCriticRating = minCriticRating
        self.ageRatings = ageRatings
        self.runtime = runtime
        self.watchStates = watchStates
        self.favouritesOnly = favouritesOnly
        self.availability = availability
        self.only4K = only4K
        self.onlyHDR = onlyHDR
        self.person = person
        self.studio = studio
        self.collection = collection
    }

    /// Filters saved by an older version may lack fields added since; they
    /// read as not set.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kinds: try values.decodeIfPresent(Kinds.self, forKey: .kinds) ?? .both,
            genres: try values.decodeIfPresent([String].self, forKey: .genres) ?? [],
            excludedGenres: try values.decodeIfPresent([String].self, forKey: .excludedGenres) ?? [],
            years: try values.decodeIfPresent(Bounds<Int>.self, forKey: .years),
            released: try values.decodeIfPresent(Bounds<Date>.self, forKey: .released),
            minCommunityRating: try values.decodeIfPresent(Double.self, forKey: .minCommunityRating),
            minCriticRating: try values.decodeIfPresent(Double.self, forKey: .minCriticRating),
            ageRatings: try values.decodeIfPresent([String].self, forKey: .ageRatings) ?? [],
            runtime: try values.decodeIfPresent(Bounds<TimeInterval>.self, forKey: .runtime),
            watchStates: try values.decodeIfPresent(Set<WatchState>.self, forKey: .watchStates) ?? [],
            favouritesOnly: try values.decodeIfPresent(Bool.self, forKey: .favouritesOnly) ?? false,
            availability: try values.decodeIfPresent(Availability.self, forKey: .availability) ?? .everything,
            only4K: try values.decodeIfPresent(Bool.self, forKey: .only4K) ?? false,
            onlyHDR: try values.decodeIfPresent(Bool.self, forKey: .onlyHDR) ?? false,
            person: try values.decodeIfPresent(Person.self, forKey: .person),
            studio: try values.decodeIfPresent(String.self, forKey: .studio),
            collection: try values.decodeIfPresent(CollectionID.self, forKey: .collection)
        )
    }
}

/// The order of the answer, with the fields Jellyfin's own app sorts by.
///
/// Titles missing the value sorted by (no score, never played) always come
/// last, whichever the direction, in name order. Equal values are put in
/// name order (the sort title), so the order never changes by itself.
public struct LibrarySort: Codable, Hashable, Sendable {
    public enum Field: String, Codable, Hashable, Sendable, CaseIterable {
        /// The sort title, as the server gives it.
        case name
        case releaseDate
        case dateAdded
        case communityRating
        case criticRating
        /// From the youngest audience to the oldest; see `AgeRating`.
        case ageRating
        case runtime
        /// When it was last played, from the app's history. For a show,
        /// its most recently played episode.
        case datePlayed
        /// How many times it was played, from the app's history. The
        /// history keeps whether a film was played, not how often, so a
        /// film counts 1 or 0; a show counts its played episodes.
        case playCount
        /// A shuffle that stays put for a given `QueryContext.randomSeed`.
        case random

        /// The direction a field starts in when chosen: names from A, the
        /// rest from the newest, the highest, the most.
        public var defaultAscending: Bool {
            switch self {
            case .name, .ageRating, .runtime, .random: true
            case .releaseDate, .dateAdded, .communityRating, .criticRating, .datePlayed, .playCount: false
            }
        }
    }

    public var field: Field
    public var ascending: Bool

    public init(_ field: Field = .name, ascending: Bool? = nil) {
        self.field = field
        self.ascending = ascending ?? field.defaultAscending
    }
}
