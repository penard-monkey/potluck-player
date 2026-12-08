// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import JellyfinAPI
import Remotes

/// Fetches every film a remote's account can see.
///
/// There is no library concept: the request asks for all films under the
/// account's root, whichever libraries they sit in.
public enum MovieFetcher {
    static let pageSize = 100

    public static func movies(
        from connection: RemoteConnection,
        timeout: Duration = .seconds(30)
    ) async throws -> [MovieCopy] {
        var movies: [MovieCopy] = []
        var seen: Set<String> = []
        var startIndex = 0

        while true {
            var parameters = Paths.GetItemsParameters()
            parameters.includeItemTypes = [.movie]
            parameters.isRecursive = true
            parameters.fields = [.providerIDs, .mediaSources, .sortName, .overview]
            parameters.sortBy = [.sortName]
            parameters.enableUserData = false
            parameters.startIndex = startIndex
            parameters.limit = pageSize

            let page: ItemsPage = try await connection.decoded(
                for: Paths.getItems(parameters: parameters), timeout: timeout
            )
            for item in page.Items where seen.insert(item.Id).inserted {
                movies.append(item.copy(on: connection.remote.id))
            }

            startIndex += page.Items.count
            if page.Items.isEmpty || startIndex >= (page.TotalRecordCount ?? 0) { break }
        }
        return movies
    }
}

/// The few fields of the server's answer that the app keeps.
private struct ItemsPage: Decodable {
    struct Item: Decodable {
        struct Source: Decodable {
            let Id: String?
            let Name: String?
            let Container: String?
            let Size: Int64?
        }

        let Id: String
        let Name: String?
        let SortName: String?
        let ProductionYear: Int?
        let ProviderIds: [String: String?]?
        let RunTimeTicks: Int64?
        let Overview: String?
        let ImageTags: [String: String]?
        let MediaSources: [Source]?

        func copy(on remoteID: RemoteID) -> MovieCopy {
            MovieCopy(
                remoteID: remoteID,
                itemID: Id,
                title: Name ?? "Untitled",
                sortTitle: SortName,
                year: ProductionYear,
                tmdbID: providerID("tmdb"),
                imdbID: providerID("imdb"),
                // Jellyfin counts time in ticks of 100 nanoseconds.
                runtime: RunTimeTicks.map { TimeInterval($0) / 10_000_000 },
                overview: Overview,
                posterTag: ImageTags?["Primary"],
                sources: (MediaSources ?? []).compactMap { source in
                    source.Id.map {
                        MovieCopy.Source(id: $0, name: source.Name, container: source.Container, sizeInBytes: source.Size)
                    }
                }
            )
        }

        private func providerID(_ name: String) -> String? {
            let match = ProviderIds?.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }
            guard let value = match?.value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
            return value
        }
    }

    let Items: [Item]
    let TotalRecordCount: Int?
}
