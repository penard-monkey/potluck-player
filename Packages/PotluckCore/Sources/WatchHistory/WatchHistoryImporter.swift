// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import Remotes

/// Brings what the person watched on their servers, before or outside the
/// app, into the app's watch history.
///
/// It reads each remote account's own played state and resume position and
/// writes nothing back. What it reads only fills gaps:
///
/// - **The app's own history always wins.** A film the app has recorded
///   anything for keeps the app's entry, however recent the server's
///   activity. `WatchEntry.winner` holds to that on every device.
/// - **When servers disagree** about a film, the most recent activity wins.
/// - **Played** is the server's flag, or a position past nine tenths of the
///   film, the same rule as the app's own (`WatchEntry.playedFraction`).
///
/// **When it runs.** Once for each remote, on its own, when the remote is
/// added: `start()` watches the store. That it ran is remembered in the
/// history store and synced with it, so it does not run again at the next
/// launch, on another of the person's devices, or when the remote is signed
/// out and added again. A remote that cannot be reached is tried again every
/// `retryInterval` until it answers. `importAgain` runs it on request.
public actor WatchHistoryImporter {
    /// Reads what a remote's account has watched.
    public typealias Fetch = @Sendable (RemoteID) async throws -> [RemotePlayState]

    /// What importing again from every remote did.
    public struct Outcome: Sendable, Equatable {
        /// The entries added or brought up to date.
        public var changed: [WatchEntry] = []
        /// The remotes that could not be read.
        public var failed: [RemoteID] = []
    }

    private let store: RemoteStore
    private let history: WatchHistoryStore
    private let fetch: Fetch
    private let retryInterval: Duration
    private var inFlight: Set<RemoteID> = []
    private var tasks: [Task<Void, Never>] = []

    /// `fetch` replaces asking the server; tests use it.
    public init(
        store: RemoteStore,
        history: WatchHistoryStore,
        retryInterval: Duration = .seconds(60),
        fetch: Fetch? = nil
    ) {
        self.store = store
        self.history = history
        self.retryInterval = retryInterval
        self.fetch = fetch ?? { id in
            try await MovieFetcher.playStates(from: store.connection(for: id))
        }
    }

    // MARK: On its own

    /// Starts importing from each remote as it is added.
    public func start() {
        guard tasks.isEmpty else { return }
        let retryInterval = retryInterval
        tasks = [
            Task { [weak self, store] in
                for await _ in await store.updates() {
                    await self?.importNew()
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: retryInterval)
                    await self?.importNew()
                }
            },
        ]
    }

    public func stop() {
        for task in tasks { task.cancel() }
        tasks = []
    }

    /// Imports from every remote that has not been imported from yet, and
    /// waits for the result. `start()` calls it; most calls do nothing.
    public func importNew() async {
        guard await !due().isEmpty else { return }
        // Another device may have imported from a remote already; its note
        // arrives through sync. When sync fails the import runs here too,
        // which is harmless: importing twice changes nothing.
        try? await history.synchronize()

        let remotes = await due()
        guard !remotes.isEmpty else { return }
        inFlight.formUnion(remotes)
        await withTaskGroup(of: Void.self) { group in
            for id in remotes {
                group.addTask { _ = try? await self.run(for: id) }
            }
        }
        inFlight.subtract(remotes)
        try? await history.synchronize()
    }

    private func due() async -> [RemoteID] {
        let imported = await history.importedRemotes
        return await store.remotes.map(\.id).filter { !imported.contains($0) && !inFlight.contains($0) }
    }

    // MARK: On request

    /// Imports from one remote again, whether or not it was imported from
    /// before. Returns the entries added or brought up to date. Entries the
    /// app recorded are left as they are.
    @discardableResult
    public func importAgain(from id: RemoteID) async throws -> [WatchEntry] {
        try await run(for: id)
    }

    /// Imports again from every remote.
    @discardableResult
    public func importAgain() async -> Outcome {
        var outcome = Outcome()
        for id in await store.remotes.map(\.id) {
            do {
                outcome.changed += try await run(for: id)
            } catch {
                outcome.failed.append(id)
            }
        }
        return outcome
    }

    private func run(for id: RemoteID) async throws -> [WatchEntry] {
        let states = try await fetch(id)
        var entries: [WatchEntry] = []
        var otherIDs: [MovieID: [MovieID]] = [:]
        for state in states {
            guard let entry = Self.entry(from: state) else { continue }
            entries.append(entry)
            otherIDs[entry.id] = Array(MovieMerger.sharedIDs(tmdbID: state.tmdbID, imdbID: state.imdbID).dropFirst())
        }
        let changed = await history.fillGaps(with: entries, otherIDs: otherIDs)
        await history.markImported(from: id)
        return changed
    }

    // MARK: Mapping

    /// The date given to activity the server has no date for. It is the
    /// oldest there is, so dated activity on another server wins over it.
    static let undated = Date(timeIntervalSince1970: 0)

    /// The history entry for what a server remembers, or nil when the
    /// account never played the film.
    ///
    /// The entry is saved under the ID the merged catalog uses: the film's
    /// TMDB ID, else its IMDb ID, else `copy:<remote>/<item>` for a film
    /// with neither.
    public static func entry(from state: RemotePlayState) -> WatchEntry? {
        var isPlayed = state.isPlayed
        var position = max(0, state.position)
        guard isPlayed || position > 0 else { return nil }
        if let runtime = state.runtime, runtime > 0, position >= runtime * WatchEntry.playedFraction {
            isPlayed = true
            position = 0
        }
        let id = MovieMerger.sharedIDs(tmdbID: state.tmdbID, imdbID: state.imdbID).first ?? .unmatched(state.copyID)
        return WatchEntry(
            id: id,
            position: position,
            duration: state.runtime,
            isPlayed: isPlayed,
            updatedAt: state.lastPlayedAt ?? undated,
            origin: .imported
        )
    }
}
