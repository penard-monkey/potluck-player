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

/// One playback of a film or of an episode, from pressing play to closing
/// the player.
///
/// It plays the nearest online copy and, when that copy fails, carries on
/// from the same position on the next one. Each copy played gets its own
/// `PlaybackSession`, which saves the position in the app's history and
/// tells that copy's server the stream is in use.
///
/// When an episode ends, the next one is offered with a countdown
/// (`ending`); the app then starts a new playback for it.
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

    /// What is played.
    enum Item {
        case film(LibraryEntry)
        case episode(EpisodeEntry, of: ShowEntry)
    }

    /// What is offered when an episode has played to its end.
    enum Ending: Equatable {
        /// The episode that starts when the countdown runs out. `note` says
        /// which episodes were stepped over, when any were.
        case next(EpisodeEntry, note: String?, secondsLeft: Int)
        /// There are more episodes, and none can be played now.
        case unavailable(String)
    }

    /// How long the next episode waits before it starts by itself.
    static let countdown = 10

    let item: Item
    /// The film's name, or the show's.
    let title: String
    /// For an episode, its number and name.
    let detail: String?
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
    /// Set once an episode has ended and another one follows it.
    private(set) var ending: Ending?

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let firstCopy: Copy?
    @ObservationIgnored private var copy: Copy?
    /// The server address the copy is streamed from.
    @ObservationIgnored private var streamAddress: RemoteAddress?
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
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private let screen = ScreenAwake()

    init(item: Item, startAt: Duration, player: any Player, app: AppModel) {
        self.item = item
        switch item {
        case let .film(entry):
            title = entry.movie.title
            detail = nil
            firstCopy = entry.nearestCopy.map(Copy.film)
            duration = entry.movie.runtime.map { .seconds($0) }
        case let .episode(entry, show):
            title = show.show.title
            detail = entry.episode.label
            firstCopy = entry.nearestCopy.map(Copy.episode)
            // The file's length, which for a file of several episodes is
            // all of them.
            duration = (entry.nearestCopy?.runtime ?? entry.episode.runtime).map { .seconds($0) }
        }
        position = startAt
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
        countdownTask?.cancel()
        screen.set(false)
        let last = player.position > .zero ? player.position : position
        player.stop()
        if phase != .ended { await session?.stopped(at: last) }
        session = nil
    }

    private func start(_ copy: Copy) async {
        guard let connection = try? await app.store.connection(for: copy.remoteID),
              let url = connection.directStreamURL(itemID: copy.itemID, mediaSourceID: copy.mediaSourceID)
        else {
            await copyFailed(.connectionLost, at: position)
            return
        }
        self.copy = copy
        streamAddress = connection.address
        serverName = app.serverName(copy.remoteID)
        let session: PlaybackSession
        switch (item, copy) {
        case let (.episode(entry, _), .episode(file)):
            session = PlaybackSession(episode: entry.episode, copy: file, connection: connection, history: app.history)
        case let (.film(entry), .film(file)):
            session = PlaybackSession(movie: entry.movie, copy: file, connection: connection, history: app.history)
        default:
            phase = .failed("This file could not be played.")
            return
        }
        self.session = session
        phase = .loading
        lastMovement = .now
        Log.playback("Playing \"\(name)\" from \(serverName) at \(position.formattedAsTime)")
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
            guard phase != .ended else { return }
            Log.playback("\"\(name)\" played to the end")
            phase = .ended
            // The very end counts as played whatever the catalog's length.
            await session?.stopped(at: duration ?? position)
            await app.history.setPlayed(true, for: historyIDs)
            if !offerNextEpisode() { app.closePlayback() }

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
        let address = await app.store.currentAddress(of: copy.remoteID)
        if snapshot[copy.remoteID]?.isOnline == true, address == streamAddress {
            // Slow, not gone. Give it the same time again.
            lastMovement = .now
        } else if snapshot[copy.remoteID]?.isOnline == true {
            Log.playback("No picture for \(patience.components.seconds) s and \(serverName) answers at another address")
            await copyFailed(.connectionLost, at: position)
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

        if let session {
            // The server may be gone: do not wait for it to take the report.
            let position = position
            Task { await session.stopped(at: position) }
        }
        session = nil
        phase = .loading

        // The same server may still answer at another of its addresses
        // (home and away): carry on with the same copy from there.
        if failure == .connectionLost, let copy, let streamAddress,
           let address = await otherAddress(of: copy.remoteID, than: streamAddress)
        {
            Log.playback("\(from) answers at another address, \(address.network.phrase); carrying on from there")
            show("\(from) stopped responding at one address. Carrying on from another, \(address.network.phrase).")
            await start(copy)
            return
        }

        if let copy {
            if failure == .connectionLost { dropped.insert(copy.id) } else { unplayable.insert(copy.id) }
        }
        copy = nil
        streamAddress = nil

        if let next = await nextCopy(afterFailureOf: dropped.union(unplayable)) {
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
        guard let next = await nextCopy(afterFailureOf: unplayable) else { return }
        guard case .waiting = phase else { return }
        dropped = []
        show("\(app.serverName(next.remoteID)) is back. Carrying on.")
        await start(next)
    }

    /// The address a remote answers at now, when it is not `address`. The
    /// remote is checked first, which tries its other addresses.
    private func otherAddress(of id: RemoteID, than address: RemoteAddress) async -> RemoteAddress? {
        guard let remote = app.remote(id), remote.addresses.count > 1 else { return nil }
        let snapshot = await app.health.check([id])
        guard snapshot[id]?.isOnline == true, let now = await app.store.currentAddress(of: id), now != address
        else { return nil }
        return now
    }

    private func nextCopy(afterFailureOf failed: Set<CopyID>) async -> Copy? {
        switch item {
        case let .film(entry):
            await app.library.nextCopy(for: entry.id, afterFailureOf: failed).map(Copy.film)
        case let .episode(entry, show):
            await app.library.nextCopy(for: entry.id, in: show.id, afterFailureOf: failed).map(Copy.episode)
        }
    }

    // MARK: Playing on with the next episode

    /// Starts the next episode now, without waiting for the countdown.
    func playNext() {
        guard case let .next(next, _, _) = ending, case let .episode(_, show) = item else { return }
        countdownTask?.cancel()
        Task {
            // Looked up again: its server may have gone since the offer.
            if let show = app.showEntry(for: show.id), let fresh = show.episode(for: next.id), fresh.isPlayable {
                await app.playOn(from: self, with: fresh, of: show)
            } else if !offerNextEpisode() {
                app.closePlayback()
            }
        }
    }

    /// Offers the episode after the one that ended. False when nothing
    /// follows it: a film, a special, or the show's last episode.
    private func offerNextEpisode() -> Bool {
        guard case let .episode(entry, show) = item, let number = lastNumberPlayed(of: entry) else { return false }
        let followUp = app.followUp(to: number, in: show.id)
        let skipped = followUp.skipped

        guard let next = followUp.next else {
            guard let first = skipped.first else { return false }
            let reason = first.unavailableReason(serverName: app.serverName) ?? "no server holding it is online"
            ending = .unavailable(skipped.count == 1
                ? "The next episode, \(first.episode.shortLabel), cannot be played now: \(reason)."
                : "The next \(skipped.count) episodes cannot be played now. No server holding them is online.")
            Log.playback("Next episode \(first.episode.shortLabel) has no copy online; nothing to play on with")
            return true
        }

        var note: String?
        if let first = skipped.first, let last = skipped.last {
            note = skipped.count == 1
                ? "\(first.episode.shortLabel) is skipped: \(first.unavailableReason(serverName: app.serverName) ?? "not available")."
                : "\(first.episode.shortLabel) to \(last.episode.shortLabel) are skipped: no server holding them is online."
            Log.playback("Skipping \(skipped.count) unavailable: \(skipped.map(\.episode.shortLabel).joined(separator: ", "))")
        }
        Log.playback("Next episode \(next.episode.shortLabel) in \(Self.countdown) s")
        ending = .next(next, note: note, secondsLeft: Self.countdown)
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            for left in (0 ..< Self.countdown).reversed() {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, case .next = self.ending else { return }
                self.ending = .next(next, note: note, secondsLeft: left)
            }
            self?.playNext()
        }
        return true
    }

    /// The last episode in the file that was played: the episode itself, or
    /// for a file holding several, the last of them.
    private func lastNumberPlayed(of entry: EpisodeEntry) -> EpisodeNumber? {
        guard let number = entry.episode.number else { return nil }
        if case let .episode(file) = copy ?? firstCopy, let last = file.numbers.max() { return max(number, last) }
        return number
    }

    /// Every history ID the file that was played counts for.
    private var historyIDs: [MovieID] {
        switch item {
        case let .film(entry):
            return [entry.id]
        case let .episode(entry, _):
            if case let .episode(file) = copy ?? firstCopy { return entry.episode.historyIDs(playing: file) }
            return [entry.id]
        }
    }

    /// The name for the log.
    private var name: String {
        detail.map { "\(title), \($0)" } ?? title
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

extension PlaybackModel {
    /// A film's file or an episode's, as the player needs it.
    fileprivate enum Copy {
        case film(MovieCopy)
        case episode(EpisodeCopy)

        var id: CopyID {
            switch self {
            case let .film(copy): copy.id
            case let .episode(copy): copy.id
            }
        }

        var remoteID: RemoteID { id.remoteID }
        var itemID: String { id.itemID }

        var mediaSourceID: String? {
            switch self {
            case let .film(copy): copy.sources.first?.id
            case let .episode(copy): copy.sources.first?.id
            }
        }
    }
}
