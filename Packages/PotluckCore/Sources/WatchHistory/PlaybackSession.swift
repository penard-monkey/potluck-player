// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import JellyfinAPI
import Merging
import Remotes

/// One playback of one copy of a film: remembers the position in the app's
/// watch history and tells the server that the stream is in use.
///
/// The server is told when playback starts, progresses and stops, so it can
/// run the stream properly. It is never asked to mark anything played, and
/// the app never reads the server's own played state; a server keeps a
/// resume point of its own from these reports, which the app ignores.
///
/// When a copy fails, end its session with `stopped(at:)` and start a new
/// session for the next copy from the same position.
public actor PlaybackSession {
    public let movieID: MovieID
    public let copy: MovieCopy

    private let connection: RemoteConnection
    private let history: WatchHistoryStore
    private let reportInterval: Duration
    private let playSessionID = UUID().uuidString
    private var lastReport: ContinuousClock.Instant?
    private var wasPaused = false

    /// `connection` must be the connection to the remote that holds `copy`.
    /// Progress is saved and reported at most once per `reportInterval`,
    /// however often the player announces its position.
    public init(
        movie: MergedMovie,
        copy: MovieCopy,
        connection: RemoteConnection,
        history: WatchHistoryStore,
        reportInterval: Duration = .seconds(10)
    ) {
        self.movieID = movie.id
        self.copy = copy
        self.connection = connection
        self.history = history
        self.reportInterval = reportInterval
    }

    /// Playback started at `position`. Returns whether the server was told.
    @discardableResult
    public func started(at position: Duration) async -> Bool {
        await history.record(position: position.seconds, duration: copy.runtime, for: movieID)
        lastReport = .now
        let state = state(at: position, isPaused: false)
        return await tell { try await $0.send(Paths.reportPlaybackStart(state), timeout: $1) }
    }

    /// Playback reached `position`. Call it as often as the player reports;
    /// most calls do nothing. Returns whether the server was told.
    @discardableResult
    public func progressed(to position: Duration, isPaused: Bool = false) async -> Bool {
        let due = lastReport.map { ContinuousClock.now - $0 >= reportInterval } ?? true
        guard due || isPaused != wasPaused else { return false }
        lastReport = .now
        wasPaused = isPaused
        await history.record(position: position.seconds, duration: copy.runtime, for: movieID)
        let state = state(at: position, isPaused: isPaused)
        return await tell { try await $0.send(Paths.reportPlaybackProgress(state), timeout: $1) }
    }

    /// Playback of this copy ended at `position`, by choice, at the end of
    /// the film or through a failure. Returns whether the server was told;
    /// a server that has dropped cannot be, and that is fine.
    @discardableResult
    public func stopped(at position: Duration) async -> Bool {
        await history.record(position: position.seconds, duration: copy.runtime, for: movieID)
        let stop = PlaybackStopInfo(
            itemID: copy.itemID,
            mediaSourceID: copy.sources.first?.id,
            playSessionID: playSessionID,
            positionTicks: Self.ticks(position)
        )
        return await tell { try await $0.send(Paths.reportPlaybackStopped(stop), timeout: $1) }
    }

    private func state(at position: Duration, isPaused: Bool) -> PlaybackStateInfo {
        PlaybackStateInfo(
            canSeek: true,
            isPaused: isPaused,
            itemID: copy.itemID,
            mediaSourceID: copy.sources.first?.id,
            playMethod: .directPlay,
            playSessionID: playSessionID,
            positionTicks: Self.ticks(position)
        )
    }

    /// Reports are given five seconds: a server that has dropped must not
    /// hold up moving to the next copy.
    private func tell(_ report: (RemoteConnection, Duration) async throws -> Void) async -> Bool {
        (try? await report(connection, .seconds(5))) != nil
    }

    /// Jellyfin counts time in ticks of 100 nanoseconds.
    private static func ticks(_ position: Duration) -> Int {
        Int(position.seconds * 10_000_000)
    }
}
