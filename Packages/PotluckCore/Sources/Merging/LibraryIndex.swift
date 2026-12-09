// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation

/// The whole merged catalog at one moment, with the groupings screens need:
/// genres, people, collections, recently added. Made by
/// `MergedLibrary.index()`; every answer keeps the films' and shows' own
/// order (by title) unless it says otherwise.
public struct LibraryIndex: Sendable, Equatable {
    /// A genre and how many titles have it.
    public struct Genre: Sendable, Hashable, Identifiable {
        /// The spelling first met.
        public let name: String
        public let movieCount: Int
        public let showCount: Int

        public var id: MatchName { MatchName(name) }
        public var count: Int { movieCount + showCount }
    }

    /// A collection with its members' entries, in the collection's order.
    public struct Collection: Sendable, Equatable, Identifiable {
        public let collection: MergedCollection
        public let movies: [LibraryEntry]
        public let shows: [ShowEntry]

        public var id: CollectionID { collection.id }
    }

    public let movies: [LibraryEntry]
    public let shows: [ShowEntry]
    public let collections: [Collection]

    public init(movies: [LibraryEntry], shows: [ShowEntry], collections: [MergedCollection]) {
        self.movies = movies
        self.shows = shows
        let movieByID = Dictionary(movies.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let showByID = Dictionary(shows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.collections = collections.map { collection in
            Collection(
                collection: collection,
                movies: collection.movieIDs.compactMap { movieByID[$0] },
                shows: collection.showIDs.compactMap { showByID[$0] }
            )
        }
    }

    // MARK: Genres

    /// Every genre of any film or show, by name, with its counts.
    public var genres: [Genre] {
        var names: [MatchName: String] = [:]
        var counts: [MatchName: (movies: Int, shows: Int)] = [:]
        for movie in movies {
            for genre in movie.movie.metadata.genres {
                let id = MatchName(genre)
                if names[id] == nil { names[id] = genre }
                counts[id, default: (0, 0)].movies += 1
            }
        }
        for show in shows {
            for genre in show.show.metadata.genres {
                let id = MatchName(genre)
                if names[id] == nil { names[id] = genre }
                counts[id, default: (0, 0)].shows += 1
            }
        }
        return counts
            .map { Genre(name: names[$0.key]!, movieCount: $0.value.movies, showCount: $0.value.shows) }
            .sorted { ($0.id, $0.name) < ($1.id, $1.name) }
    }

    public func movies(inGenre genre: String) -> [LibraryEntry] {
        movies.filter { $0.movie.metadata.hasGenre(genre) }
    }

    public func shows(inGenre genre: String) -> [ShowEntry] {
        shows.filter { $0.show.metadata.hasGenre(genre) }
    }

    // MARK: People

    /// The films that credit the person, as any kind when `kind` is nil,
    /// by release date (else year), newest first.
    public func movies(with person: String, as kind: PersonKind? = nil) -> [LibraryEntry] {
        movies
            .filter { $0.movie.metadata.credits(person, as: kind) }
            .sorted { Self.released($0.movie) > Self.released($1.movie) }
    }

    /// The shows that credit the person, newest first.
    public func shows(with person: String, as kind: PersonKind? = nil) -> [ShowEntry] {
        shows
            .filter { $0.show.metadata.credits(person, as: kind) }
            .sorted { ($0.show.metadata.releaseDate ?? .distantPast) > ($1.show.metadata.releaseDate ?? .distantPast) }
    }

    /// Where the person's picture and details are, on every remote that
    /// lists them in any title, those with a picture first. For a person
    /// page's picture.
    public func copies(of person: String) -> [PersonCopy] {
        let name = MatchName(person)
        var seen: Set<PersonCopy> = []
        let all = (movies.map(\.movie.metadata) + shows.map(\.show.metadata))
            .flatMap(\.people)
            .filter { MatchName($0.name) == name }
            .flatMap(\.copies)
            .filter { seen.insert($0).inserted }
        return all.filter { $0.imageTag != nil } + all.filter { $0.imageTag == nil }
    }

    // MARK: Collections

    public func collection(_ id: CollectionID) -> Collection? {
        collections.first { $0.id == id }
    }

    /// The collections a film is in.
    public func collections(containing movie: MovieID) -> [Collection] {
        collections.filter { $0.collection.movieIDs.contains(movie) }
    }

    // MARK: Recently added

    /// Films by the date they first arrived on any remote, newest first.
    /// Films no server gives a date for are left out.
    public func recentlyAddedMovies(limit: Int? = nil) -> [LibraryEntry] {
        let dated = movies
            .filter { $0.movie.metadata.dateAdded != nil }
            .sorted { $0.movie.metadata.dateAdded! > $1.movie.metadata.dateAdded! }
        return limit.map { Array(dated.prefix($0)) } ?? dated
    }

    /// Shows by the date they first arrived on any remote, newest first.
    public func recentlyAddedShows(limit: Int? = nil) -> [ShowEntry] {
        let dated = shows
            .filter { $0.show.metadata.dateAdded != nil }
            .sorted { $0.show.metadata.dateAdded! > $1.show.metadata.dateAdded! }
        return limit.map { Array(dated.prefix($0)) } ?? dated
    }

    /// Shows by when their newest episode arrived, newest first: "new
    /// episodes". An episode counts from its first file on any remote.
    public func showsWithNewEpisodes(limit: Int? = nil) -> [ShowEntry] {
        let dated = shows
            .filter { $0.show.latestEpisodeAdded != nil }
            .sorted { $0.show.latestEpisodeAdded! > $1.show.latestEpisodeAdded! }
        return limit.map { Array(dated.prefix($0)) } ?? dated
    }

    private static func released(_ movie: MergedMovie) -> Date {
        if let date = movie.metadata.releaseDate { return date }
        guard let year = movie.year else { return .distantPast }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? .distantPast
    }
}
