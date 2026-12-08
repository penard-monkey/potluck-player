// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes

/// Two made-up remotes and a short way to describe their films.
enum Fixtures {
    static let a = RemoteID(rawValue: "server-a-user")
    static let b = RemoteID(rawValue: "server-b-user")
    static let c = RemoteID(rawValue: "server-c-user")

    static func copy(
        _ remote: RemoteID,
        _ item: String,
        _ title: String,
        year: Int? = nil,
        tmdb: String? = nil,
        imdb: String? = nil,
        runtime: TimeInterval? = nil
    ) -> MovieCopy {
        MovieCopy(remoteID: remote, itemID: item, title: title, year: year, tmdbID: tmdb, imdbID: imdb, runtime: runtime)
    }

    static func catalog(_ remote: RemoteID, _ movies: [MovieCopy]) -> RemoteCatalog {
        RemoteCatalog(remoteID: remote, movies: movies, fetchedAt: Date(timeIntervalSince1970: 0))
    }

    /// A folder of its own for one test, removed by the caller.
    static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "potluck-tests-\(UUID().uuidString)")
    }
}
