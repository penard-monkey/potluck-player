// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import HealthChecks
import Merging
import Observation
import PlayerKit
import Remotes
import WatchHistory

/// One playback of a title, from pressing play to closing the player.
///
/// It plays the nearest online copy and, when that copy fails, carries on
/// from the same position on the next one. Each copy played gets its own
/// `PlaybackSession`, which saves the position in the app's history and
/// tells that copy's server the stream is in use.
@MainActor
@Observable
final class PlaybackModel: Identifiable {
    enum Phase: Equatable {
        /// A copy was asked for and has not shown a picture yet.
        case loading
        case playing
        case paused
        /// Every copy has dropped; waiting for a server to come back.
        case waiting(String)
        /// Nothing more can be done, with the reason.
        case failed(String)
        case ended
    }

    let movie: MergedMovie
    let player: any Player

    private(set) var phase: Phase = .loading
    private(set) var position: Duration
    /// The title's length, when the catalog knows it.
    let duration: Duration?
    /// The server the picture is coming from.
    private(set) var serverName = ""
    /// A short message to show for a few seconds, such as a change of server.
    private(set) var notice: String?
    /// The subtitles in the stream that is playing.
    private(set) var subtitleTracks: [PlayerTrack] = []

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let firstCopy: MovieCopy?
    @ObservationIgnored private var copy: MovieCopy?
    @ObservationIgnored private var session: PlaybackSession?
    /// Copies whose server dropped during this playback. They are tried
    /// again when nothing else is left, since servers come back.
    @ObservationIgnored private var dropped: Set<CopyID> = []
    /// Copies the engine could not play. They are not tried again.
    @ObservationIgnored private var unplayable: Set<CopyID> = []
    @ObservationIgnored private var lastMovement = ContinuousClock.now
    @ObservationIgnored private var isChangingCopy = false
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private let screen = ScreenAwake()

    init(entry: LibraryEntry, startAt: Duration, player: any Player, app: AppModel) {
        movie = entry.movie
        firstCopy = entry.nearestCopy
        position = startAt
        duration = entry.movie.runtime.map { .seconds($0) }
        self.app = app
        self.player = player
    }

    var isPaused: Bool { phase == .paused }

    // MARK: Starting and stopping

    func begin() {
        guard tasks.isEmpty else { return }
        screen.set(true)
        let events = player.events
        tasks = [
            Task { [weak self] in
                for await event in events { await self?.handle(event) }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    await self?.checkForStall()
                }
            },
        ]
        Task {
            guard let firstCopy else {
                phase = .failed("No server holding this is online.")
                return
            }
            await start(firstCopy)
        }
    }

    /// Ends the playback: saves the position and tells the server.
    func finish() async {
        for task in tasks { task.cancel() }
        tasks = []
        noticeTask?.cancel()
        screen.set(false)
        let last = player.position > .zero ? player.position : position
        player.stop()
        if phase != .ended { await session?.stopped(at: last) }
        session = nil
    }

    private func start(_ copy: MovieCopy) async {
        guard let connection = try? await app.store.connection(for: copy.remoteID),
              let url = connection.directStreamURL(itemID: copy.itemID, mediaSourceID: copy.sources.first?.id)
        else {
            await copyFailed(.connectionLost, at: position)
            return
        }
        self.copy = copy
        serverName = app.serverName(copy.remoteID)
        let session = PlaybackSession(movie: movie, copy: copy, connection: connection, history: app.history)
        self.session = session
        phase = .loading
        lastMovement = .now
        Log.playback("Playing \"\(movie.title)\" from \(serverName) at \(position.formattedAsTime)")
        player.play(url, from: position)
        let start = position
        Task { await session.started(at: start) }
    }

    // MARK: Controls

    func togglePause() {
        switch phase {
        case .playing, .loading:
            player.pause()
            phase = .paused
            report(isPaused: true)
        case .paused:
            player.resume()
            phase = .playing
            lastMovement = .now
            report(isPaused: false)
        default:
            break
        }
    }

    func seek(to target: Duration) {
        var target = max(.zero, target)
        if let duration { target = min(target, duration - .seconds(1)) }
        position = target
        lastMovement = .now
        Task { await player.seek(to: target) }
    }

    func skip(by amount: Duration) {
        seek(to: position + amount)
    }

    func selectSubtitles(_ id: PlayerTrack.ID?) {
        player.selectSubtitleTrack(id)
        subtitleTracks = player.subtitleTracks
    }

    /// Tries again after every copy failed, when the person asks.
    func retry() {
        guard case .waiting = phase else { return }
        Task { await lookForACopy() }
    }

    private func report(isPaused: Bool) {
        let position = position
        Task { [session] in await session?.progressed(to: position, isPaused: isPaused) }
    }

    // MARK: What the player says

    private func handle(_ event: PlayerEvent) async {
        switch event {
        case let .position(newPosition):
            if newPosition != position { lastMovement = .now }
            position = newPosition
            if player.subtitleTracks != subtitleTracks { subtitleTracks = player.subtitleTracks }
            if phase == .loading {
                phase = .playing
                Log.playback("Picture from \(serverName) at \(newPosition.formattedAsTime)")
            }
            let isPaused = isPaused
            Task { [session] in await session?.progressed(to: newPosition, isPaused: isPaused) }

        case .ended:
            Log.playback("\"\(movie.title)\" played to the end")
            phase = .ended
            // The very end counts as played whatever the catalog's length.
            await session?.stopped(at: duration ?? position)
            await app.history.setPlayed(true, for: movie.id)
            app.closePlayback()

        case let .failed(failure, failedAt):
            await copyFailed(failure, at: failedAt)
        }
    }

    /// An engine may sit on a dead connection without saying so. When the
    /// position has not moved for a while, the copy's server is checked, and
    /// if it does not answer the copy is treated as dropped.
    private func checkForStall() async {
        guard phase == .playing || phase == .loading, !isChangingCopy, let copy else { return }
        let patience: Duration = phase == .loading ? .seconds(15) : .seconds(6)
        guard ContinuousClock.now - lastMovement > patience else { return }
        let snapshot = await app.health.check([copy.remoteID])
        guard copy.id == self.copy?.id, phase == .playing || phase == .loading else { return }
        if snapshot[copy.remoteID]?.isOnline == true {
            // Slow, not gone. Give it the same time again.
            lastMovement = .now
        } else {
            Log.playback("No picture for \(patience.components.seconds) s and \(serverName) does not answer")
            await copyFailed(.connectionLost, at: position)
        }
    }

    // MARK: Carrying on from another copy

    private func copyFailed(_ failure: PlayerFailure, at failedAt: Duration) async {
        guard !isChangingCopy, phase != .ended else { return }
        isChangingCopy = true
        defer { isChangingCopy = false }

        let from = serverName
        // Keep the furthest point reached, so nothing is watched twice.
        position = failedAt > .zero ? failedAt : position
        Log.playback("Copy on \(from) failed (\(failure)) at \(position.formattedAsTime)")
        player.stop()

        if let copy {
            if failure == .connectionLost { dropped.insert(copy.id) } else { unplayable.insert(copy.id) }
        }
        if let session {
            // The server may be gone: do not wait for it to take the report.
            let position = position
            Task { await session.stopped(at: position) }
        }
        session = nil
        copy = nil
        phase = .loading

        if let next = await app.library.nextCopy(for: movie.id, afterFailureOf: dropped.union(unplayable)) {
            let to = app.serverName(next.remoteID)
            show(failure == .connectionLost
                ? "\(from) stopped responding. Carrying on from \(to)."
                : "The copy on \(from) could not be played. Trying \(to).")
            await start(next)
        } else if dropped.isEmpty {
            phase = .failed("This file could not be played.")
        } else {
            phase = .waiting("\(from) stopped responding and no other server holding this is answering. Your place is saved.")
            Log.playback("No other copy online; waiting")
            tasks.append(Task { [weak self] in await self?.waitForACopy() })
        }
    }

    /// While waiting, looks every few seconds for a server that came back.
    private func waitForACopy() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            guard case .waiting = phase else { return }
            await lookForACopy()
        }
    }

    private func lookForACopy() async {
        guard case .waiting = phase, !isChangingCopy else { return }
        isChangingCopy = true
        defer { isChangingCopy = false }
        guard let next = await app.library.nextCopy(for: movie.id, afterFailureOf: unplayable) else { return }
        guard case .waiting = phase else { return }
        dropped = []
        show("\(app.serverName(next.remoteID)) is back. Carrying on.")
        await start(next)
    }

    private func show(_ message: String) {
        Log.playback(message)
        notice = message
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.notice = nil }
        }
    }
}
