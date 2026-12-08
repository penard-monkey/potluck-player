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

    /// The copy to play, or nil when no remote holding the film is online.
    public var nearestCopy: MovieCopy? {
        copies.first { $0.health.isOnline }?.copy
    }

    /// False when the film is to be shown greyed out.
    public var isPlayable: Bool { nearestCopy != nil }

    /// When a remote holding the film last answered: the most recent time
    /// among its copies. Meant for an unplayable film ("last seen …").
    public var lastSeen: Date? {
        copies.compactMap { status -> Date? in
            if case let .offline(lastSeen) = status.health { return lastSeen }
            return nil
        }.max()
    }

    public init(movie: MergedMovie, health: HealthSnapshot) {
        self.movie = movie
        let playable = CopyChooser.ranked(movie.copies, health: health)
        let playableIDs = Set(playable.map(\.id))
        let rest = movie.copies.filter { !playableIDs.contains($0.id) }
        self.copies = (playable + rest).map { CopyStatus(copy: $0, health: health[$0.remoteID] ?? .unknown) }
    }
}

/// The merged catalog that screens show: every film from every remote's
/// saved catalog, each with its availability.
///
/// It reads the catalog cache, so films on an offline remote stay listed,
/// and the health monitor, which says whether they can be played.
public actor MergedLibrary {
    private let store: RemoteStore
    private let health: HealthMonitor
    private let cache: CatalogCache

    public init(store: RemoteStore, health: HealthMonitor, cache: CatalogCache) {
        self.store = store
        self.health = health
        self.cache = cache
    }

    /// The merged catalog now.
    public func entries() async -> [LibraryEntry] {
        // A catalog left behind by a remote that is no longer in the profile
        // is not shown.
        let current = await Set(store.remotes.map(\.id))
        let catalogs = await cache.catalogs.filter { current.contains($0.remoteID) }
        let snapshot = await health.snapshot
        return MovieMerger.merge(catalogs).map { LibraryEntry(movie: $0, health: snapshot) }
    }

    public func entry(for id: MovieID) async -> LibraryEntry? {
        await entries().first { $0.movie.allIDs.contains(id) }
    }

    /// The merged catalog now, then again each time a remote changes state,
    /// a catalog is refreshed, or a remote is added or removed.
    public nonisolated func updates() -> AsyncStream<[LibraryEntry]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        for await _ in await self.health.updates() { await continuation.yield(self.entries()) }
                    }
                    group.addTask {
                        for await _ in await self.cache.updates() { await continuation.yield(self.entries()) }
                    }
                    group.addTask {
                        for await _ in await self.store.updates() { await continuation.yield(self.entries()) }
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
    /// is made on fresh information. Nil means no other copy is online.
    public func nextCopy(for id: MovieID, afterFailureOf failed: Set<CopyID>) async -> MovieCopy? {
        guard let movie = await entry(for: id)?.movie else { return nil }
        let snapshot = await health.check(Array(movie.remoteIDs))
        return CopyChooser.nearest(of: movie.copies, health: snapshot, excluding: failed)
    }
}
