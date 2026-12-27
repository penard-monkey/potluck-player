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

/// One playback of one copy of a film or of an episode: remembers the
/// position in the app's watch history and tells the server that the stream
/// is in use.
///
/// The server is told when playback starts, progresses and stops, so it can
/// run the stream properly. It is never asked to mark anything played. A
/// server keeps a resume point of its own from these reports; playback
/// ignores it, and only `WatchHistoryImporter` ever reads it.
///
/// When a copy fails, end its session with `stopped(at:)` and start a new
/// session for the next copy from the same position.
public actor PlaybackSession {
    /// The ID history is saved under: the film's, or the episode's.
    public let movieID: MovieID
    /// The copy being played.
    public let copyID: CopyID

    /// Every history ID the file counts for, `movieID` first. More than one
    /// only for a file holding several episodes.
    private let historyIDs: [MovieID]
    /// Every ID the title played is known by: it may have been watched
    /// before under another than it is kept under now.
    private let otherIDs: [MovieID]
    private let mediaSourceID: String?
    private let runtime: TimeInterval?

    /// Nil for a downloaded file played on the device: only history is
    /// kept, and no server is told.
    private let connection: RemoteConnection?
    private let history: WatchHistoryStore
    private let reportInterval: Duration
    /// What the reports are tied to on the server. For a converted stream,
    /// the one its address carries, so the server ties the conversion to
    /// this playback and ends it when the playback stops.
    public nonisolated let playSessionID: String
    /// Whether the server converts the stream (HLS at a level) rather than
    /// sending the file as it is.
    private let isConverted: Bool
    private var lastReport: ContinuousClock.Instant?
    private var wasPaused = false
    /// Set by a start with no picture yet: the first position saves the
    /// place.
    private var owesPlace = false

    /// `connection` must be the connection to the remote that holds `copy`,
    /// or nil when the file played is a download on the device.
    /// Progress is saved and reported at most once per `reportInterval`,
    /// however often the player announces its position.
    public init(
        movie: MergedMovie,
        copy: MovieCopy,
        connection: RemoteConnection?,
        history: WatchHistoryStore,
        reportInterval: Duration = .seconds(10),
        playSessionID: String = UUID().uuidString,
        isConverted: Bool = false
    ) {
        self.playSessionID = playSessionID
        self.isConverted = isConverted
        self.movieID = movie.id
        self.copyID = copy.id
        self.historyIDs = [movie.id]
        self.otherIDs = movie.allIDs
        self.mediaSourceID = copy.sources.first?.id
        self.runtime = copy.runtime
        self.connection = connection
        self.history = history
        self.reportInterval = reportInterval
    }

    /// A playback of `copy`, one of `episode`'s files. The position is kept
    /// under the episode. When the file holds several episodes, all of them
    /// are watched once the file has been.
    public init(
        episode: MergedEpisode,
        copy: EpisodeCopy,
        connection: RemoteConnection?,
        history: WatchHistoryStore,
        reportInterval: Duration = .seconds(10),
        playSessionID: String = UUID().uuidString,
        isConverted: Bool = false
    ) {
        self.playSessionID = playSessionID
        self.isConverted = isConverted
        self.movieID = episode.id
        self.copyID = copy.id
        self.historyIDs = episode.historyIDs(playing: copy)
        self.otherIDs = episode.allIDs
        self.mediaSourceID = copy.sources.first?.id
        // The file's length, which for a file of several episodes is all
        // of them.
        self.runtime = copy.runtime ?? episode.runtime
        self.connection = connection
        self.history = history
        self.reportInterval = reportInterval
    }

    /// Playback started at `position`. Returns whether the server was told.
    ///
    /// `savesPlace` is false when the stream was only asked for: a title
    /// that never shows a picture leaves no trace in the history. The first
    /// `progressed` saves the place then.
    @discardableResult
    public func started(at position: Duration, savesPlace: Bool = true) async -> Bool {
        if savesPlace {
            await history.record(position: position.seconds, duration: runtime, forEpisodes: historyIDs, otherIDs: otherIDs)
        } else {
            owesPlace = true
        }
        lastReport = .now
        let state = state(at: position, isPaused: false)
        return await tell { try await $0.send(Paths.reportPlaybackStart(state), timeout: $1) }
    }

    /// Playback reached `position`. Call it as often as the player reports;
    /// most calls do nothing. Returns whether the server was told.
    @discardableResult
    public func progressed(to position: Duration, isPaused: Bool = false) async -> Bool {
        if owesPlace {
            owesPlace = false
            await history.record(position: position.seconds, duration: runtime, forEpisodes: historyIDs, otherIDs: otherIDs)
        }
        let due = lastReport.map { ContinuousClock.now - $0 >= reportInterval } ?? true
        guard due || isPaused != wasPaused else { return false }
        lastReport = .now
        wasPaused = isPaused
        await history.record(position: position.seconds, duration: runtime, forEpisodes: historyIDs, otherIDs: otherIDs)
        let state = state(at: position, isPaused: isPaused)
        return await tell { try await $0.send(Paths.reportPlaybackProgress(state), timeout: $1) }
    }

    /// Playback of this copy ended at `position`, by choice, at the end of
    /// the film or through a failure. Returns whether the server was told;
    /// a server that has dropped cannot be, and that is fine.
    ///
    /// `savesPlace` is false for a title that never showed a picture.
    @discardableResult
    public func stopped(at position: Duration, savesPlace: Bool = true) async -> Bool {
        owesPlace = false
        if savesPlace {
            await history.record(position: position.seconds, duration: runtime, forEpisodes: historyIDs, otherIDs: otherIDs)
        }
        let stop = PlaybackStopInfo(
            itemID: copyID.itemID,
            mediaSourceID: mediaSourceID,
            playSessionID: playSessionID,
            positionTicks: Self.ticks(position)
        )
        return await tell { try await $0.send(Paths.reportPlaybackStopped(stop), timeout: $1) }
    }

    private func state(at position: Duration, isPaused: Bool) -> PlaybackStateInfo {
        PlaybackStateInfo(
            canSeek: true,
            isPaused: isPaused,
            itemID: copyID.itemID,
            mediaSourceID: mediaSourceID,
            playMethod: isConverted ? .transcode : .directPlay,
            playSessionID: playSessionID,
            positionTicks: Self.ticks(position)
        )
    }

    /// Reports are given five seconds: a server that has dropped must not
    /// hold up moving to the next copy.
    private func tell(_ report: (RemoteConnection, Duration) async throws -> Void) async -> Bool {
        guard let connection else { return false }
        return (try? await report(connection, .seconds(5))) != nil
    }

    /// Jellyfin counts time in ticks of 100 nanoseconds.
    private static func ticks(_ position: Duration) -> Int {
        Int(position.seconds * 10_000_000)
    }
}
