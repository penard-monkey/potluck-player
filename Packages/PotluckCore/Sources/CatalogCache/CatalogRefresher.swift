// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import HealthChecks
import Remotes

/// Keeps the catalog cache fresh in the background.
///
/// A remote's catalog is fetched when the remote comes online (at launch, or
/// back from being offline) and again every `interval` while it stays online.
/// Remotes that are offline or need sign-in are left alone, so their saved
/// catalogs keep being served. A catalog is removed when its remote is
/// signed out while the app runs; it is never removed just because the list
/// of remotes came up empty, as it does when the Keychain cannot be read yet.
public actor CatalogRefresher {
    private let store: RemoteStore
    private let health: HealthMonitor
    private let cache: CatalogCache
    private let interval: Duration

    private var refreshedAt: [RemoteID: ContinuousClock.Instant] = [:]
    private var inFlight: Set<RemoteID> = []
    private var known: Set<RemoteID> = []
    private var tasks: [Task<Void, Never>] = []

    public init(store: RemoteStore, health: HealthMonitor, cache: CatalogCache, interval: Duration = .seconds(15 * 60)) {
        self.store = store
        self.health = health
        self.cache = cache
        self.interval = interval
    }

    /// Starts refreshing in the background.
    public func start() {
        guard tasks.isEmpty else { return }
        tasks = [
            Task { [weak self, health] in
                for await snapshot in await health.updates() {
                    await self?.refreshDue(given: snapshot)
                }
            },
            Task { [weak self, store] in
                for await remotes in await store.updates() {
                    await self?.prune(keeping: Set(remotes.map(\.id)))
                }
            },
            Task { [weak self, health] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    guard let self else { return }
                    await self.refreshDue(given: health.snapshot)
                }
            },
        ]
    }

    public func stop() {
        for task in tasks { task.cancel() }
        tasks = []
    }

    /// Fetches every online remote's catalog now and waits for the result.
    public func refreshAll() async {
        let snapshot = await health.snapshot
        await withTaskGroup(of: Void.self) { group in
            for (id, state) in snapshot where state.isOnline {
                group.addTask { await self.refresh(id) }
            }
        }
    }

    private func refreshDue(given snapshot: HealthSnapshot) {
        let now = ContinuousClock.now
        for (id, state) in snapshot {
            guard state.isOnline else {
                // Fetch again as soon as it is back from offline; a blip
                // inside the grace window does not call for a new fetch.
                if !state.isAvailable { refreshedAt[id] = nil }
                continue
            }
            if let last = refreshedAt[id], now - last < interval { continue }
            Task { await refresh(id) }
        }
    }

    private func refresh(_ id: RemoteID) async {
        guard !inFlight.contains(id), let connection = try? await store.connection(for: id) else { return }
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        // A failed fetch is tried again at the next round.
        if (try? await cache.refresh(from: connection)) != nil {
            refreshedAt[id] = .now
        }
    }

    private func prune(keeping current: Set<RemoteID>) async {
        for id in known.subtracting(current) {
            await cache.remove(id)
            refreshedAt[id] = nil
        }
        known = current
    }
}
