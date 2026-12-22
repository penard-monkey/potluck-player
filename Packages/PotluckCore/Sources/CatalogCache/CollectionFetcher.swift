// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import JellyfinAPI
import Remotes

/// Fetches the collections (BoxSets) a remote's account can see, each with
/// the films and series in it.
///
/// One request lists the collections and one more per collection lists its
/// members, a few at a time. A server that has made no collection costs one
/// request.
public enum CollectionFetcher {
    static let pageSize = 200
    /// How many collections' members are asked for at once.
    static let parallelRequests = 4

    public static func collections(
        from connection: RemoteConnection,
        timeout: Duration = .seconds(30)
    ) async throws -> [CollectionCopy] {
        let remoteID = connection.remote.id
        var parameters = Paths.GetItemsParameters()
        parameters.includeItemTypes = [.boxSet]
        parameters.isRecursive = true
        parameters.fields = [.providerIDs, .sortName, .overview]
        parameters.sortBy = [.sortName]
        parameters.enableUserData = false
        let boxSets = try await pages(from: connection, parameters: parameters, timeout: timeout)

        var members: [String: [String]] = [:]
        try await withThrowingTaskGroup(of: (String, [String]).self) { group in
            var pending = boxSets.map(\.Id)[...]
            func next() {
                guard let id = pending.popFirst() else { return }
                group.addTask {
                    var parameters = Paths.GetItemsParameters()
                    parameters.parentID = id
                    parameters.includeItemTypes = [.movie, .series]
                    parameters.sortBy = [.sortName]
                    parameters.enableUserData = false
                    parameters.enableImages = false
                    return (id, try await pages(from: connection, parameters: parameters, timeout: timeout).map(\.Id))
                }
            }
            for _ in 0 ..< parallelRequests { next() }
            while let (id, items) = try await group.next() {
                members[id] = items
                next()
            }
        }

        return boxSets.map { item in
            CollectionCopy(
                remoteID: remoteID,
                itemID: item.Id,
                name: item.Name?.nonEmpty ?? "Untitled",
                sortName: item.SortName,
                tmdbID: item.providerID("tmdb"),
                posterTag: item.ImageTags?["Primary"],
                overview: item.Overview?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
                memberItemIDs: members[item.Id] ?? []
            )
        }
    }

    private static func pages(
        from connection: RemoteConnection,
        parameters: Paths.GetItemsParameters,
        timeout: Duration
    ) async throws -> [CollectionItem] {
        var items: [CollectionItem] = []
        var seen: Set<String> = []
        var parameters = parameters
        var startIndex = 0
        while true {
            parameters.startIndex = startIndex
            parameters.limit = pageSize
            let page: CollectionItemsPage = try await connection.decoded(
                for: Paths.getItems(parameters: parameters), timeout: timeout
            )
            for item in page.Items where seen.insert(item.Id).inserted {
                items.append(item)
            }
            startIndex += page.Items.count
            if page.Items.isEmpty || startIndex >= (page.TotalRecordCount ?? 0) { break }
        }
        return items
    }
}

private struct CollectionItem: Decodable {
    let Id: String
    let Name: String?
    let SortName: String?
    let ProviderIds: [String: String?]?
    let Overview: String?
    let ImageTags: [String: String]?

    func providerID(_ name: String) -> String? {
        let match = ProviderIds?.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }
        return match?.value?.trimmingCharacters(in: .whitespaces).nonEmpty
    }
}

private struct CollectionItemsPage: Decodable {
    let Items: [CollectionItem]
    let TotalRecordCount: Int?
}
