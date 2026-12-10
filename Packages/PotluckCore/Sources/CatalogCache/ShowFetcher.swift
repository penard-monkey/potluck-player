// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import JellyfinAPI
import Remotes

/// Fetches every show a remote's account can see, with the episodes the
/// remote holds.
///
/// Like films, shows are asked for under the account's root, whichever
/// libraries they sit in. Two requests are made, one for the series and one
/// for all their episodes; seasons are not asked for, since each episode
/// carries its season's number. Episodes a server lists without having the
/// file ("missing episodes") are left out.
public enum ShowFetcher {
    static let pageSize = 200

    /// The remote's shows, sorted by title, each with its episodes in
    /// season and episode order. A series with no episode is left out.
    public static func shows(
        from connection: RemoteConnection,
        timeout: Duration = .seconds(30)
    ) async throws -> [ShowCopy] {
        async let series = items(
            .series, from: connection, fields: [.providerIDs, .sortName, .overview] + metadataFields, userData: false, timeout: timeout
        )
        async let episodes = items(
            .episode, from: connection, fields: [.providerIDs, .mediaSources, .overview, .dateCreated], userData: false, timeout: timeout
        )
        return try await assemble(series: series, episodes: episodes, on: connection.remote.id)
    }

    /// What the remote's account has watched of its shows: every episode it
    /// has played or stopped partway through, as the server remembers it.
    /// Nothing is changed on the server.
    public static func playStates(
        from connection: RemoteConnection,
        timeout: Duration = .seconds(30)
    ) async throws -> [RemoteEpisodePlayState] {
        async let series = items(.series, from: connection, fields: [.providerIDs], userData: false, timeout: timeout)
        async let episodes = items(.episode, from: connection, fields: [], userData: true, timeout: timeout)
        return try await playStates(series: series, episodes: episodes, on: connection.remote.id)
    }

    // MARK: Putting the answers together

    static func assemble(series: [ShowItem], episodes: [ShowItem], on remoteID: RemoteID) -> [ShowCopy] {
        var shows: [String: ShowCopy] = [:]
        for item in series { shows[item.Id] = item.show(on: remoteID) }
        for item in episodes {
            guard let seriesID = item.SeriesId else { continue }
            // An episode whose series was not listed still shows up, under
            // the series name the episode carries.
            var show = shows[seriesID]
                ?? ShowCopy(remoteID: remoteID, itemID: seriesID, title: item.SeriesName ?? "Untitled")
            show.episodes.append(item.episode(on: remoteID))
            shows[seriesID] = show
        }
        return shows.values
            .filter { !$0.episodes.isEmpty }
            .map { show in
                var show = show
                let firstEpisode = show.episodes.compactMap(\.dateAdded).min()
                if let firstEpisode, show.metadata.dateAdded.map({ firstEpisode < $0 }) ?? true {
                    show.metadata.dateAdded = firstEpisode
                }
                show.episodes.sort {
                    ($0.season ?? .max, $0.episode ?? .max, $0.itemID) < ($1.season ?? .max, $1.episode ?? .max, $1.itemID)
                }
                return show
            }
            .sorted { ($0.sortTitle, $0.itemID) < ($1.sortTitle, $1.itemID) }
    }

    static func playStates(series: [ShowItem], episodes: [ShowItem], on remoteID: RemoteID) -> [RemoteEpisodePlayState] {
        let shows = Dictionary(series.map { ($0.Id, $0) }, uniquingKeysWith: { first, _ in first })
        return episodes.compactMap { item in
            guard let seriesID = item.SeriesId else { return nil }
            let isPlayed = item.UserData?.Played ?? false
            let position = TimeInterval(item.UserData?.PlaybackPositionTicks ?? 0) / 10_000_000
            guard isPlayed || position > 0 else { return nil }
            let show = shows[seriesID]
            return RemoteEpisodePlayState(
                copyID: CopyID(remoteID: remoteID, itemID: item.Id),
                showCopyID: CopyID(remoteID: remoteID, itemID: seriesID),
                showTMDBID: show?.providerID("tmdb"),
                showTVDBID: show?.providerID("tvdb"),
                showIMDBID: show?.providerID("imdb"),
                season: item.ParentIndexNumber,
                episode: item.IndexNumber,
                lastEpisode: item.IndexNumberEnd,
                runtime: item.runtime,
                isPlayed: isPlayed,
                position: position,
                lastPlayedAt: MovieFetcher.date(item.UserData?.LastPlayedDate)
            )
        }
    }

    // MARK: Asking

    private static func items(
        _ kind: BaseItemKind,
        from connection: RemoteConnection,
        fields: [ItemFields],
        userData: Bool,
        timeout: Duration
    ) async throws -> [ShowItem] {
        var items: [ShowItem] = []
        var seen: Set<String> = []
        var startIndex = 0

        while true {
            var parameters = Paths.GetItemsParameters()
            parameters.includeItemTypes = [kind]
            parameters.isRecursive = true
            parameters.fields = fields
            // A fixed order, so no item is skipped between two pages.
            parameters.sortBy = kind == .episode
                ? [.seriesSortName, .parentIndexNumber, .indexNumber, .sortName]
                : [.sortName]
            parameters.enableUserData = userData
            if kind == .episode { parameters.isMissing = false }
            parameters.startIndex = startIndex
            parameters.limit = pageSize

            let page: ShowItemsPage = try await connection.decoded(
                for: Paths.getItems(parameters: parameters), timeout: timeout
            )
            for item in page.Items where !item.isVirtual && seen.insert(item.Id).inserted {
                items.append(item)
            }

            startIndex += page.Items.count
            if page.Items.isEmpty || startIndex >= (page.TotalRecordCount ?? 0) { break }
        }
        return items
    }
}

/// What a server remembers about its account watching one file of an
/// episode.
public struct RemoteEpisodePlayState: Sendable, Hashable {
    /// The episode's file on the remote.
    public var copyID: CopyID
    /// The series the episode belongs to on the remote.
    public var showCopyID: CopyID
    /// The show's IDs, when the server knows them.
    public var showTMDBID: String?
    public var showTVDBID: String?
    public var showIMDBID: String?
    public var season: Int?
    public var episode: Int?
    /// The last episode in the file, for a file holding several.
    public var lastEpisode: Int?
    /// The file's length in seconds.
    public var runtime: TimeInterval?
    /// The server's own "played" flag.
    public var isPlayed: Bool
    /// The server's resume position, in seconds.
    public var position: TimeInterval
    /// When the account last played it there, when the server says.
    public var lastPlayedAt: Date?

    public init(
        copyID: CopyID,
        showCopyID: CopyID,
        showTMDBID: String? = nil,
        showTVDBID: String? = nil,
        showIMDBID: String? = nil,
        season: Int?,
        episode: Int?,
        lastEpisode: Int? = nil,
        runtime: TimeInterval? = nil,
        isPlayed: Bool = false,
        position: TimeInterval = 0,
        lastPlayedAt: Date? = nil
    ) {
        self.copyID = copyID
        self.showCopyID = showCopyID
        self.showTMDBID = showTMDBID
        self.showTVDBID = showTVDBID
        self.showIMDBID = showIMDBID
        self.season = season
        self.episode = episode
        self.lastEpisode = lastEpisode
        self.runtime = runtime
        self.isPlayed = isPlayed
        self.position = position
        self.lastPlayedAt = lastPlayedAt
    }

    /// Every episode the file holds, in order.
    public var numbers: [EpisodeNumber] {
        EpisodeCopy.numbers(season: season, episode: episode, lastEpisode: lastEpisode)
    }
}

/// The few fields of the server's answer that the app keeps, for a series
/// or an episode.
struct ShowItem: Decodable, ServerMetadataItem {
    struct PlayState: Decodable {
        let Played: Bool?
        let PlaybackPositionTicks: Int64?
        let LastPlayedDate: String?
    }

    var Id: String
    var Name: String?
    var SortName: String?
    var OriginalTitle: String?
    var ProductionYear: Int?
    var ProviderIds: [String: String?]?
    var RunTimeTicks: Int64?
    var Overview: String?
    var ImageTags: [String: String]?
    var MediaSources: [ServerSource]?
    var Genres: [String]?
    var People: [ServerPerson]?
    var Studios: [ServerNamed]?
    var Tags: [String]?
    var OfficialRating: String?
    var CommunityRating: Double?
    var CriticRating: Double?
    var DateCreated: String?
    var PremiereDate: String?
    var LocationType: String?
    var UserData: PlayState?
    // Episodes only.
    var SeriesId: String?
    var SeriesName: String?
    var ParentIndexNumber: Int?
    var IndexNumber: Int?
    var IndexNumberEnd: Int?

    /// True for an episode the server lists without having its file.
    var isVirtual: Bool { LocationType?.caseInsensitiveCompare("Virtual") == .orderedSame }

    /// Jellyfin counts time in ticks of 100 nanoseconds.
    var runtime: TimeInterval? { RunTimeTicks.map { TimeInterval($0) / 10_000_000 } }

    func providerID(_ name: String) -> String? {
        let match = ProviderIds?.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }
        guard let value = match?.value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        return value
    }

    func show(on remoteID: RemoteID) -> ShowCopy {
        ShowCopy(
            remoteID: remoteID,
            itemID: Id,
            title: Name ?? "Untitled",
            sortTitle: SortName,
            year: ProductionYear,
            tmdbID: providerID("tmdb"),
            tvdbID: providerID("tvdb"),
            imdbID: providerID("imdb"),
            overview: Overview,
            posterTag: ImageTags?["Primary"],
            runtime: runtime,
            metadata: metadata
        )
    }

    func episode(on remoteID: RemoteID) -> EpisodeCopy {
        EpisodeCopy(
            remoteID: remoteID,
            itemID: Id,
            title: Name ?? "Untitled",
            season: ParentIndexNumber,
            episode: IndexNumber,
            lastEpisode: IndexNumberEnd,
            tmdbID: providerID("tmdb"),
            tvdbID: providerID("tvdb"),
            imdbID: providerID("imdb"),
            runtime: runtime,
            overview: Overview,
            imageTag: ImageTags?["Primary"],
            sources: (MediaSources ?? []).compactMap(\.source),
            dateAdded: MovieFetcher.date(DateCreated)
        )
    }
}

struct ShowItemsPage: Decodable {
    let Items: [ShowItem]
    let TotalRecordCount: Int?
}
