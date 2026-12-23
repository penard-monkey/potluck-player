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
/// It reads each remote account's own played state and resume position,
/// for films and for episodes, and writes nothing back. What it reads only
/// fills gaps:
///
/// - **The app's own history always wins.** A film or an episode the app
///   has recorded anything for keeps the app's entry, however recent the
///   server's activity. `WatchEntry.winner` holds to that on every device.
/// - **When servers disagree** about a film or an episode, the most recent
///   activity wins.
/// - **Played** is the server's flag, or a position past nine tenths of the
///   film, the same rule as the app's own (`WatchEntry.playedFraction`).
/// - **Episodes** are saved under their show's ID with the season and
///   episode, so what was watched on one server counts for the same
///   episode on another. A file holding several episodes that the server
///   has as played marks each of them; one stopped partway through keeps
///   its position under the first.
///
/// **When it runs.** Once for each remote, on its own, when the remote is
/// added: `start()` watches the store. That it ran is remembered in the
/// history store and synced with it, so it does not run again at the next
/// launch, on another of the person's devices, or when the remote is signed
/// out and added again. Films and episodes are remembered apart, so a
/// remote imported before the app knew shows has its episodes imported
/// once. A remote that cannot be reached is tried again every
/// `retryInterval` until it answers. `importAgain` runs it on request.
public actor WatchHistoryImporter {
    /// Reads what a remote's account has watched.
    public typealias Fetch = @Sendable (RemoteID) async throws -> [RemotePlayState]
    /// Reads what a remote's account has watched of its shows.
    public typealias FetchEpisodes = @Sendable (RemoteID) async throws -> [RemoteEpisodePlayState]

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
    private let fetchEpisodes: FetchEpisodes
    private let retryInterval: Duration
    private var inFlight: Set<RemoteID> = []
    private var tasks: [Task<Void, Never>] = []

    /// `fetch` and `fetchEpisodes` replace asking the server; tests use
    /// them. With only `fetch` given, the remotes are taken to have no
    /// episodes watched.
    public init(
        store: RemoteStore,
        history: WatchHistoryStore,
        retryInterval: Duration = .seconds(60),
        fetch: Fetch? = nil,
        fetchEpisodes: FetchEpisodes? = nil
    ) {
        self.store = store
        self.history = history
        self.retryInterval = retryInterval
        self.fetchEpisodes = fetchEpisodes ?? { id in
            guard fetch == nil else { return [] }
            return try await ShowFetcher.playStates(from: store.connection(for: id))
        }
        self.fetch = fetch ?? { id in
            guard fetchEpisodes == nil else { return [] }
            return try await MovieFetcher.playStates(from: store.connection(for: id))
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
        inFlight.formUnion(remotes.map(\.id))
        await withTaskGroup(of: Void.self) { group in
            for (id, parts) in remotes {
                group.addTask { _ = try? await self.run(for: id, parts) }
            }
        }
        inFlight.subtract(remotes.map(\.id))
        try? await history.synchronize()
    }

    /// The parts of a remote's history: its films, its episodes.
    private struct Parts: OptionSet, Sendable {
        let rawValue: Int
        static let films = Parts(rawValue: 1)
        static let shows = Parts(rawValue: 2)
        static let all: Parts = [.films, .shows]
    }

    /// The remotes with something not imported yet, and what.
    private func due() async -> [(id: RemoteID, parts: Parts)] {
        let films = await history.importedRemotes
        let shows = await history.importedShowRemotes
        return await store.remotes.map(\.id).compactMap { id in
            var parts = Parts.all
            if films.contains(id) { parts.remove(.films) }
            if shows.contains(id) { parts.remove(.shows) }
            return parts.isEmpty || inFlight.contains(id) ? nil : (id, parts)
        }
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

    private func run(for id: RemoteID, _ parts: Parts = .all) async throws -> [WatchEntry] {
        var changed: [WatchEntry] = []
        // Each part is remembered once it is done, so one failing does not
        // make the other run again.
        var failure: (any Error)?
        if parts.contains(.films) {
            do { changed += try await importFilms(from: id) } catch { failure = error }
        }
        if parts.contains(.shows) {
            do { changed += try await importEpisodes(from: id) } catch { failure = error }
        }
        if let failure { throw failure }
        return changed
    }

    private func importFilms(from id: RemoteID) async throws -> [WatchEntry] {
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

    private func importEpisodes(from id: RemoteID) async throws -> [WatchEntry] {
        let states = try await fetchEpisodes(id)
        // Two files on one server can hold the same episode; the most
        // recent activity wins between them, as between servers.
        var entries: [MovieID: WatchEntry] = [:]
        var otherIDs: [MovieID: [MovieID]] = [:]
        for state in states {
            for (entry, others) in Self.entries(from: state) {
                entries[entry.id] = entries[entry.id].map { WatchEntry.winner($0, entry) } ?? entry
                otherIDs[entry.id] = others
            }
        }
        let changed = await history.fillGaps(with: entries.values.sorted { $0.id < $1.id }, otherIDs: otherIDs)
        await history.markShowsImported(from: id)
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

    /// The history entries for what a server remembers about one file of an
    /// episode, each with the episode's IDs under the show's other IDs.
    /// Empty when the account never played it.
    ///
    /// An entry is saved under the ID the merged catalog uses: the show's
    /// TMDB ID, else its TVDB ID, else its IMDb ID, else the remote's own
    /// series, followed by the season and episode. An episode with no
    /// number is saved under its own file, `copy:<remote>/<item>`.
    ///
    /// A file holding several episodes gives an entry for each when the
    /// server has it as played. Stopped partway through, it gives one, for
    /// the first episode, with the position in the file. Played before and
    /// stopped partway through again, the first has the position too.
    public static func entries(from state: RemoteEpisodePlayState) -> [(entry: WatchEntry, otherIDs: [MovieID])] {
        var isPlayed = state.isPlayed
        var position = max(0, state.position)
        guard isPlayed || position > 0 else { return [] }
        if let runtime = state.runtime, runtime > 0, position >= runtime * WatchEntry.playedFraction {
            isPlayed = true
            position = 0
        }

        func entry(_ id: MovieID, at position: TimeInterval) -> WatchEntry {
            WatchEntry(
                id: id,
                position: position,
                duration: state.runtime,
                isPlayed: isPlayed,
                updatedAt: state.lastPlayedAt ?? undated,
                origin: .imported
            )
        }

        let numbers = state.numbers
        guard !numbers.isEmpty else { return [(entry(.unmatched(state.copyID), at: position), [])] }
        let shared = ShowMerger.sharedIDs(tmdbID: state.showTMDBID, tvdbID: state.showTVDBID, imdbID: state.showIMDBID)
        let shows = shared.isEmpty ? [ShowID.unmatched(state.showCopyID)] : shared
        return (isPlayed ? numbers : Array(numbers.prefix(1))).map { number in
            (entry(.episode(number, of: shows[0]), at: number == numbers[0] ? position : 0), shows.dropFirst().map { .episode(number, of: $0) })
        }
    }
}
