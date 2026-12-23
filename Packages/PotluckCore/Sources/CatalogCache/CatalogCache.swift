// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes

/// Each remote's catalog, saved on the device.
///
/// The saved copy is what the app shows. A refresh replaces it; while a
/// remote is offline nothing touches it, so its films stay listed.
public actor CatalogCache {
    /// The format of the files written now. A file of another version is
    /// not read: its remote's catalog is fetched again at the next refresh.
    /// 2 added metadata (genres, people, ratings, date added), the picture
    /// of each file, and collections. 3 added original titles.
    /// 4 added collections' overviews. 5 added the shape of a picture whose
    /// pixels are not square.
    static let version = 5

    /// What a catalog file holds. The version lets a later format ignore
    /// files it cannot read and fetch them again.
    private struct File: Codable {
        var version = CatalogCache.version
        var catalog: RemoteCatalog
    }

    private let directory: URL
    private var saved: [RemoteID: RemoteCatalog] = [:]
    private let changes = Broadcast<[RemoteCatalog]>()

    /// Reads whatever was saved in `directory` before, one file per remote.
    public init(directory: URL) {
        self.directory = directory
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let decoded = try? decoder.decode(File.self, from: data),
                  decoded.version == Self.version
            else { continue }
            saved[decoded.catalog.remoteID] = decoded.catalog
        }
    }

    /// Every saved catalog, in a stable order.
    public var catalogs: [RemoteCatalog] {
        saved.values.sorted { $0.remoteID < $1.remoteID }
    }

    public func catalog(for id: RemoteID) -> RemoteCatalog? {
        saved[id]
    }

    /// The saved catalogs now, then again each time one changes.
    public func updates() -> AsyncStream<[RemoteCatalog]> {
        changes.stream(startingWith: catalogs)
    }

    /// Fetches a remote's films and shows and saves them in place of the
    /// old copy. When either fetch fails the old copy stays as it was.
    @discardableResult
    public func refresh(from connection: RemoteConnection) async throws -> RemoteCatalog {
        async let movies = MovieFetcher.movies(from: connection)
        async let shows = ShowFetcher.shows(from: connection)
        async let collections = CollectionFetcher.collections(from: connection)
        let catalog = try await RemoteCatalog(
            remoteID: connection.remote.id, movies: movies, shows: shows, collections: collections, fetchedAt: Date()
        )
        try save(catalog)
        return catalog
    }

    public func save(_ catalog: RemoteCatalog) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(File(catalog: catalog))
        try data.write(to: file(for: catalog.remoteID), options: .atomic)
        let before = saved[catalog.remoteID]
        saved[catalog.remoteID] = catalog
        if before?.movies != catalog.movies || before?.shows != catalog.shows || before?.collections != catalog.collections {
            changes.send(catalogs)
        }
    }

    /// Forgets a remote's catalog, when the remote is signed out.
    public func remove(_ id: RemoteID) {
        try? FileManager.default.removeItem(at: file(for: id))
        if saved.removeValue(forKey: id) != nil { changes.send(catalogs) }
    }

    private func file(for id: RemoteID) -> URL {
        // Remote IDs are made of server and account IDs, which are hex; any
        // other character is replaced so the name is always a plain file name.
        let name = String(id.rawValue.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
        return directory.appending(path: "\(name).json", directoryHint: .notDirectory)
    }
}
