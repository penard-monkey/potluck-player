// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging

/// A film or an episode with every version of it that was downloaded or is
/// on its way.
public struct TitleDownloads: Sendable, Identifiable {
    /// The film, or the episode (the first in a file of several).
    public let item: DownloadItem
    /// Its versions, oldest first. Never empty.
    public let versions: [Download]

    public var id: MovieID { item.historyID }
    /// The film's title, or the show's, as it was when last downloaded.
    public var title: String { versions.last?.title ?? "" }
    /// "S1 E3 · Name", for an episode.
    public var detail: String? { versions.last?.detail }
    /// Those on the device.
    public var finished: [Download] { versions.filter(\.isDone) }
    public var isOnDevice: Bool { versions.contains(where: \.isDone) }

    /// Puts versions of one title together, each title where its first
    /// version is.
    static func grouped(_ downloads: [Download]) -> [TitleDownloads] {
        var order: [DownloadItem] = []
        var versions: [DownloadItem: [Download]] = [:]
        for download in downloads {
            if versions[download.item] == nil { order.append(download.item) }
            versions[download.item, default: []].append(download)
        }
        return order.map { item in
            TitleDownloads(item: item, versions: (versions[item] ?? []).sorted { $0.addedAt < $1.addedAt })
        }
    }
}

/// The downloads grouped for the screens: each film with its versions, each
/// show with its episodes by season, in episode order.
public enum DownloadGroup: Sendable, Identifiable {
    case film(TitleDownloads)
    case show(ShowDownloads)

    public struct ShowDownloads: Sendable, Identifiable {
        public let show: ShowID
        /// The show's title as it was when downloaded.
        public let title: String
        public let seasons: [Season]

        public var id: String { show.rawValue }
        public var episodes: [TitleDownloads] { seasons.flatMap(\.episodes) }
        public var downloads: [Download] { episodes.flatMap(\.versions) }
    }

    public struct Season: Sendable, Identifiable {
        /// Nil for episodes with no number.
        public let number: Int?
        public let episodes: [TitleDownloads]

        public var id: Int { number ?? -1 }
        public var downloads: [Download] { episodes.flatMap(\.versions) }
    }

    public var id: String {
        switch self {
        case let .film(film): "film/\(film.id.rawValue)"
        case let .show(show): "show/\(show.id)"
        }
    }

    /// Every version of the film, or of the show's episodes.
    public var downloads: [Download] {
        switch self {
        case let .film(film): film.versions
        case let .show(show): show.downloads
        }
    }

    /// How many films or episodes are on the device, each episode of a file
    /// holding several, and each once whatever its versions.
    public var titlesOnDevice: Int {
        Set(downloads.filter(\.isDone).flatMap(\.historyIDs)).count
    }

    /// Whether anything of it is on the device.
    public var isOnDevice: Bool { downloads.contains(where: \.isDone) }

    /// The newest download in it, for ordering.
    private var latest: Date {
        downloads.map(\.addedAt).max() ?? .distantPast
    }

    /// Groups `downloads`: the group with the newest download first; within
    /// a show, seasons in order (specials first, episodes with no number
    /// last) and episodes in order. `named` gives the ID the library knows a
    /// show by now, so that episodes downloaded under another of its IDs
    /// are with the rest.
    public static func grouped(_ downloads: [Download], named: (ShowID) -> ShowID = { $0 }) -> [DownloadGroup] {
        var films: [Download] = []
        var shows: [ShowID: [Download]] = [:]
        var showOrder: [ShowID] = []
        var names: [ShowID: ShowID] = [:]
        for download in downloads {
            switch download.item {
            case .film:
                films.append(download)
            case let .episode(_, id):
                let show = names[id] ?? named(id)
                names[id] = show
                if shows[show] == nil { showOrder.append(show) }
                shows[show, default: []].append(download)
            }
        }
        var groups = TitleDownloads.grouped(films).map(DownloadGroup.film)
        for show in showOrder {
            let episodes = shows[show] ?? []
            let bySeason = Dictionary(grouping: episodes) { $0.item.historyID.episode?.number.season }
            let seasons = bySeason.keys.sorted { ($0 ?? Int.max) < ($1 ?? Int.max) }.map { number in
                Season(number: number, episodes: TitleDownloads.grouped((bySeason[number] ?? []).sorted(by: Self.episodeOrder)))
            }
            let title = episodes.max(by: { $0.addedAt < $1.addedAt })?.title ?? ""
            groups.append(.show(ShowDownloads(show: show, title: title, seasons: seasons)))
        }
        return groups.sorted { $0.latest > $1.latest }
    }

    private static func episodeOrder(_ a: Download, _ b: Download) -> Bool {
        switch (a.item.historyID.episode?.number, b.item.historyID.episode?.number) {
        case let (x?, y?): x == y ? a.addedAt < b.addedAt : x < y
        case (_?, nil): true
        case (nil, _?): false
        case (nil, nil): a.addedAt < b.addedAt
        }
    }
}
