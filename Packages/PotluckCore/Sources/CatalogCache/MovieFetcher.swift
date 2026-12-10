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
        try await items(from: connection, fields: [.providerIDs, .mediaSources, .sortName, .overview] + metadataFields, userData: false, timeout: timeout)
            .map { $0.copy(on: connection.remote.id) }
    }

    /// What the remote's account has watched: every film it has played or
    /// stopped partway through, as the server remembers it. Films the
    /// account never touched are left out. Nothing is changed on the server.
    public static func playStates(
        from connection: RemoteConnection,
        timeout: Duration = .seconds(30)
    ) async throws -> [RemotePlayState] {
        try await items(from: connection, fields: [.providerIDs], userData: true, timeout: timeout)
            .compactMap { $0.playState(on: connection.remote.id) }
    }

    private static func items(
        from connection: RemoteConnection,
        fields: [ItemFields],
        userData: Bool,
        timeout: Duration
    ) async throws -> [ItemsPage.Item] {
        var items: [ItemsPage.Item] = []
        var seen: Set<String> = []
        var startIndex = 0

        while true {
            var parameters = Paths.GetItemsParameters()
            parameters.includeItemTypes = [.movie]
            parameters.isRecursive = true
            parameters.fields = fields
            parameters.sortBy = [.sortName]
            parameters.enableUserData = userData
            parameters.startIndex = startIndex
            parameters.limit = pageSize

            let page: ItemsPage = try await connection.decoded(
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

    /// Reads a date as Jellyfin writes it: ISO 8601 with up to seven digits
    /// of fraction, such as `2026-12-07T15:04:05.1234567Z`. A date with no
    /// time zone is taken as UTC.
    static func date(_ text: String?) -> Date? {
        guard var whole = text?.trimmingCharacters(in: .whitespaces), !whole.isEmpty else { return nil }
        var fraction = 0.0
        if let dot = whole.firstIndex(of: ".") {
            let after = whole[whole.index(after: dot)...]
            let digits = after.prefix { $0.isNumber }
            fraction = Double("0.\(digits)") ?? 0
            whole = String(whole[..<dot]) + after.dropFirst(digits.count)
        }
        if let time = whole.split(separator: "T").last, !time.contains(where: { "Zz+-".contains($0) }) {
            whole += "Z"
        }
        guard let date = try? Date(whole, strategy: .iso8601) else { return nil }
        return date.addingTimeInterval(fraction)
    }
}

/// What a server remembers about its account watching one copy of a film.
public struct RemotePlayState: Sendable, Hashable {
    public var copyID: CopyID
    public var tmdbID: String?
    public var imdbID: String?
    /// The film's length in seconds.
    public var runtime: TimeInterval?
    /// The server's own "played" flag.
    public var isPlayed: Bool
    /// The server's resume position, in seconds.
    public var position: TimeInterval
    /// When the account last played it there, when the server says.
    public var lastPlayedAt: Date?

    public init(
        copyID: CopyID,
        tmdbID: String? = nil,
        imdbID: String? = nil,
        runtime: TimeInterval? = nil,
        isPlayed: Bool = false,
        position: TimeInterval = 0,
        lastPlayedAt: Date? = nil
    ) {
        self.copyID = copyID
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.runtime = runtime
        self.isPlayed = isPlayed
        self.position = position
        self.lastPlayedAt = lastPlayedAt
    }
}

/// The few fields of the server's answer that the app keeps.
private struct ItemsPage: Decodable {
    struct Item: Decodable, ServerMetadataItem {
        struct PlayState: Decodable {
            let Played: Bool?
            let PlaybackPositionTicks: Int64?
            let LastPlayedDate: String?
        }

        let Id: String
        let UserData: PlayState?
        let Name: String?
        let SortName: String?
        let OriginalTitle: String?
        let ProductionYear: Int?
        let ProviderIds: [String: String?]?
        let RunTimeTicks: Int64?
        let Overview: String?
        let ImageTags: [String: String]?
        let MediaSources: [ServerSource]?
        let Genres: [String]?
        let People: [ServerPerson]?
        let Studios: [ServerNamed]?
        let Tags: [String]?
        let OfficialRating: String?
        let CommunityRating: Double?
        let CriticRating: Double?
        let DateCreated: String?
        let PremiereDate: String?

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
                sources: (MediaSources ?? []).compactMap(\.source),
                tmdbCollectionID: providerID("TmdbCollection"),
                metadata: metadata
            )
        }

        func playState(on remoteID: RemoteID) -> RemotePlayState? {
            let isPlayed = UserData?.Played ?? false
            let position = TimeInterval(UserData?.PlaybackPositionTicks ?? 0) / 10_000_000
            guard isPlayed || position > 0 else { return nil }
            return RemotePlayState(
                copyID: CopyID(remoteID: remoteID, itemID: Id),
                tmdbID: providerID("tmdb"),
                imdbID: providerID("imdb"),
                runtime: RunTimeTicks.map { TimeInterval($0) / 10_000_000 },
                isPlayed: isPlayed,
                position: position,
                lastPlayedAt: MovieFetcher.date(UserData?.LastPlayedDate)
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
