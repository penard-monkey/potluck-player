// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes

/// Identifies one remote's copy of a film: the remote and the item on it.
public struct CopyID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let remoteID: RemoteID
    public let itemID: String

    public init(remoteID: RemoteID, itemID: String) {
        self.remoteID = remoteID
        self.itemID = itemID
    }

    public var description: String { "\(remoteID)/\(itemID)" }
}

/// One remote's copy of a film, as saved in the catalog cache.
public struct MovieCopy: Codable, Sendable, Hashable, Identifiable {
    /// A file the server holds for the film. Most films have one.
    public struct Source: Codable, Sendable, Hashable {
        public var id: String
        public var name: String?
        public var container: String?
        public var sizeInBytes: Int64?
        /// The file's picture, when the server has read the file.
        public var video: VideoInfo?

        public init(
            id: String,
            name: String? = nil,
            container: String? = nil,
            sizeInBytes: Int64? = nil,
            video: VideoInfo? = nil
        ) {
            self.id = id
            self.name = name
            self.container = container
            self.sizeInBytes = sizeInBytes
            self.video = video
        }
    }

    public var id: CopyID
    public var title: String
    public var sortTitle: String
    public var year: Int?
    /// The film's ID at The Movie Database, when the server knows it.
    public var tmdbID: String?
    /// The film's ID at IMDb, when the server knows it.
    public var imdbID: String?
    /// The film's length in seconds.
    public var runtime: TimeInterval?
    public var overview: String?
    /// The tag of the poster image on the server, for building its address.
    public var posterTag: String?
    public var sources: [Source]
    /// The ID at The Movie Database of the collection the film belongs to
    /// (`TmdbCollection`), when the server knows it. Servers know it even
    /// when they have made no collection of it.
    public var tmdbCollectionID: String?
    /// Genres, people, ratings, date added and the rest.
    public var metadata: CatalogMetadata

    public init(
        remoteID: RemoteID,
        itemID: String,
        title: String,
        sortTitle: String? = nil,
        year: Int? = nil,
        tmdbID: String? = nil,
        imdbID: String? = nil,
        runtime: TimeInterval? = nil,
        overview: String? = nil,
        posterTag: String? = nil,
        sources: [Source] = [],
        tmdbCollectionID: String? = nil,
        metadata: CatalogMetadata = CatalogMetadata()
    ) {
        self.id = CopyID(remoteID: remoteID, itemID: itemID)
        self.title = title
        self.sortTitle = sortTitle ?? title.lowercased()
        self.year = year
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.runtime = runtime
        self.overview = overview
        self.posterTag = posterTag
        self.sources = sources
        self.tmdbCollectionID = tmdbCollectionID
        self.metadata = metadata
    }
}

/// Everything one remote's account can see, and when it was fetched.
public struct RemoteCatalog: Codable, Sendable, Equatable {
    public var remoteID: RemoteID
    public var movies: [MovieCopy]
    /// The remote's shows, each with the episodes the remote holds. Empty
    /// in a catalog saved before shows were fetched.
    public var shows: [ShowCopy]
    /// The remote's collections (BoxSets). Empty when it has made none.
    public var collections: [CollectionCopy]
    public var fetchedAt: Date

    public init(
        remoteID: RemoteID,
        movies: [MovieCopy],
        shows: [ShowCopy] = [],
        collections: [CollectionCopy] = [],
        fetchedAt: Date
    ) {
        self.remoteID = remoteID
        self.movies = movies
        self.shows = shows
        self.collections = collections
        self.fetchedAt = fetchedAt
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        remoteID = try values.decode(RemoteID.self, forKey: .remoteID)
        movies = try values.decode([MovieCopy].self, forKey: .movies)
        shows = try values.decodeIfPresent([ShowCopy].self, forKey: .shows) ?? []
        collections = try values.decodeIfPresent([CollectionCopy].self, forKey: .collections) ?? []
        fetchedAt = try values.decode(Date.self, forKey: .fetchedAt)
    }
}
