// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import HealthChecks
import Remotes

/// A film in the merged catalog together with where it can be played now.
public struct LibraryEntry: Identifiable, Sendable, Equatable {
    /// One copy and the state of the remote that holds it.
    public struct CopyStatus: Sendable, Equatable {
        public let copy: MovieCopy
        public let health: RemoteHealth
    }

    public let movie: MergedMovie
    /// Every copy with its remote's state: playable ones first, nearest
    /// first, then the rest in a stable order.
    public let copies: [CopyStatus]

    public var id: MovieID { movie.id }

    /// The copy to play, or nil when no remote holding the film is online
    /// or reconnecting.
    public var nearestCopy: MovieCopy? {
        copies.first { $0.health.isAvailable }?.copy
    }

    /// True when the film is downloaded to this device, which plays it
    /// whatever the servers' state.
    public let isDownloaded: Bool

    /// False when the film is to be shown greyed out: no copy is online
    /// and it is not downloaded.
    public var isPlayable: Bool { isDownloaded || nearestCopy != nil }

    /// When a remote holding the film last answered: the most recent time
    /// among its copies. Meant for an unplayable film ("last seen …").
    public var lastSeen: Date? {
        copies.compactMap { status -> Date? in
            if case let .offline(lastSeen) = status.health { return lastSeen }
            return nil
        }.max()
    }

    /// `downloaded` holds the history IDs of every finished download.
    public init(movie: MergedMovie, health: HealthSnapshot, downloaded: Set<MovieID> = []) {
        self.movie = movie
        self.isDownloaded = !downloaded.isEmpty && movie.allIDs.contains(where: downloaded.contains)
        self.copies = CopyChooser.statuses(of: movie.copies, health: health).map {
            CopyStatus(copy: $0.copy, health: $0.health)
        }
    }
}

/// The merged catalog that screens show: every film and every show from
/// every remote's saved catalog, each with its availability.
///
/// It reads the catalog cache, so films and episodes on an offline remote
/// stay listed, and the health monitor, which says whether they can be
/// played.
public actor MergedLibrary {
    private let store: RemoteStore
    private let health: HealthMonitor
    private let cache: CatalogCache
    /// The history IDs of the finished downloads, which count as playable.
    private var downloaded: Set<MovieID> = []
    private let downloadChanges = Broadcast<Void>()

    public init(store: RemoteStore, health: HealthMonitor, cache: CatalogCache) {
        self.store = store
        self.health = health
        self.cache = cache
    }

    /// The merged films now.
    public func entries() async -> [LibraryEntry] {
        let (catalogs, snapshot) = await current()
        return MovieMerger.merge(catalogs).map { LibraryEntry(movie: $0, health: snapshot, downloaded: downloaded) }
    }

    public func entry(for id: MovieID) async -> LibraryEntry? {
        await entries().first { $0.movie.allIDs.contains(id) }
    }

    /// The merged films now, then again each time a remote changes state,
    /// a catalog is refreshed, or a remote is added or removed.
    public nonisolated func updates() -> AsyncStream<[LibraryEntry]> {
        updates { await self.entries() }
    }

    /// The merged shows now, each with the availability of every episode.
    public func shows() async -> [ShowEntry] {
        let (catalogs, snapshot) = await current()
        return ShowMerger.merge(catalogs).map { ShowEntry(show: $0, health: snapshot, downloaded: downloaded) }
    }

    public func show(for id: ShowID) async -> ShowEntry? {
        await shows().first { $0.show.allIDs.contains(id) }
    }

    /// The merged shows now, then again each time a remote changes state,
    /// a catalog is refreshed, or a remote is added or removed.
    public nonisolated func showUpdates() -> AsyncStream<[ShowEntry]> {
        updates { await self.shows() }
    }

    /// The whole merged catalog with its genres, people, collections and
    /// recently added, computed once. Screens that group or filter read it.
    public func index() async -> LibraryIndex {
        let (catalogs, snapshot) = await current()
        let movies = MovieMerger.merge(catalogs)
        let shows = ShowMerger.merge(catalogs)
        return LibraryIndex(
            movies: movies.map { LibraryEntry(movie: $0, health: snapshot, downloaded: downloaded) },
            shows: shows.map { ShowEntry(show: $0, health: snapshot, downloaded: downloaded) },
            collections: CollectionMerger.merge(catalogs, movies: movies, shows: shows)
        )
    }

    /// The index now, then again each time a remote changes state, a
    /// catalog is refreshed, or a remote is added or removed.
    public nonisolated func indexUpdates() -> AsyncStream<LibraryIndex> {
        updates { await self.index() }
    }

    /// Tells the library which films and episodes are downloaded. Screens
    /// are given new entries when it changes.
    public func setDownloaded(_ ids: Set<MovieID>) {
        guard ids != downloaded else { return }
        downloaded = ids
        downloadChanges.send(())
    }

    /// The saved catalogs of the profile's remotes, and their health.
    private func current() async -> ([RemoteCatalog], HealthSnapshot) {
        // A catalog left behind by a remote that is no longer in the profile
        // is not shown.
        let current = await Set(store.remotes.map(\.id))
        let catalogs = await cache.catalogs.filter { current.contains($0.remoteID) }
        return (catalogs, await health.snapshot)
    }

    private nonisolated func updates<Value: Sendable>(
        _ value: @escaping @Sendable () async -> Value
    ) -> AsyncStream<Value> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        for await _ in await self.health.updates() { await continuation.yield(value()) }
                    }
                    group.addTask {
                        for await _ in await self.cache.updates() { await continuation.yield(value()) }
                    }
                    group.addTask {
                        for await _ in await self.store.updates() { await continuation.yield(value()) }
                    }
                    group.addTask {
                        for await _ in self.downloadChanges.stream() { await continuation.yield(value()) }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The copy to carry on with when playback of a film fails.
    ///
    /// `failed` holds every copy that has failed so far in this playback.
    /// The remotes holding the film are checked again first, so the choice
    /// is made on fresh information. Only a remote answering now is taken:
    /// one reconnecting, often the one that just failed, is not. Nil means no
    /// other copy is online.
    public func nextCopy(for id: MovieID, afterFailureOf failed: Set<CopyID>) async -> MovieCopy? {
        guard let movie = await entry(for: id)?.movie else { return nil }
        let snapshot = await health.check(Array(movie.remoteIDs))
        return CopyChooser.nearest(of: movie.copies, health: snapshot, excluding: failed, answeringOnly: true)
    }

    /// The copy to carry on with when playback of an episode fails, chosen
    /// the same way as a film's. `episode` is the episode's history ID and
    /// `show` any ID of its show. The next copy may be a file on another
    /// remote that holds several episodes.
    public func nextCopy(
        for episode: MovieID,
        in show: ShowID,
        afterFailureOf failed: Set<CopyID>
    ) async -> EpisodeCopy? {
        guard let episode = await self.show(for: show)?.show.episode(for: episode) else { return nil }
        let snapshot = await health.check(Array(episode.remoteIDs))
        return CopyChooser.nearest(of: episode.copies, health: snapshot, excluding: failed, answeringOnly: true)
    }
}
