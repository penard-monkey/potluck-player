// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging

/// What the player had open, kept on this device so that the next launch
/// can bring it back, paused. IDs only: titles, servers and the list's
/// entries are looked up again in the catalog there is then.
public struct OpenPlayback: Codable, Sendable, Equatable {
    public enum Title: Codable, Sendable, Equatable {
        case film(MovieID)
        case episode(MovieID, show: ShowID)
    }

    /// The list it was played in. A shuffled one has the seed of its order;
    /// a playlist played from one of its rows, that row; one shuffled from
    /// there, also what it started with.
    public enum List: Codable, Sendable, Equatable {
        case show
        case collection(CollectionID, seed: UInt64?)
        case playlist(PlaylistID, seed: UInt64?, from: PlaylistItemID? = nil, first: MovieID? = nil)
    }

    public let title: Title
    public let list: List?
    /// Where it had got to, in seconds.
    public let position: TimeInterval
    /// Whether it was the mini player.
    public let isMini: Bool
    public let savedAt: Date
    /// The downloaded version the person had picked, by its download's ID;
    /// nil when Play chose what to play.
    public let version: UUID?

    public init(
        _ entry: PlaylistEntry, list: List?, position: TimeInterval, isMini: Bool, version: UUID? = nil, savedAt: Date = Date()
    ) {
        title = switch entry {
        case let .film(film): .film(film.id)
        case let .episode(episode, show): .episode(episode.id, show: show.id)
        }
        self.list = list
        self.position = position
        self.isMini = isMini
        self.savedAt = savedAt
        self.version = version
    }

    /// The film's or the episode's ID.
    public var titleID: MovieID {
        switch title {
        case let .film(id), let .episode(id, _): id
        }
    }

    /// The title as the catalog has it now; nil when it is gone.
    public func entry(in catalog: PlaylistCatalog) -> PlaylistEntry? {
        switch title {
        case let .film(id):
            return catalog.film(id).map(PlaylistEntry.film)
        case let .episode(id, showID):
            guard let show = catalog.show(showID), let episode = show.episode(for: id) else { return nil }
            return .episode(episode, of: show)
        }
    }

    /// How much later than this a change in history is one made elsewhere,
    /// and not this playback's own last save.
    static let ownSaves: TimeInterval = 30

    /// Where to take it up again, given what the history has for it now:
    /// watched further on another device since, from there. Nil when it was
    /// watched to its end or marked since, and is not to come back.
    public func place(given watched: WatchEntry?) -> TimeInterval? {
        guard let watched, watched.origin == .app, watched.updatedAt.timeIntervalSince(savedAt) > Self.ownSaves else {
            return position
        }
        return watched.position > 0 ? watched.position : nil
    }

    // MARK: On the device

    public static func load(from file: URL) -> OpenPlayback? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(OpenPlayback.self, from: $0) }
    }

    public func save(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
}
