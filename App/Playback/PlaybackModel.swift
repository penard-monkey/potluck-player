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

    /// Where the picture is going.
    enum Output: Equatable {
        case here
        /// A device was chosen and the stream is being readied for it; this
        /// screen keeps playing until it is.
        case connecting(String?)
        /// An AirPlay device, by name when the system says it.
        case airPlay(String?)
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

    /// When the sleep timer pauses playback.
    enum SleepTimer: Equatable {
        /// At this time, whatever is playing then.
        case at(ContinuousClock.Instant)
        /// When this film or episode ends, instead of going on to the next.
        case endOfItem
    }

    /// What a sitting keeps from one episode to the next: the speed, the
    /// tracks chosen by hand and the sleep timer.
    struct Carryover {
        var rate = 1.0
        var tracks = TrackOverride()
        var sleepTimer: SleepTimer?
    }

    let item: Item
    /// The film's name, or the show's.
    let title: String
    /// For an episode, its number and name.
    let detail: String?
    /// The engine playing. It changes when playback is handed over to an
    /// AirPlay device and back.
    private(set) var player: any Player

    private(set) var phase: Phase = .loading
    private(set) var position: Duration
    /// The title's length, when the catalog knows it.
    let duration: Duration?
    /// The server the picture is coming from.
    private(set) var serverName = ""
    /// The server's name for the log, which never holds an address
    /// (`AppModel.logName`); `serverName` is the one shown and may.
    private var logName = ""
    /// A short message to show for a few seconds, such as a change of server.
    private(set) var notice: String?
    /// The subtitles in the stream that is playing.
    private(set) var subtitleTracks: [PlayerTrack] = []
    /// Its sound tracks.
    private(set) var audioTracks: [PlayerTrack] = []
    /// Its own chapters, if it has any.
    private(set) var chapters: [PlayerChapter] = []
    /// The playback speed, 1 being normal.
    private(set) var rate: Double
    private(set) var sleepTimer: SleepTimer?
    /// How long until the sleep timer pauses, while it runs on time.
    private(set) var sleepTimeLeft: Duration?
    /// Set once an episode has ended and another one follows it.
    private(set) var ending: Ending?
    private(set) var output: Output = .here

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
    /// Reads the events of the player in use.
    @ObservationIgnored private var listener: Task<Void, Never>?
    #if !os(tvOS)
    /// An AirPlay player readied for a device that may have been chosen.
    @ObservationIgnored private var candidate: AirPlayPlayer?
    @ObservationIgnored private var airPlayTask: Task<Void, Never>?
    #endif
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    /// The tracks the person chose by hand during this sitting.
    @ObservationIgnored private var trackOverride: TrackOverride
    /// The downloaded file played in place of a server's copy, while it is.
    @ObservationIgnored private var localFile: URL?
    @ObservationIgnored private var isPlayingLocal = false
    @ObservationIgnored private let screen = ScreenAwake()

    init(item: Item, startAt: Duration, player: any Player, app: AppModel, carrying carryover: Carryover = Carryover()) {
        self.item = item
        rate = carryover.rate
        trackOverride = carryover.tracks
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
        #if !os(tvOS)
        localFile = app.downloads.file(for: historyIDs)
        #endif
        if let timer = carryover.sleepTimer { setSleepTimer(timer) }
    }

    /// What the next episode keeps from this one.
    var carryover: Carryover {
        Carryover(rate: rate, tracks: trackOverride, sleepTimer: sleepTimer == .endOfItem ? nil : sleepTimer)
    }

    var isPaused: Bool { phase == .paused }

    // MARK: Starting and stopping

    func begin() {
        guard tasks.isEmpty else { return }
        screen.set(true)
        if rate != 1 { player.setRate(rate) }
        #if !os(tvOS)
        startFollowingAirPlay()
        #endif
        listen(to: player)
        tasks = [
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    await self?.checkForStall()
                }
            },
        ]
        Task {
            if let localFile {
                startLocal(localFile)
                return
            }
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
        listener?.cancel()
        #if !os(tvOS)
        stopFollowingAirPlay()
        #endif
        noticeTask?.cancel()
        countdownTask?.cancel()
        sleepTask?.cancel()
        screen.set(false)
        let last = player.position > .zero ? player.position : position
        player.stop()
        if phase != .ended { await session?.stopped(at: last) }
        session = nil
    }

    private func start(_ copy: Copy) async {
        guard let connection = try? await app.store.connection(for: copy.remoteID),
              let url = streamURL(of: copy, from: connection)
        else {
            await copyFailed(.connectionLost, at: position)
            return
        }
        self.copy = copy
        streamAddress = connection.address
        serverName = app.serverName(copy.remoteID)
        logName = app.logName(copy.remoteID)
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
        Log.playback("Playing \(logItem) from \(logName) at \(position.formattedAsTime)")
        player.play(url, from: position)
        let start = position
        Task { await session.started(at: start) }
    }

    /// Plays the downloaded file. History is kept as for a server's copy,
    /// and no server is told.
    private func startLocal(_ file: URL) {
        let session: PlaybackSession
        switch item {
        case let .film(entry):
            guard let copy = entry.movie.copies.first else { return }
            session = PlaybackSession(movie: entry.movie, copy: copy, connection: nil, history: app.history)
        case let .episode(entry, _):
            guard let copy = entry.episode.copies.first else { return }
            session = PlaybackSession(episode: entry.episode, copy: copy, connection: nil, history: app.history)
        }
        self.session = session
        isPlayingLocal = true
        copy = nil
        streamAddress = nil
        serverName = "your downloads"
        logName = "the download"
        phase = .loading
        lastMovement = .now
        Log.playback("Playing \(logItem) from its download at \(position.formattedAsTime)")
        player.play(file, from: position)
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
            screen.set(true)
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
        // Kept for another copy and the next episode, by language.
        let track = subtitleTracks.first { $0.id == id }
        trackOverride.subtitle = track.map { .track(language: $0.language, isForced: $0.isForced) } ?? .off
    }

    func selectAudio(_ id: PlayerTrack.ID) {
        player.selectAudioTrack(id)
        audioTracks = player.audioTracks
        if let language = audioTracks.first(where: { $0.id == id })?.language {
            trackOverride.audioLanguage = language
        }
    }

    func setRate(_ rate: Double) {
        self.rate = rate
        player.setRate(rate)
        Log.playback("Speed \(rate.formattedAsRate)")
    }

    /// The chapter the position is in.
    var currentChapter: Int? {
        chapters.index(at: position)
    }

    func jump(toChapter index: Int) {
        guard chapters.indices.contains(index) else { return }
        Log.playback("Chapter \(index + 1) of \(chapters.count)")
        seek(to: chapters[index].start)
    }

    /// Sets the sleep timer, or turns it off with nil.
    func setSleepTimer(_ timer: SleepTimer?) {
        if timer != sleepTimer { Log.playback(timer == nil ? "Sleep timer off" : "Sleep timer set") }
        sleepTimer = timer
        sleepTask?.cancel()
        sleepTimeLeft = nil
        guard case let .at(deadline) = timer else { return }
        sleepTimeLeft = max(.zero, deadline - .now)
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                let left = deadline - .now
                guard left > .zero else { break }
                self?.sleepTimeLeft = left
                // Wakes on the second, so the countdown shown ticks evenly.
                let tick = Duration.milliseconds(Int((left.inSeconds.truncatingRemainder(dividingBy: 1)) * 1000))
                try? await Task.sleep(for: tick > .zero ? tick : .seconds(1))
            }
            if !Task.isCancelled { self?.sleepTimerFired() }
        }
    }

    func setSleepTimer(minutes: Int) {
        setSleepTimer(.at(.now + .seconds(minutes * 60)))
    }

    /// Pauses, saves the place and lets the screen sleep. Waiting for the
    /// next episode, it closes the player instead.
    private func sleepTimerFired() {
        sleepTimer = nil
        sleepTimeLeft = nil
        Log.playback("Sleep timer: pausing")
        if ending != nil {
            app.closePlayback()
            return
        }
        if phase == .playing || phase == .loading {
            player.pause()
            phase = .paused
            report(isPaused: true)
        }
        screen.set(false)
        show("Paused by the sleep timer. Your place is saved.")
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

    private func listen(to player: any Player) {
        listener?.cancel()
        let events = player.events
        listener = Task { [weak self] in
            for await event in events {
                // A player that was handed over from says nothing more.
                guard let self, self.player === player else { return }
                await self.handle(event)
            }
        }
    }

    private func handle(_ event: PlayerEvent) async {
        switch event {
        case .tracksLoaded:
            chooseTracks()

        case let .position(newPosition):
            if newPosition != position { lastMovement = .now }
            position = newPosition
            if player.subtitleTracks != subtitleTracks { subtitleTracks = player.subtitleTracks }
            if player.audioTracks != audioTracks { audioTracks = player.audioTracks }
            if phase == .loading {
                phase = .playing
                Log.playback("Picture from \(logName) at \(newPosition.formattedAsTime)")
            }
            let isPaused = isPaused
            Task { [session] in await session?.progressed(to: newPosition, isPaused: isPaused) }

        case .ended:
            guard phase != .ended else { return }
            Log.playback("\(logItem) played to the end")
            phase = .ended
            // The very end counts as played whatever the catalog's length.
            await session?.stopped(at: duration ?? position)
            await app.history.setPlayed(true, for: historyIDs)
            if sleepTimer == .endOfItem {
                Log.playback("Sleep timer: stopping at the end")
                app.closePlayback()
            } else if !offerNextEpisode() {
                app.closePlayback()
            }

        case let .failed(failure, failedAt):
            await copyFailed(failure, at: failedAt)
        }
    }

    /// The stream has opened: plays the sound and subtitles the person's
    /// languages ask for, or the ones they chose by hand earlier in the
    /// sitting.
    private func chooseTracks() {
        let preferences = PlaybackSettings.trackPreferences
        let audio = player.audioTracks
        let subtitles = player.subtitleTracks
        let choice = preferences.choose(audio: audio, subtitles: subtitles, keeping: trackOverride)
        if let id = choice.audio, audio.first(where: \.isSelected)?.id != id { player.selectAudioTrack(id) }
        if subtitles.first(where: \.isSelected)?.id != choice.subtitle { player.selectSubtitleTrack(choice.subtitle) }
        audioTracks = player.audioTracks
        subtitleTracks = player.subtitleTracks
        chapters = player.chapters
        let sound = audio.first { $0.id == choice.audio }?.language ?? "unknown"
        let shown = subtitles.first { $0.id == choice.subtitle }.map { ($0.language ?? "unknown") + ($0.isForced ? ", forced" : "") }
        Log.playback("""
        Tracks: \(audio.count) sound, \(subtitles.count) subtitles, \(chapters.count) chapters. \
        Sound \(sound), subtitles \(shown ?? "off") (\(preferences.subtitles.rawValue), \(preferences.languages.joined(separator: " ")))\
        \(rate == 1 ? "" : ", at \(rate.formattedAsRate)")
        """)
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
            Log.playback("No picture for \(patience.components.seconds) s and \(logName) answers at another address")
            await copyFailed(.connectionLost, at: position)
        } else {
            Log.playback("No picture for \(patience.components.seconds) s and \(logName) does not answer")
            await copyFailed(.connectionLost, at: position)
        }
    }

    // MARK: Carrying on from another copy

    private func copyFailed(_ failure: PlayerFailure, at failedAt: Duration) async {
        guard !isChangingCopy, phase != .ended else { return }
        isChangingCopy = true
        defer { isChangingCopy = false }

        let from = serverName
        let logFrom = logName
        // Keep the furthest point reached, so nothing is watched twice.
        position = failedAt > .zero ? failedAt : position
        Log.playback("Copy on \(logFrom) failed (\(failure.logKind)) at \(position.formattedAsTime)")
        player.stop()
        // A download that does not play is left for a server's copy.
        if isPlayingLocal {
            isPlayingLocal = false
            localFile = nil
        }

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
            Log.playback("\(logFrom) answers at another address, \(address.network.phrase); carrying on from there")
            show(
                "\(from) stopped responding at one address. Carrying on from another, \(address.network.phrase).",
                log: "\(logFrom) stopped responding at one address"
            )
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
            let logTo = app.logName(next.remoteID)
            show(
                failure == .connectionLost
                    ? "\(from) stopped responding. Carrying on from \(to)."
                    : "The copy on \(from) could not be played. Trying \(to).",
                log: "Carrying on from \(logFrom) to \(logTo)"
            )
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
        show("\(app.serverName(next.remoteID)) is back. Carrying on.", log: "\(app.logName(next.remoteID)) is back")
        await start(next)
    }

    /// What the player in use is given: the file as it is, or for an
    /// AirPlay device, the server's converted version.
    private func streamURL(of copy: Copy, from connection: RemoteConnection) -> URL? {
        #if !os(tvOS)
        if player is AirPlayPlayer {
            return connection.airPlayStreamURL(itemID: copy.itemID, mediaSourceID: copy.mediaSourceID)
        }
        #endif
        return connection.directStreamURL(itemID: copy.itemID, mediaSourceID: copy.mediaSourceID)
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
            Log.playback("Next \(Log.labels.episode(first.episode.number)) has no copy online; nothing to play on with")
            return true
        }

        var note: String?
        if let first = skipped.first, let last = skipped.last {
            note = skipped.count == 1
                ? "\(first.episode.shortLabel) is skipped: \(first.unavailableReason(serverName: app.serverName) ?? "not available")."
                : "\(first.episode.shortLabel) to \(last.episode.shortLabel) are skipped: no server holding them is online."
            Log.playback("Skipping \(skipped.count) unavailable: \(skipped.map { Log.labels.episode($0.episode.number) }.joined(separator: ", "))")
        }
        Log.playback("Next \(Log.labels.episode(next.episode.number)) in \(Self.countdown) s")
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

    /// The film or episode for the log, which never names it: the log goes
    /// into bug reports (`LogLabels`).
    private var logItem: String {
        switch item {
        case let .film(entry): Log.labels.film(entry.id)
        case let .episode(entry, show): Log.labels.episode(entry.episode.number, of: show.id)
        }
    }

    /// Shows a notice over the picture. `log` is what goes in the log when
    /// the message names a server, by its log name (`AppModel.logName`).
    private func show(_ message: String, log: String? = nil) {
        Log.playback(log ?? message)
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

#if !os(tvOS)
// MARK: Sending to an AirPlay device

/// The everyday engines cannot send video over AirPlay. When a device is
/// chosen, the stream is readied on an `AirPlayPlayer` (AVPlayer, the
/// server's converted version) while this screen keeps playing; once the
/// device has taken the picture, playback is handed over at the position
/// reached. When the device is let go of, it is handed back to the
/// everyday engine. A device that never takes the picture (a speaker, or
/// "this Mac" chosen again) changes nothing.
extension PlaybackModel {
    /// How long a device has to take the picture before it counts as not
    /// taking it.
    private static let airPlayPatience: Duration = .seconds(10)

    /// The playback that AirPlay's changes go to: the one most recently
    /// begun.
    @MainActor private static weak var airPlayListener: PlaybackModel?

    fileprivate func startFollowingAirPlay() {
        let airPlay = AirPlay.shared
        airPlay.prepareForPlayback()
        Self.airPlayListener = self
        airPlay.onRouteChange = { mayHaveChosen in
            Self.airPlayListener?.airPlayRouteChanged(mayHaveChosen: mayHaveChosen)
        }
        // A device is already chosen: the film goes straight to it.
        guard airPlay.isRouted else { return }
        Log.playback("An AirPlay device is chosen; starting there")
        player.stop()
        let sender = AirPlayPlayer()
        adopt(sender)
        output = .connecting(airPlay.deviceName)
        airPlayTask = Task { [weak self] in await self?.confirmSending(sender) }
    }

    fileprivate func stopFollowingAirPlay() {
        airPlayTask?.cancel()
        candidate?.stop()
        candidate = nil
        (player as? AirPlayPlayer)?.onSendingChange = nil
        if Self.airPlayListener === self {
            Self.airPlayListener = nil
            AirPlay.shared.onRouteChange = nil
        }
    }

    private func airPlayRouteChanged(mayHaveChosen: Bool) {
        if let sender = player as? AirPlayPlayer {
            // Whether the device was let go of shows in the player.
            sender.refreshSending()
            return
        }
        guard mayHaveChosen, candidate == nil else { return }
        airPlayTask?.cancel()
        airPlayTask = Task { [weak self] in await self?.offerToAirPlay() }
    }

    /// Readies the stream for the device that may have been chosen, and
    /// hands over once it has taken the picture.
    private func offerToAirPlay() async {
        guard let copy, phase == .playing || phase == .paused, !isChangingCopy,
              let connection = try? await app.store.connection(for: copy.remoteID),
              let url = connection.airPlayStreamURL(itemID: copy.itemID, mediaSourceID: copy.mediaSourceID)
        else { return }
        let sender = AirPlayPlayer()
        candidate = sender
        output = .connecting(AirPlay.shared.deviceName)
        sender.prepare(url, from: position)
        let sending = await waitUntilSending(sender)
        guard candidate === sender else { return }
        candidate = nil
        guard sending, copy.id == self.copy?.id, phase == .playing || phase == .paused else {
            sender.stop()
            output = .here
            Log.playback("No AirPlay device took the picture; playing on here")
            return
        }

        let wasPaused = isPaused
        player.stop()
        adopt(sender)
        listen(to: sender)
        // This screen played on while the stream was readied.
        await sender.seek(to: position)
        if !wasPaused { sender.resume() }
        lastMovement = .now
        output = .airPlay(AirPlay.shared.deviceName)
        Log.playback("Sending to an AirPlay device from \(logName) at \(position.formattedAsTime)")
        warnIfOutOfReach(connection.address)
    }

    /// After starting straight on a device: if it has not taken the picture
    /// once the stream plays, it was a speaker or is gone, and the film is
    /// handed back to this screen.
    private func confirmSending(_ sender: AirPlayPlayer) async {
        while phase == .loading, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard !Task.isCancelled, player === sender, phase == .playing || phase == .paused else { return }
        if await waitUntilSending(sender) {
            if let address = streamAddress { warnIfOutOfReach(address) }
        } else if !Task.isCancelled, player === sender {
            Log.playback("The AirPlay device did not take the picture")
            await handBack()
        }
    }

    private func waitUntilSending(_ sender: AirPlayPlayer) async -> Bool {
        let deadline = ContinuousClock.now + Self.airPlayPatience
        while !sender.isSendingToDevice, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
        }
        return sender.isSendingToDevice
    }

    private func adopt(_ sender: AirPlayPlayer) {
        Log.playback("Engine: AVPlayer, for AirPlay")
        player = sender
        // The speed goes with the film; the tracks are chosen again when
        // the AirPlay stream says it has opened.
        if rate != 1 { sender.setRate(rate) }
        sender.onSendingChange = { [weak self, weak sender] sending in
            guard let self, let sender, self.player === sender else { return }
            if sending {
                self.output = .airPlay(AirPlay.shared.deviceName)
                return
            }
            // A moment without a device can be AVPlayer changing streams.
            self.airPlayTask?.cancel()
            self.airPlayTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.player === sender, !sender.isSendingToDevice else { return }
                Log.playback("The AirPlay device was let go of")
                await self.handBack()
            }
        }
    }

    /// Carries on here, on the everyday engine, from the position reached.
    private func handBack() async {
        guard player is AirPlayPlayer, let local = Engine.makePlayer() else { return }
        player.stop()
        player = local
        if rate != 1 { local.setRate(rate) }
        output = .here
        listen(to: local)
        // While waiting for a server, the next copy starts on this player.
        guard let copy else { return }
        guard let connection = try? await app.store.connection(for: copy.remoteID),
              let url = streamURL(of: copy, from: connection)
        else {
            await copyFailed(.connectionLost, at: position)
            return
        }
        Log.playback("Playing here again from \(logName) at \(position.formattedAsTime)")
        streamAddress = connection.address
        phase = .loading
        lastMovement = .now
        local.play(url, from: position)
    }

    /// The device fetches the stream from the server itself, and a TV is
    /// not on Tailscale.
    private func warnIfOutOfReach(_ address: RemoteAddress) {
        guard address.network != .local else { return }
        show(
            "The TV fetches the film from \(serverName) itself, which is reached \(address.network.phrase): the TV may not reach it.",
            log: "AirPlay from \(logName), reached \(address.network.phrase): the TV may not reach it"
        )
    }
}
#endif

extension PlayerFailure {
    /// The kind of failure, without the engine's own words: those come from
    /// its log and can hold the stream's address or the file's name.
    fileprivate var logKind: String {
        switch self {
        case .connectionLost: "connection lost"
        case .unsupportedMedia: "unsupported media"
        case .engine: "engine error"
        }
    }
}
