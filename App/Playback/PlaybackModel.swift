// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
#if !os(tvOS)
import Downloads
#endif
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
/// When it is part of an ordered list (`sitting`: a playlist, a show's
/// episodes, a collection's films), Next and Previous go through the list,
/// and when an entry ends the next one is offered with a countdown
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

    /// What is played: a film, or an episode of a show.
    typealias Item = PlaylistEntry

    /// Where the picture is going.
    enum Output: Equatable {
        case here
        /// A device was chosen and the stream is being readied for it; this
        /// screen keeps playing until it is.
        case connecting(String?)
        /// An AirPlay device, by name when the system says it.
        case airPlay(String?)
    }

    /// What is offered when an entry of the sitting's list has played to
    /// its end.
    enum Ending: Equatable {
        /// What starts when the countdown runs out: the list's next entry.
        /// `note` says what was stepped over, when anything was.
        case next(Item, note: String?, secondsLeft: Int)
        /// There is more, and none of it can be played now.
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
    /// volume and night mode, the tracks chosen by hand, and the sleep timer. The quality chosen lasts
    /// longer, until the app quits (`AppModel.sessionQuality`).
    struct Carryover {
        var rate = 1.0
        /// The setting's, for the first of a sitting.
        var volume = PlaybackSettings.volume
        var nightMode = PlaybackSettings.nightMode
        var tracks = TrackOverride()
        var sleepTimer: SleepTimer?
        /// Only the sound was playing. In the background the next entry is
        /// the sound alone too, whatever the setting for its server's
        /// network.
        var isAudioOnly = false
        /// An AirPlay route is chosen that did not take the picture (a
        /// speaker): the next entry is not offered to it again.
        var staysHere = false
        /// The picture was on an AirPlay device. In the background the next
        /// entry goes to it even if the system names no device just then,
        /// between two streams.
        var wasOnDevice = false
        /// The titles skipped just before this one, which it says over its
        /// picture.
        var skips = SkipRun()
    }

    let item: Item
    /// The ordered list this is part of: a playlist, the show's episodes
    /// or a collection's films. Nil for a lone film.
    let sitting: PlaybackSitting?
    /// The film's name, or the show's.
    let title: String
    /// For an episode, its number and name.
    let detail: String?
    /// The engine playing. It changes when playback is handed over to an
    /// AirPlay device and back.
    private(set) var player: any Player

    private(set) var phase: Phase = .loading {
        didSet {
            if phase != oldValue {
                keepScreenOn()
                nowPlayingChanged()
                pictureInPictureStateChanged()
                settledInBackground()
            }
        }
    }
    private(set) var position: Duration
    /// The title's length, when the catalog knows it.
    let duration: Duration?
    /// The server the picture is coming from.
    private(set) var serverName = ""
    /// The server's name for the log, which never holds an address
    /// (`AppModel.logName`); `serverName` is the one shown and may.
    private var logName = ""
    /// A short message to show for a few seconds, such as a change of server.
    private(set) var notice: String? {
        didSet { if notice != oldValue { skippedShown = 0 } }
    }
    /// How many titles the notice says were skipped, while it is that one.
    private(set) var skippedShown = 0
    /// The subtitles in the stream that is playing.
    private(set) var subtitleTracks: [PlayerTrack] = []
    /// Its sound tracks.
    private(set) var audioTracks: [PlayerTrack] = []
    /// Its own chapters, if it has any.
    private(set) var chapters: [PlayerChapter] = []
    /// The playback speed, 1 being normal.
    private(set) var rate: Double {
        didSet { nowPlayingChanged() }
    }
    /// The player's own volume, below the device's, in percent of how loud
    /// the sound seems (`PlaybackSettings.volumes`).
    private(set) var volume: Int
    /// Whether loud scenes and quiet ones are evened out.
    private(set) var nightMode: Bool
    /// Whether the volume is ours to turn down: an AirPlay device has its
    /// own.
    var offersVolume: Bool { !isOnDevice }
    /// VLC cannot even out the sound, nor can the Picture in Picture
    /// window; night mode is back when mpv plays again.
    var offersNightMode: Bool { offersVolume && player.offersNightMode }
    private(set) var sleepTimer: SleepTimer?
    /// How long until the sleep timer pauses, while it runs on time.
    private(set) var sleepTimeLeft: Duration?
    /// Set once an episode has ended and another one follows it.
    private(set) var ending: Ending? {
        didSet { keepScreenOn() }
    }
    private(set) var output: Output = .here {
        didSet {
            guard output != oldValue else { return }
            windowNeedChanged()
            pictureInPictureStateChanged()
        }
    }
    #if os(iOS)
    /// Whether the picture is in the Picture in Picture window.
    private(set) var isInPictureInPicture = false
    /// The window, armed while something plays here (`PictureInPicture`).
    private(set) var pictureInPicture: PictureInPicture?
    @ObservationIgnored private var pictureInPictureTask: Task<Void, Never>?
    /// The window closed while the app was not in front: the everyday
    /// engine takes over again once it is.
    @ObservationIgnored private var handsBackWhenActive = false
    /// The window was opened with the player's button: it stays when the
    /// app comes back to the front. Opened by the system as the app went,
    /// it closes then.
    @ObservationIgnored private var openedByButton = false
    /// The app is closing the window to show the picture here again.
    @ObservationIgnored private var bringingBack = false
    /// Copies whose file AVPlayer did not open for the window: the server
    /// converts them.
    @ObservationIgnored private var convertedForWindow: Set<CopyID> = []
    #endif
    /// The quality asked for: the person's choice until the app quits
    /// (`AppModel.sessionQuality`), else the setting for the network the
    /// server is reached on. Nil when there is
    /// no choice to make: a download, or AirPlay.
    private(set) var quality: StreamLevel?
    /// What Automatic plays on the network the server is reached on (the
    /// setting); nil when there is no choice to make.
    var automaticQuality: StreamLevel? {
        guard quality != nil, let network else { return nil }
        return PlaybackSettings.quality(for: network)
    }
    /// Said under the Quality menu when the file plays as it is although a
    /// conversion was asked for: it is lighter than the level.
    private(set) var qualityNote: String?
    /// The sound alone plays (`StreamLevel.audioOnly`, or a download made
    /// so): the screen shows the poster in place of the picture, no
    /// subtitles are offered, and on the iPhone and iPad it plays on in
    /// the background and with the device locked, without Picture in
    /// Picture.
    private(set) var isAudioOnly = false {
        didSet {
            guard isAudioOnly != oldValue else { return }
            windowNeedChanged()
            // Nothing to watch: the screen may sleep, or the device lock.
            keepScreenOn()
        }
    }
    /// What the server's conversion does to this copy's picture, when it
    /// is HDR and the server's settings are known: the TV's Quality panel
    /// marks the smaller sizes with it.
    private(set) var convertedPicture: ConvertedPicture?
    /// The person was told once in this sitting that a conversion shows
    /// the wrong colours.
    @ObservationIgnored private var toldOfColours = false

    @ObservationIgnored private let app: AppModel
    /// The server's copy it starts from, when it streams.
    @ObservationIgnored private var firstCopy: Copy?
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
    /// What an unplugged headphone, a call or Siri does to this playback.
    @ObservationIgnored private var soundPolicy = SoundPolicy()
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
    /// When the picture first showed, and whether the person has moved in
    /// the stream since: how far in this entry is, for Previous.
    @ObservationIgnored private var pictureSince: ContinuousClock.Instant?
    @ObservationIgnored private var seekedByHand = false
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    /// The tracks the person chose by hand during this sitting.
    @ObservationIgnored private var trackOverride: TrackOverride
    /// The kind of network the stream's server is reached on, for the
    /// setting a change back to automatic goes to.
    @ObservationIgnored private var network: RemoteAddress.Network?
    /// The server's conversion in use, to stop once it is left.
    @ObservationIgnored private var conversion: (connection: RemoteConnection, playSessionID: String)?
    /// The sound and subtitle streams of the copy, for a converted stream,
    /// which carries one sound track and draws subtitles into the picture.
    @ObservationIgnored private var sourceStreams: (copy: CopyID, streams: [SourceStream])?
    /// The source's tracks picked by hand for a converted stream of this
    /// copy: the sound's index, and the subtitles' (nil inside for off).
    @ObservationIgnored private var pickedTracks: (copy: CopyID, audio: Int?, subtitle: Int??)?
    /// The downloaded file played in place of a server's copy, while it is.
    @ObservationIgnored private var localFile: URL?
    #if !os(tvOS)
    /// The downloaded version `localFile` is of, whose subtitles go with it.
    @ObservationIgnored private var localVersion: Download?
    /// The person picked that very version, from its row: it plays as it
    /// is, its picture too with audio only on.
    @ObservationIgnored private var isNamedVersion = false
    /// The size picked when what plays was chosen: another since, and it is
    /// chosen again (`followPick`).
    @ObservationIgnored private var chosenFor = QualityChoice.automatic
    /// Downloaded versions whose file did not play. They are not tried again.
    @ObservationIgnored private var failedVersions: Set<UUID> = []
    #endif
    /// The subtitle files beside the stream playing now (the download's,
    /// or those a server keeps beside the video), for when it is played
    /// again on another engine.
    @ObservationIgnored private var streamSubtitles: [ExternalSubtitle] = []
    /// The subtitle files a server keeps beside a copy's video, fetched
    /// once per copy for the file as it is.
    @ObservationIgnored private var copySubtitles: (copy: CopyID, files: [ExternalSubtitle])?
    /// Where they are kept while this plays: removed when it ends.
    @ObservationIgnored private let subtitlesFolder = FileManager.default.temporaryDirectory
        .appending(path: "Subtitles-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var isPlayingLocal = false
    @ObservationIgnored private let screen = ScreenAwake()
    /// Brought back from the last launch and not played yet: nothing is
    /// asked of a server and no engine opens anything, since that would
    /// take the sound from what another app plays. The poster stands in for
    /// the picture. Playing begins it as any other.
    private(set) var waitsForPlay = false
    /// Between `begin()` and `finish()`.
    @ObservationIgnored private var isRunning = false
    /// The entry before this one played the sound alone (`Carryover`).
    @ObservationIgnored private let followsAudioOnly: Bool
    @ObservationIgnored private let staysHere: Bool
    @ObservationIgnored private let followsDevice: Bool
    /// The titles skipped in a row up to this one, until its picture shows,
    /// and those it adds when it is skipped itself (`PlaybackTrouble`).
    @ObservationIgnored private var skips: SkipRun
    /// When the stream in use was asked for.
    @ObservationIgnored private var askedAt = ContinuousClock.now
    /// Where and when a title that had started stopped, until it has played
    /// on past there.
    @ObservationIgnored private var stoppedAt: (time: ContinuousClock.Instant, position: Duration)?
    /// Whether the stream in use has shown its picture.
    @ObservationIgnored private var hasPicture = false
    /// What the engine had taken in at the last look, and when that last
    /// changed.
    @ObservationIgnored private var intake: (value: Double, changed: ContinuousClock.Instant)?
    /// When the server last sent the start of it (`sendsData`).
    @ObservationIgnored private var sentData: ContinuousClock.Instant?
    /// The log has said that the stream in use is slow.
    @ObservationIgnored private var saidSlow = false
    /// The stream in use, to ask its server for the start of it.
    @ObservationIgnored private var streamURL: URL?
    /// Its stream was let go of while paused: Play asks for it again.
    @ObservationIgnored private var asksAgainOnPlay = false
    @ObservationIgnored private var waitTask: Task<Void, Never>?

    init(
        item: Item, startAt: Duration, player: any Player, app: AppModel, carrying carryover: Carryover = Carryover(),
        sitting: PlaybackSitting? = nil
    ) {
        self.item = item
        self.sitting = sitting
        rate = carryover.rate
        volume = carryover.volume
        nightMode = carryover.nightMode
        trackOverride = carryover.tracks
        followsAudioOnly = carryover.isAudioOnly
        staysHere = carryover.staysHere
        followsDevice = carryover.wasOnDevice
        skips = carryover.skips
        // Until its stream is chosen, which says for sure.
        isAudioOnly = carryover.isAudioOnly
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
        takeDownload(asked: app.downloads.asked)
        #endif
        if let timer = carryover.sleepTimer { setSleepTimer(timer) }
    }

    /// What the next episode keeps from this one.
    var carryover: Carryover {
        Carryover(
            rate: rate, volume: volume, nightMode: nightMode, tracks: trackOverride, sleepTimer: sleepTimer == .endOfItem ? nil : sleepTimer,
            isAudioOnly: isAudioOnly, staysHere: isAudioOnly && output == .here, wasOnDevice: isOnDevice,
            skips: skips
        )
    }

    var isPaused: Bool { phase == .paused }

    /// Whether `entry` is what this plays, and there is something of it
    /// left to play.
    func isStillAt(_ entry: Item) -> Bool {
        switch phase {
        case .failed, .ended: false
        case .loading, .playing, .paused, .waiting: item.allIDs.contains(where: entry.allIDs.contains)
        }
    }

    #if !os(tvOS)
    /// Whether it plays this very downloaded version.
    func isOf(_ version: Download) -> Bool { localVersion?.id == version.id }

    /// The downloaded version the person picked, while it is what plays.
    var namedVersion: UUID? { isNamedVersion ? localVersion?.id : nil }

    /// What the core's rule takes for the size picked now. `canStream` is
    /// false once the servers have failed this title.
    private func source(canStream: Bool = true) -> PlaybackSource {
        let entry = app.playlistCatalog.current(item) ?? item
        var pick = app.sessionQuality.level
        // The background takes the sound alone after an entry of it: with no
        // picture on the device either, the sound that is here will do.
        let takesSound = followsAudioOnly && isAway && !isInWindow
        if takesSound, pick != nil, !app.downloads.hasPicture(for: item.allIDs, besides: failedVersions) { pick = .audioOnly }
        return app.downloads.source(
            for: item.allIDs, picking: pick, canStream: canStream && entry.answers(without: skips.silent), besides: failedVersions
        )
    }

    /// Chooses what plays: the version asked for by name, else as the size
    /// picked has it.
    private func takeDownload(asked: UUID?) {
        take(source())
        isNamedVersion = asked != nil && localVersion?.id == asked
    }

    private func take(_ source: PlaybackSource) {
        chosenFor = app.sessionQuality
        localVersion = source.download
        localFile = localVersion.map(app.downloads.file(of:))
        isNamedVersion = false
        if localVersion == nil, let now = onlineCopy { firstCopy = now }
    }

    /// The person picked a size on this very title: a version played by its
    /// name no longer stands above it.
    func forgetNamedVersion() { isNamedVersion = false }

    /// Goes over to another version, or between a download and a stream, when
    /// the size picked since this was chosen asks for it. False when what
    /// plays stays. `again`: chosen again although nothing else was picked.
    @discardableResult
    private func followPick(again: Bool = false) -> Bool {
        guard again || chosenFor != app.sessionQuality, !isNamedVersion, !isChangingCopy, output == .here, !(player is AirPlayPlayer) else { return false }
        switch phase {
        case .loading, .playing, .paused, .waiting: break
        case .failed, .ended: return false
        }
        let source = source()
        if waitsForPlay {
            take(source)
            chooseSoundAloneForWaiting()
            return true
        }
        let stays = source.download.map { isPlayingLocal && localVersion?.id == $0.id } ?? !isPlayingLocal
        guard !stays else {
            chosenFor = app.sessionQuality
            return false
        }
        Log.playback("The size picked plays \(source.download == nil ? "from a server" : "from another file on the device")")
        waitTask?.cancel()
        asksAgainOnPlay = false
        isChangingCopy = true
        leaveStream()
        isPlayingLocal = false
        copy = nil
        take(source)
        phase = .loading
        Task {
            if isRunning { await open() }
            isChangingCopy = false
        }
        return true
    }

    /// The downloaded version to go on with once no server plays this.
    private func downloadInstead() -> Download? {
        if let localVersion, localFile != nil, !failedVersions.contains(localVersion.id) { return localVersion }
        return source(canStream: false).download
    }

    /// Plays on from the closest download, from the place reached: no copy
    /// on a server is left to try. False with none on the device.
    /// `wasLocal`: it was another version that failed, and not a server.
    /// `waits`: paused, or not to be played where the app is now.
    private func carryOnFromDownload(
        after failure: PlayerFailure, from: String, logFrom: String, wasLocal: Bool, waits: Bool
    ) async -> Bool {
        guard let version = downloadInstead() else { return false }
        take(.download(version))
        show(
            wasLocal ? "That download could not be played. Playing another version you downloaded."
                : failure == .connectionLost ? "\(from) stopped responding. Carrying on from your download."
                : "The copy on \(from) could not be played. Playing your download.",
            log: "\(logFrom) does not play it; carrying on from a download"
        )
        if isOnDevice {
            await handBack(unseen: !isOnScreen)
            return true
        }
        guard let localFile else { return false }
        // The window cannot show every file: such a one waits for the app.
        if waits || (isInWindow && !Self.avPlayerOpens(localFile)) {
            Log.playback("The download waits for Play")
            asksAgainOnPlay = true
            phase = .paused
            return true
        }
        startLocal(localFile)
        return true
    }

    private func chooseSoundAloneForWaiting() {
        isAudioOnly = localVersion == nil ? app.sessionQuality.level == .audioOnly : isSoundAloneVersion || leavesPictureOut
    }

    /// Whether a download with a picture plays its sound alone: audio only
    /// is on, and the person did not pick this version. Not in the Picture in
    /// Picture window, which is there for a picture.
    private var leavesPictureOut: Bool {
        app.sessionQuality.level == .audioOnly && !isNamedVersion && !isInWindow
    }

    private var isSoundAloneVersion: Bool { localVersion?.effectiveQuality == .audio }
    #endif

    /// Whether audio only can be left for the picture here: not when all
    /// that is downloaded is sound alone, nor when the person picked the
    /// sound alone by its name.
    var canShowPicture: Bool {
        #if !os(tvOS)
        if isPlayingLocal {
            return isAudioOnly && !(isSoundAloneVersion && isNamedVersion)
                && app.downloads.hasPicture(for: item.allIDs, besides: failedVersions)
        }
        #endif
        return isAudioOnly && quality != nil
    }

    /// Turns audio only off, for what is played next too.
    func showPicture() {
        if isPlayingLocal {
            app.chooseQuality(.automatic)
            #if !os(tvOS)
            if isSoundAloneVersion {
                // Another version has the picture.
                isNamedVersion = false
                followPick(again: true)
                return
            }
            #endif
            followQuality()
        } else {
            setQuality(automaticQuality == .audioOnly ? .level(.kbps720) : .automatic)
        }
    }

    /// The film's width over its height, when a server says it.
    var shape: Double? {
        let video = (copy ?? firstCopy)?.video ?? {
            switch item {
            case let .film(entry): entry.movie.copies.first?.sources.first?.video
            case let .episode(entry, _): entry.episode.copies.first?.sources.first?.video
            }
        }()
        if let shape = video?.anamorphicAspect { return shape }
        guard let width = video?.width, let height = video?.height, height > 0 else { return nil }
        return Double(width) / Double(height)
    }

    /// Whether the stream playing is the server's conversion.
    var isConverted: Bool { conversion != nil }

    // MARK: Starting and stopping

    /// In place of `begin()`: paused at its place until the person plays it.
    func waitForPlay() {
        waitsForPlay = true
        #if !os(tvOS)
        chooseSoundAloneForWaiting()
        #endif
        phase = .paused
    }

    func begin() {
        guard tasks.isEmpty else { return }
        isRunning = true
        keepScreenOn()
        #if !os(tvOS)
        NowPlaying.shared.take(for: self)
        #endif
        prepare(player)
        #if !os(tvOS)
        startFollowingAirPlay()
        #endif
        #if os(iOS)
        setUpPictureInPicture()
        #endif
        listen(to: player)
        // Up until the picture shows, and a few seconds more.
        if let note = skips.note {
            show(note, log: "Said that \(skips.count) were skipped", staysUp: true)
            skippedShown = skips.count
        }
        lastMovement = .now
        askedAt = .now
        tasks = [
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    await self?.checkForStall()
                }
            },
        ]
        Task { await open() }
    }

    /// Opens the download, or the nearest server's copy.
    private func open() async {
        // An AirPlay device is given a server's copy, not the download.
        if let localFile, !(isOnDevice && firstCopy != nil) {
            #if os(iOS)
            // A download AVPlayer cannot open is left for a server's
            // copy while the picture is in the window.
            if isInPictureInPicture, let firstCopy, !Self.avPlayerOpens(localFile) {
                await start(firstCopy)
                return
            }
            #endif
            startLocal(localFile)
            return
        }
        guard let firstCopy else {
            await noCopyLeft(mayComeBack: false, reason: "no server holding it is online", message: "No server holding this is online.")
            return
        }
        await start(firstCopy)
    }

    /// Whether what plays is part of a playlist, which skips what will not
    /// play.
    private var isInPlaylist: Bool { sitting?.isPlaylist == true }
    /// Whether a stream that gives no picture is left after a while, though
    /// its server answers: there is something else to play.
    private var leavesDeadStream: Bool {
        #if os(tvOS)
        isInPlaylist
        #else
        isInPlaylist || (!isPlayingLocal && downloadInstead() != nil)
        #endif
    }
    /// Whether this title has shown its picture, on whichever copy.
    private var hasStarted: Bool { pictureSince != nil }

    /// Ends the playback: saves the position and tells the server.
    ///
    /// `goingOn`: another entry of the list starts next, in this one's
    /// place. What the system shows (Now Playing, the Picture in Picture
    /// window) is left up for it, and it does not wait for a server to take
    /// this one's report: in the background, silence is what gets the app
    /// suspended.
    func finish(goingOn: Bool = false) async {
        for task in tasks { task.cancel() }
        tasks = []
        listener?.cancel()
        #if !os(tvOS)
        stopFollowingAirPlay()
        #endif
        #if os(iOS)
        pictureInPictureTask?.cancel()
        if !goingOn || !isInPictureInPicture {
            pictureInPicture?.invalidate()
            pictureInPicture = nil
        }
        if !goingOn { BackgroundTime.shared.end() }
        #endif
        noticeTask?.cancel()
        countdownTask?.cancel()
        waitTask?.cancel()
        sleepTask?.cancel()
        isRunning = false
        keepScreenOn()
        #if !os(tvOS)
        if !goingOn { NowPlaying.shared.release(from: self) }
        #endif
        let last = player.position > .zero ? player.position : position
        player.stop()
        let ended = phase == .ended
        let leaving = session
        let savesPlace = hasStarted
        session = nil
        let closing = Task {
            if !ended { await leaving?.stopped(at: last, savesPlace: savesPlace) }
            await stopConverting()
            try? FileManager.default.removeItem(at: subtitlesFolder)
        }
        if !goingOn { await closing.value }
    }

    /// Tells the server to stop the conversion that was in use.
    private func stopConverting() async {
        guard let conversion else { return }
        self.conversion = nil
        try? await conversion.connection.stopConverting(playSessionID: conversion.playSessionID)
    }

    private func start(_ copy: Copy) async {
        let asked = ContinuousClock.now
        askedAt = asked
        hasPicture = false
        intake = nil
        sentData = nil
        saidSlow = false
        streamURL = nil
        let leavesDeadStream = leavesDeadStream
        if leavesDeadStream {
            // The time a stream is given counts from here, not from when
            // the server has said what it holds.
            lastMovement = .now
            // For `checkForStall`, should what follows fail.
            self.copy = copy
            streamAddress = nil
            logName = app.logName(copy.remoteID)
            serverName = app.serverName(copy.remoteID)
        }
        guard let connection = try? await app.store.connection(for: copy.remoteID) else {
            await copyFailed(.connectionLost, at: position)
            return
        }
        let playSessionID = UUID().uuidString
        guard let stream = await stream(of: copy, from: connection, playSessionID: playSessionID) else {
            await copyFailed(.connectionLost, at: position)
            return
        }
        guard !leavesDeadStream || (isRunning && askedAt == asked && self.copy?.id == copy.id) else { return }
        if isInPlaylist, phase == .paused {
            // Paused while the server was asked.
            asksAgainOnPlay = true
            return
        }
        self.copy = copy
        streamAddress = connection.address
        serverName = app.serverName(copy.remoteID)
        logName = app.logName(copy.remoteID)
        conversion = stream.isConverted ? (connection, playSessionID) : nil
        isAudioOnly = stream.level == .audioOnly
        guard let session = makeSession(for: copy, on: connection, playSessionID: playSessionID, isConverted: stream.isConverted) else {
            fail("This file could not be played.")
            return
        }
        self.session = session
        phase = .loading
        if !leavesDeadStream { lastMovement = .now }
        streamURL = stream.url
        var how = stream.level.map { " at \($0.logName)" } ?? ""
        if let quality, let level = stream.level, quality != level {
            how += " (\(quality.logName) asked, the file is lighter)"
        }
        Log.playback("Playing \(logItem) from \(logName)\(how), \(connection.address.network.phrase), at \(position.formattedAsTime)")
        streamSubtitles = stream.subtitles
        player.play(stream.url, from: position, subtitles: stream.subtitles, shape: stream.shape)
        let start = position
        Task { await session.started(at: start, savesPlace: false) }
    }

    /// The session that saves the place and tells the copy's server.
    private func makeSession(
        for copy: Copy, on connection: RemoteConnection, playSessionID: String, isConverted: Bool
    ) -> PlaybackSession? {
        switch (item, copy) {
        case let (.episode(entry, _), .episode(file)):
            PlaybackSession(
                episode: entry.episode, copy: file, connection: connection, history: app.history,
                playSessionID: playSessionID, isConverted: isConverted
            )
        case let (.film(entry), .film(file)):
            PlaybackSession(
                movie: entry.movie, copy: file, connection: connection, history: app.history,
                playSessionID: playSessionID, isConverted: isConverted
            )
        default:
            nil
        }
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
        quality = nil
        qualityNote = nil
        convertedPicture = nil
        copy = nil
        streamAddress = nil
        serverName = "your downloads"
        logName = "the download"
        #if !os(tvOS)
        // In the background, after an entry of sound alone, a download with
        // a picture plays its sound until the app is in front again.
        isAudioOnly = isSoundAloneVersion || leavesPictureOut || ((followsAudioOnly || (isAudioOnly && output == .here)) && isAway && !isInWindow)
        #endif
        phase = .loading
        lastMovement = .now
        askedAt = .now
        hasPicture = false
        intake = nil
        streamURL = nil
        #if !os(tvOS)
        // With no picture there is nothing to show them over; one left out
        // may be asked for.
        streamSubtitles = isSoundAloneVersion ? [] : (localVersion.map(app.downloads.subtitles(of:)) ?? []).map { kept in
            ExternalSubtitle(
                url: kept.url, title: kept.file.title, language: kept.file.language,
                isForced: kept.file.isForced, isDefault: kept.file.isDefault, isHearingImpaired: kept.file.isHearingImpaired
            )
        }
        #endif
        let beside = streamSubtitles.isEmpty ? "" : ", with \(streamSubtitles.count) subtitle files"
        var sound = isAudioOnly ? ", audio only" : ""
        #if !os(tvOS)
        if let localVersion { sound = " (\(localVersion.effectiveQuality.rawValue))" + sound }
        #endif
        Log.playback("Playing \(logItem) from its download\(sound) at \(position.formattedAsTime)\(beside)")
        player.play(file, from: position, subtitles: streamSubtitles)
        let start = position
        Task { await session.started(at: start, savesPlace: false) }
    }

    // MARK: Controls

    func togglePause() {
        soundPolicy.personChose()
        switch phase {
        case .playing, .loading: pauseNow()
        case .paused: resumeNow()
        default: break
        }
    }

    private func pauseNow() {
        player.pause()
        phase = .paused
        app.keepOpenPlayback(self)
        report(isPaused: true)
    }

    private func resumeNow() {
        if waitsForPlay {
            waitsForPlay = false
            #if !os(tvOS)
            // It may have been removed since the app opened, its server may
            // be gone, or another size picked.
            if !isNamedVersion || localFile.map({ !FileManager.default.fileExists(atPath: $0.path) }) == true { takeDownload(asked: nil) }
            #endif
            phase = .loading
            begin()
            return
        }
        #if !os(tvOS)
        if followPick() { return }
        #endif
        if asksAgainOnPlay {
            asksAgainOnPlay = false
            stoppedAt = nil
            phase = .loading
            lastMovement = .now
            Task {
                #if !os(tvOS)
                // With its server known to be away, the download at once.
                if copy != nil, let version = source().download {
                    take(.download(version))
                    copy = nil
                }
                #endif
                if let copy { await start(copy) } else { await open() }
            }
            return
        }
        #if os(iOS)
        // A call or another app made it inactive when it took the sound.
        if let problem = AirPlay.shared.keepSoundActive() { Log.playback("The audio session is not active (\(problem))") }
        #endif
        player.resume()
        phase = .playing
        lastMovement = .now
        report(isPaused: false)
    }

    /// The screen stays on while there is a film to watch, or one is about
    /// to come (loading, a server on its way back, the countdown to the
    /// next entry). Paused, by whoever paused it, it may sleep; so it may
    /// with the sound alone, and once nothing more plays.
    private func keepScreenOn() {
        let isWatched = switch phase {
        case .loading, .playing, .waiting: true
        case .ended: if case .next = ending { true } else { false }
        case .paused, .failed: false
        }
        screen.set(isRunning && !isAudioOnly && isWatched)
    }

    /// The system took the sound from what plays, or gave it back.
    private func soundChanged(_ event: SoundEvent) {
        let action = soundPolicy.action(for: event, isPlaying: phase == .playing || phase == .loading, mayPlay: mayPlayHere)
        switch action {
        case .pause:
            Log.playback(event == .outputLost ? "The headphones are gone: pausing" : "Something else took the sound: pausing")
            pauseNow()
        case .resume where phase == .paused:
            Log.playback("The sound is back: playing on")
            resumeNow()
        default:
            break
        }
    }

    /// Whether play, pause and seeks from outside the screen (headphones,
    /// the Lock Screen, the Mac's media keys) can act now.
    var canBeControlled: Bool {
        switch phase {
        case .loading, .playing, .paused: true
        case .waiting, .failed, .ended: false
        }
    }

    /// Plays on, when paused.
    func play() {
        if phase == .paused { togglePause() }
    }

    /// Pauses, when playing.
    func pause() {
        if phase == .playing || phase == .loading { togglePause() }
    }

    /// Tells the system what plays and where it has got to.
    private func nowPlayingChanged() {
        #if !os(tvOS)
        NowPlaying.shared.update(self)
        #endif
        #if os(iOS)
        pictureInPicture?.playbackChanged()
        #endif
    }

    func seek(to target: Duration) {
        var target = max(.zero, target)
        if let duration { target = min(target, duration - .seconds(1)) }
        position = target
        lastMovement = .now
        seekedByHand = true
        Log.playback("Seek to \(target.formattedAsTime)")
        nowPlayingChanged()
        app.keepOpenPlayback(self)
        if !waitsForPlay { Task { await player.seek(to: target) } }
    }

    func skip(by amount: Duration) {
        seek(to: position + amount)
    }

    func selectSubtitles(_ id: PlayerTrack.ID?) {
        if isConverted, let copy {
            // The server draws them into the picture: the stream is asked
            // for again with them.
            let track = subtitleTracks.first { $0.id == id }
            trackOverride.subtitle = track.map {
                .track(language: $0.languageTag, isForced: $0.isForced, isHearingImpaired: $0.isHearingImpaired)
            } ?? .off
            pickedTracks = (copy.id, pickedTracks?.copy == copy.id ? pickedTracks?.audio : nil, .some(id))
            Log.playback("Subtitles changed on a converted stream; asking for it again")
            restartStream()
            return
        }
        player.selectSubtitleTrack(id)
        subtitleTracks = player.subtitleTracks
        // Kept for another copy and the next episode, by language.
        let track = subtitleTracks.first { $0.id == id }
        trackOverride.subtitle = track.map {
                .track(language: $0.languageTag, isForced: $0.isForced, isHearingImpaired: $0.isHearingImpaired)
            } ?? .off
    }

    func selectAudio(_ id: PlayerTrack.ID) {
        if isConverted, let copy {
            // A converted stream carries one sound track: it is asked for
            // again with this one.
            if let language = audioTracks.first(where: { $0.id == id })?.languageTag { trackOverride.audioLanguage = language }
            pickedTracks = (copy.id, id, pickedTracks?.copy == copy.id ? pickedTracks?.subtitle : nil)
            Log.playback("Sound changed on a converted stream; asking for it again")
            restartStream()
            return
        }
        player.selectAudioTrack(id)
        audioTracks = player.audioTracks
        if let language = audioTracks.first(where: { $0.id == id })?.languageTag {
            trackOverride.audioLanguage = language
        }
    }

    /// Gives an engine the sitting's speed, volume and night mode. Always
    /// all of the sound's: the last engine's may still be in force.
    private func prepare(_ player: any Player) {
        if rate != 1 { player.setRate(rate) }
        player.setVolume(Double(volume) / 100)
        player.setNightMode(nightMode)
    }

    /// The volume is the person's setting too, and so stays for every
    /// title, unless a launch request asks (`remembers`).
    func setVolume(_ volume: Int, remembers: Bool = true) {
        if remembers { UserDefaults.standard.set(volume, forKey: PlaybackSettings.volumeKey) }
        guard volume != self.volume else { return }
        self.volume = volume
        player.setVolume(Double(volume) / 100)
        Log.playback("Volume \(volume)%")
    }

    /// As `setVolume`.
    func setNightMode(_ isOn: Bool, remembers: Bool = true) {
        if remembers { UserDefaults.standard.set(isOn, forKey: PlaybackSettings.nightModeKey) }
        guard isOn != nightMode else { return }
        nightMode = isOn
        player.setNightMode(isOn)
        Log.playback("Night mode \(isOn ? "on" : "off")")
    }

    func setRate(_ rate: Double) {
        self.rate = rate
        player.setRate(rate)
        Log.playback("Speed \(rate.formattedAsRate)")
    }

    /// Plays on at another quality from the same position. It lasts until
    /// the app quits: this sitting, and every playback after it
    /// (`AppModel.chooseQuality`). Automatic goes back to the setting for
    /// the network.
    func setQuality(_ choice: QualityChoice, remembers: Bool = true) {
        guard quality != nil else { return }
        app.chooseQuality(choice, remembers: remembers)
        followQuality()
    }

    /// Plays on at the quality chosen for the session, when it is not the
    /// one playing.
    func followQuality() {
        #if !os(tvOS)
        if followPick() { return }
        // Audio only leaves out the picture of a download that has one.
        if isPlayingLocal, !isSoundAloneVersion, isAudioOnly != leavesPictureOut {
            isAudioOnly = leavesPictureOut
            Log.playback(isAudioOnly ? "The download's sound alone" : "The download with its picture")
        }
        #endif
        guard quality != nil else { return }
        let level = app.sessionQuality.wanted(setting: PlaybackSettings.quality(for: network ?? .local))
        // What is asked for is already playing: it stays.
        guard level != quality else { return }
        Log.playback("Quality \(level.logName)")
        restartStream()
    }

    /// Asks for the same copy again from the position reached: after a
    /// change of quality, or of tracks on a converted stream.
    private func restartStream() {
        guard let copy, !isPlayingLocal, output == .here, !isChangingCopy else { return }
        #if !os(tvOS)
        guard !(player is AirPlayPlayer) else { return }
        #endif
        isChangingCopy = true
        leaveStream()
        Task {
            await start(copy)
            isChangingCopy = false
        }
    }

    /// Lets go of what plays, its place noted, for something else of the
    /// same title to start there.
    private func leaveStream() {
        let reached = player.position > .zero ? player.position : position
        position = reached
        player.stop()
        if let session {
            Task { [hasStarted] in await session.stopped(at: reached, savesPlace: hasStarted) }
        }
        session = nil
        let leaving = conversion
        conversion = nil
        if let leaving {
            Task { try? await leaving.connection.stopConverting(playSessionID: leaving.playSessionID) }
        }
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
        } else if isInPlaylist, case .waiting = phase {
            // Nor does it go on to another title.
            waitTask?.cancel()
            asksAgainOnPlay = true
            phase = .paused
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
            if isConverted {
                // The sound and subtitles were chosen when it was asked for.
                chapters = player.chapters
            } else {
                chooseTracks()
            }

        case let .position(newPosition):
            if newPosition != position { lastMovement = .now }
            position = newPosition
            nowPlayingChanged()
            app.keepOpenPlayback(self, now: false)
            hasPicture = true
            if let stoppedAt, newPosition > stoppedAt.position + PlaybackTrouble.playedOn { self.stoppedAt = nil }
            if !isConverted {
                if player.subtitleTracks != subtitleTracks { subtitleTracks = player.subtitleTracks }
                if player.audioTracks != audioTracks { audioTracks = player.audioTracks }
            }
            if pictureSince == nil || phase == .loading {
                lastMovement = .now
                if phase == .loading { phase = .playing }
                if pictureSince == nil {
                    pictureSince = .now
                    if let note = skips.note {
                        show(note, log: "On to one that plays")
                        skippedShown = skips.count
                        skips = SkipRun()
                    }
                    #if os(iOS)
                    // The engine of the entry before lets go of the sound
                    // as it closes, which may be after this one took it.
                    if let problem = AirPlay.shared.keepSoundActive() { Log.playback("The audio session is not active (\(problem))") }
                    #endif
                }
                Log.playback("Picture from \(logName) at \(newPosition.formattedAsTime)")
            }
            let isPaused = isPaused
            Task { [session] in await session?.progressed(to: newPosition, isPaused: isPaused) }

        case .paused:
            // The engine was stopped from outside and says so: whatever the
            // reason, the button and the system show what is true.
            guard phase == .playing || phase == .loading else { return }
            Log.playback("The system stopped the playback: paused")
            pauseNow()

        case .resumed:
            guard phase == .paused else { return }
            Log.playback("Playing again, started from outside the app")
            resumeNow()

        case .ended:
            guard phase != .ended else { return }
            Log.playback("\(logItem) played to the end")
            phase = .ended
            app.forgetOpenPlayback()
            #if os(iOS)
            if sitting != nil, isAudioOnly || isInPictureInPicture || isOnDevice { BackgroundTime.shared.begin() }
            #endif
            // The very end counts as played whatever the catalog's length.
            let saving = Task { [session, position, duration, history = app.history, ids = historyIDs] in
                await session?.stopped(at: duration ?? position)
                await history.setPlayed(true, for: ids)
            }
            // In the background the next entry does not wait for the server
            // to take the report.
            if !isAway { await saving.value }
            if sleepTimer == .endOfItem {
                Log.playback("Sleep timer: stopping at the end")
                app.closePlayback()
            } else if !offerNext() {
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
        \(rate == 1 ? "" : ", at \(rate.formattedAsRate)")\(volume == 100 ? "" : ", volume \(volume)%")\(nightMode && player.offersNightMode ? ", night mode" : "")
        """)
    }

    /// An engine may sit on a dead connection without saying so. When the
    /// position has not moved for a while, the copy's server is checked, and
    /// if it does not answer the copy is treated as dropped. In a playlist so
    /// is one whose server answers and sends nothing (`PlaybackTrouble`).
    private func checkForStall() async {
        guard phase == .playing || phase == .loading, !isChangingCopy else { return }
        if isPlayingLocal {
            await checkDownloadForStall()
            return
        }
        guard let copy else { return }
        let leavesDeadStream = leavesDeadStream
        let asked = askedAt
        func isSame() -> Bool {
            copy.id == self.copy?.id && asked == askedAt && !isChangingCopy && (phase == .playing || phase == .loading)
        }
        let isOpening = phase == .loading || !hasPicture
        var stream = PlaybackTrouble.Stream(
            inPlaylist: leavesDeadStream, isOpening: isOpening, isConverted: isConverted || isOnDevice, mayPlay: mayPlayHere,
            isAway: isAway, quiet: ContinuousClock.now - lastMovement
        )
        if leavesDeadStream, stream.quiet > PlaybackTrouble.standstill {
            stream.sinceData = await sinceData()
            if let sentData, ContinuousClock.now - sentData < .seconds(10) { stream.sendsData = true }
            #if os(iOS)
            // The sound may have run out: silence gets the app suspended.
            if isAway { BackgroundTime.shared.begin() }
            #endif
        }
        guard stream.action == .askServer else { return }
        let snapshot = await app.health.check([copy.remoteID])
        guard isSame() else { return }
        let address = await app.store.currentAddress(of: copy.remoteID)
        let isThere = snapshot[copy.remoteID]?.isOnline == true
        // Not yet at an address in a playlist: it is being asked for one.
        let isSameAddress = address == streamAddress || (leavesDeadStream && streamAddress == nil)
        stream.server = !isThere ? .silent : isSameAddress ? .answers : .answersElsewhere
        stream.quiet = ContinuousClock.now - lastMovement
        if stream.action == .askForData {
            var sends = false
            // None yet when the server has not even said what it holds.
            if let streamURL, let connection = try? await app.store.connection(for: copy.remoteID) {
                sends = await connection.sendsData(at: streamURL)
            }
            guard isSame() else { return }
            stream.sendsData = sends
            if sends { sentData = .now }
            stream.quiet = ContinuousClock.now - lastMovement
        }
        let seconds = stream.quiet.components.seconds
        guard stream.action == .leave else {
            // Slow, not gone. Give it the same time again.
            if !leavesDeadStream {
                lastMovement = .now
            } else if stream.quiet > PlaybackTrouble.stopped, !saidSlow {
                saidSlow = true
                Log.playback("No picture for \(seconds) s, and \(logName) is still at it")
            }
            return
        }
        switch stream.server {
        case .answersElsewhere: Log.playback("No picture for \(seconds) s and \(logName) answers at another address")
        case .answers: Log.playback("No picture for \(seconds) s, though \(logName) answers")
        default: Log.playback("No picture for \(seconds) s and \(logName) does not answer")
        }
        await copyFailed(.connectionLost, at: position)
    }

    /// A download an engine neither opens nor gives up on.
    private func checkDownloadForStall() async {
        guard isInPlaylist, mayPlayHere, ContinuousClock.now - lastMovement > PlaybackTrouble.stopped else { return }
        Log.playback("No picture from the download for \(PlaybackTrouble.stopped.components.seconds) s")
        await copyFailed(.unsupportedMedia, at: position)
    }

    /// How long ago the engine last took anything in, when it can say.
    private func sinceData() async -> Duration? {
        let asked = askedAt
        guard let value = await player.intake(), asked == askedAt else { return nil }
        // The first look at it: nothing says yet that more comes.
        if let intake, intake.value == value { return ContinuousClock.now - intake.changed }
        intake = (value, .now)
        return .zero
    }

    // MARK: Carrying on from another copy

    private func copyFailed(_ failure: PlayerFailure, at failedAt: Duration) async {
        guard !isChangingCopy, phase != .ended else { return }
        isChangingCopy = true
        defer { isChangingCopy = false }
        var failure = failure
        let wasPaused = phase == .paused

        let from = serverName
        let logFrom = logName
        // Keep the furthest point reached, so nothing is watched twice.
        position = failedAt > .zero ? failedAt : position
        Log.playback("Copy on \(logFrom) failed (\(failure.logKind)) at \(position.formattedAsTime)")
        player.stop()
        #if os(iOS)
        // A file AVPlayer did not open for the window: the same copy, as
        // the server converts it.
        if isInPictureInPicture, failure != .connectionLost, !isPlayingLocal, conversion == nil, let copy,
           convertedForWindow.insert(copy.id).inserted
        {
            Log.playback("Picture in Picture: AVPlayer could not open the file; trying the server's conversion")
            if let session {
                let position = position
                Task { [hasStarted] in await session.stopped(at: position, savesPlace: hasStarted) }
            }
            session = nil
            phase = .loading
            await start(copy)
            return
        }
        #endif
        // A download that does not play is left for a server's copy.
        let wasLocal = isPlayingLocal
        if isPlayingLocal {
            isPlayingLocal = false
            localFile = nil
            #if !os(tvOS)
            if let localVersion { failedVersions.insert(localVersion.id) }
            #endif
        }

        if let session {
            // The server may be gone: do not wait for it to take the report.
            let position = position
            Task { [hasStarted] in await session.stopped(at: position, savesPlace: hasStarted) }
        }
        session = nil
        if isInPlaylist {
            if hasStarted, stoppedAt == nil { stoppedAt = (.now, position) }
            if phase == .paused || !mayPlayHere {
                // Nothing is decided, or played, until the person plays on.
                Log.playback("Paused: asked for again on Play")
                await stopConverting()
                asksAgainOnPlay = true
                phase = .paused
                return
            }
            if failure != .connectionLost, !wasLocal, let copy {
                // An engine says the same of a file it cannot open and of a
                // server that refuses the connection. Once a picture has
                // shown, the file is one it opens.
                if hasPicture {
                    failure = .connectionLost
                } else {
                    let snapshot = await app.health.check([copy.remoteID])
                    if snapshot[copy.remoteID]?.isOnline != true { failure = .connectionLost }
                }
            }
        }
        if let leaving = conversion {
            conversion = nil
            Task { try? await leaving.connection.stopConverting(playSessionID: leaving.playSessionID) }
        }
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
        } else {
            #if !os(tvOS)
            if await carryOnFromDownload(after: failure, from: from, logFrom: logFrom, wasLocal: wasLocal, waits: wasPaused || !mayPlayHere) { return }
            #endif
            let isFile = failure != .connectionLost
            // A download that stopped partway may go on from a server.
            let mayComeBack = !dropped.isEmpty || (wasLocal && hasStarted && isInPlaylist && !itemCopies.isEmpty)
            await noCopyLeft(
                mayComeBack: mayComeBack,
                reason: wasLocal ? "its download could not be played" : isFile ? "the file could not be played" : "\(from) is not sending it",
                from: from
            )
        }
    }

    /// The servers holding this title.
    private var itemCopies: Set<RemoteID> {
        switch item {
        case let .film(entry): Set(entry.movie.copies.map(\.id.remoteID))
        case let .episode(entry, _): Set(entry.episode.copies.map(\.id.remoteID))
        }
    }

    // MARK: When no copy is left

    /// Nothing holding this title plays it now: waits, goes on in the list
    /// or says so, as `PlaybackTrouble.Stuck` has it. `reason` is a clause
    /// for the note; `message` is what is said outside a playlist.
    private func noCopyLeft(
        mayComeBack: Bool, reason: String, from: String = "The server", message: String = "This file could not be played."
    ) async {
        switch await actOnTrouble(mayComeBack: mayComeBack, reason: reason, message: message) {
        case .wait:
            if !isInPlaylist || hasStarted {
                phase = .waiting("\(from) stopped responding and no other server holding this is answering. Your place is saved.")
            } else {
                phase = .waiting("\(from) is not answering, and no other server holding this is.")
            }
            Log.playback("No other copy online; waiting")
            waitTask?.cancel()
            waitTask = Task { [weak self] in await self?.waitForACopy(mayComeBack: mayComeBack, reason: reason) }
        case .goOn, .stop, .stopAtTheEnd:
            break
        }
    }

    /// Decides, and acts on anything but waiting.
    private func actOnTrouble(
        mayComeBack: Bool, reason: String, message: String = "This file could not be played."
    ) async -> PlaybackTrouble.Stuck.Action {
        // Fresh: the servers were asked when the last copy failed, or just
        // now while waiting.
        let states = await app.health.snapshot
        let holders = itemCopies
        let silent = holders.filter { states[$0]?.isOnline != true }
        let isServers = mayComeBack && !holders.isEmpty && silent == holders
        let sitting = currentSitting
        // After a server that does not answer, only what is ready.
        let avoided = isServers ? skips.silent.union(silent) : skips.silent
        let step = sitting.map { nextStep(in: $0, avoiding: isInPlaylist ? avoided : []) }
        let stuck = PlaybackTrouble.Stuck(
            inPlaylist: isInPlaylist, hasStarted: hasStarted, isByHand: sitting?.isByHand == true, isPaused: phase == .paused,
            mayPlay: mayPlayHere, isAway: isAway, sleepsAfterThis: sleepTimer == .endOfItem, mayComeBack: mayComeBack,
            serverAnswers: !isServers, waited: ContinuousClock.now - (stoppedAt?.time ?? askedAt), hasNext: step?.next != nil
        )
        let action = stuck.action
        guard action != .wait else { return action }
        guard isInPlaylist, let sitting, let step else {
            fail(message)
            return action
        }
        let why = isServers ? "no server holding it is answering" : reason
        let place = hasStarted ? " Your place is saved." : ""
        switch action {
        case .goOn:
            skips.skip(quoted(item, in: sitting), because: hasStarted ? "it stopped partway, and \(why)" : why, silent: isServers ? silent : [])
            await skip(to: step, in: sitting)
        case .stopAtTheEnd:
            skips.skip(quoted(item, in: sitting), because: hasStarted ? "it stopped partway, and \(why)" : why)
            skips.pass(over: step.skipped.count)
            let which = skips.count == 1 ? ". \(skips.note ?? "")" : ": \(skips.count) titles were skipped."
            stop("Nothing more in the playlist can be played now\(which)\(place)", isEnd: true)
            Log.playback("Nothing more in the playlist can be played now; \(skips.count) skipped")
        case .stop, .wait:
            let timer = sleepTimer == .endOfItem ? " The sleep timer ends here, so nothing else starts." : ""
            stop("This can't be played now: \(why).\(place)\(timer)")
            Log.playback("\(logItem) cannot be played; stopping here")
        }
        return action
    }

    /// The title in a message: “Big Buck Bunny”.
    private func quoted(_ entry: Item, in sitting: PlaybackSitting) -> String { "“\(entry.shortName(in: sitting))”" }

    /// Goes on past a title that does not play, with no countdown. The
    /// title stays as it was: in the playlist, unwatched, its place kept.
    private func skip(to step: PlaybackQueue.Step, in sitting: PlaybackSitting) async {
        guard let index = step.next, let entry = step.entry else { return }
        skips.pass(over: step.skipped.count)
        Log.playback("""
        \(logItem) does not play: skipped, on to entry \(index + 1) of \(sitting.queue.entries.count)\(skippedForLog(step.skipped))
        """)
        #if os(iOS)
        if isAway { BackgroundTime.shared.begin() }
        #endif
        waitTask?.cancel()
        notice = nil
        if change(to: entry) == .whenInFront {
            startCountdown(to: entry, note: skips.note, atOnce: true)
            return
        }
        let next = sitting.moving(to: index, from: item, having: [])
        // Not from the task that is cancelled as this one finishes.
        Task { await app.playOn(from: self, with: entry, in: next) }
    }

    /// Says what is wrong, once, and leaves it to the person.
    private func stop(_ message: String, isEnd: Bool = false) {
        notice = nil
        if isEnd {
            ending = .unavailable(message)
            phase = .ended
        } else {
            phase = .failed(message)
        }
        #if os(iOS)
        BackgroundTime.shared.end()
        #endif
    }

    /// Nothing more can be done for this entry. In front, the player says
    /// so and the person decides; with the sound alone in the background,
    /// or in the window, the list goes on to its next entry.
    private func fail(_ reason: String) {
        phase = .failed(reason)
        if sitting != nil, isAway {
            Log.playback("\(logItem) cannot be played; going on in the list")
            if offerNext() { return }
        }
        #if os(iOS)
        BackgroundTime.shared.end()
        #endif
    }

    /// While waiting, looks every few seconds for a server that came back.
    /// A playlist looks more often, and goes on once it has waited enough.
    private func waitForACopy(mayComeBack: Bool, reason: String) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(isInPlaylist ? 2 : 5))
            guard !Task.isCancelled, case .waiting = phase else { return }
            await lookForACopy()
            guard isInPlaylist else { continue }
            guard !Task.isCancelled, !isChangingCopy, case .waiting = phase else { return }
            guard await actOnTrouble(mayComeBack: mayComeBack, reason: reason) == .wait else { return }
            #if os(iOS)
            // Nothing to go on to: it waits here for its server.
            if let stoppedAt, ContinuousClock.now - stoppedAt.time > PlaybackTrouble.comesBackAway + .seconds(5) {
                BackgroundTime.shared.end()
            }
            #endif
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

    /// What the player in use is given, and how.
    private struct Stream {
        let url: URL
        let isConverted: Bool
        /// The level the stream was asked at; nil for AirPlay.
        let level: StreamLevel?
        /// Subtitle files to show beside it: for the file as it is, those
        /// the server keeps beside the video.
        var subtitles: [ExternalSubtitle] = []
        /// The picture's shape, for a conversion of a file whose pixels are
        /// not square: the engine may not find it in the stream.
        var shape: Double?
    }

    /// The stream for the player in use: for an AirPlay device, the
    /// server's converted version for TVs; otherwise the quality asked for
    /// (the one chosen until the app quits, else the setting for the
    /// network the server is reached on): the file as it is, or the server's conversion at that
    /// level, with the sound and subtitles the person's languages ask for.
    private func stream(of copy: Copy, from connection: RemoteConnection, playSessionID: String) async -> Stream? {
        #if os(iOS)
        if let sender = player as? AirPlayPlayer, sender.isForPictureInPicture {
            return await pictureInPictureStream(of: copy, from: connection, playSessionID: playSessionID)
        }
        #endif
        #if !os(tvOS)
        if player is AirPlayPlayer {
            quality = nil
            qualityNote = nil
            convertedPicture = nil
            return connection.airPlayStreamURL(itemID: copy.itemID, mediaSourceID: copy.mediaSourceID, isAnamorphic: copy.isAnamorphic)
                .map { Stream(url: $0, isConverted: false, level: nil) }
        }
        #endif
        network = connection.address.network
        // After an entry of sound alone, the background only takes another.
        let choice = followsAudioOnly && isAway ? .level(.audioOnly) : app.sessionQuality
        let decision = choice.decide(
            setting: PlaybackSettings.quality(for: connection.address.network),
            width: copy.video?.width, height: copy.video?.height, bitrate: copy.bitrate
        )
        let wanted = decision.wanted
        quality = wanted
        let level = decision.played
        guard let conversion = level.conversion else {
            // Not worth waiting for to start the file as it is.
            convertedPicture = app.convertedPicture(of: copy.video, on: copy.remoteID)
            qualityNote = wanted == .original ? convertedPicture?.note : "This file is lighter than \(wanted.label): it plays as it is."
            if wanted == .original { restoreEngineTracks() }
            let subtitles = await subtitlesBeside(copy, from: connection)
            return connection.directStreamURL(itemID: copy.itemID, mediaSourceID: copy.mediaSourceID)
                .map { Stream(url: $0, isConverted: false, level: .original, subtitles: subtitles) }
        }
        if level == .audioOnly {
            convertedPicture = nil
            qualityNote = "The sound alone, with no picture and no subtitles. It stays on for everything you play, also after you quit, until you choose another quality."
        } else {
            convertedPicture = await app.convertedPicture(of: copy.video, from: connection)
            qualityNote = convertedPicture?.note
            if convertedPicture == .wrongColours, !toldOfColours {
                toldOfColours = true
                show(
                    "Colours are wrong at \(level.label) on this server. Choose Original in Quality to see them right.",
                    log: "Converted Dolby Vision will show wrong colours at \(level.rawValue)"
                )
            } else if convertedPicture == .faded {
                Log.playback("Converted HDR will look faded at \(level.rawValue)")
            }
        }
        let tracks = await convertedTracks(of: copy, from: connection, audioOnly: level == .audioOnly)
        let url = connection.hlsStreamURL(
            itemID: copy.itemID, mediaSourceID: copy.mediaSourceID, conversion: conversion, playSessionID: playSessionID,
            audioStreamIndex: tracks.audio, subtitleStreamIndex: tracks.subtitle
        )
        return url.map { Stream(url: $0, isConverted: true, level: level, shape: copy.video?.anamorphicAspect) }
    }

    /// The subtitle files a server keeps beside a copy's video, which the
    /// file as it is does not carry: fetched to the device once per copy,
    /// so that the engine lists them with the file's own tracks. Their
    /// list comes from the same answer a converted stream's tracks do. A
    /// server slow to answer only costs them: the film starts without.
    private func subtitlesBeside(_ copy: Copy, from connection: RemoteConnection) async -> [ExternalSubtitle] {
        if let copySubtitles, copySubtitles.copy == copy.id { return copySubtitles.files }
        if sourceStreams?.copy != copy.id {
            guard let streams = try? await connection.sourceStreams(
                itemID: copy.itemID, mediaSourceID: copy.mediaSourceID, timeout: .seconds(4)
            ) else { return [] }
            sourceStreams = (copy.id, streams)
        }
        let wanted = SubtitleSelection.external.streams(in: sourceStreams?.streams ?? [])
        guard !wanted.isEmpty else {
            copySubtitles = (copy.id, [])
            return []
        }
        let folder = subtitlesFolder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        guard let fetched = try? await connection.fetchSubtitles(
            wanted, itemID: copy.itemID, mediaSourceID: copy.mediaSourceID, into: folder, timeout: .seconds(4)
        ) else { return [] }
        let files = fetched.files.map { file in
            ExternalSubtitle(
                url: folder.appending(path: file.fileName), title: file.title, language: file.language,
                isForced: file.isForced, isDefault: file.isDefault, isHearingImpaired: file.isHearingImpaired
            )
        }
        // Kept for the copy unless some did not come: those are asked for
        // again the next time it starts.
        if fetched.missed == 0 { copySubtitles = (copy.id, files) }
        let asked = wanted.count
        Log.playback("Subtitles beside the file: \(files.count) of \(asked)")
        return files
    }

    /// Leaving a converted stream for the file as it is: its tracks are the
    /// engine's again, once it lists them.
    private func restoreEngineTracks() {
        if sourceStreams != nil, !isConverted {
            audioTracks = []
            subtitleTracks = []
        }
    }

    /// The source's sound and subtitle streams for a converted stream of a
    /// copy, as the person's languages choose them (or as picked by hand),
    /// and shown in the menus as its tracks. Without the server's list, the
    /// server's own choice of sound and no subtitles.
    /// Audio only offers no subtitles: there is no picture to show them over.
    private func convertedTracks(of copy: Copy, from connection: RemoteConnection, audioOnly: Bool = false) async -> (audio: Int?, subtitle: Int?) {
        if sourceStreams?.copy != copy.id {
            let streams = (try? await connection.sourceStreams(
                itemID: copy.itemID, mediaSourceID: copy.mediaSourceID, timeout: .seconds(8)
            )) ?? []
            sourceStreams = (copy.id, streams)
        }
        let streams = sourceStreams?.streams ?? []
        func track(_ stream: SourceStream) -> PlayerTrack {
            PlayerTrack(
                id: stream.index, title: stream.title, languageCode: stream.language, isForced: stream.isForced,
                isDefault: stream.isDefault, isSelected: stream.isDefault, isHearingImpaired: stream.isHearingImpaired,
                fallbackName: stream.displayTitle ?? "Track \(stream.index)"
            )
        }
        let audio = streams.filter { $0.kind == .audio }.map(track)
        let subtitles = audioOnly ? [] : streams.filter { $0.kind == .subtitle }.map(track)
        let choice = PlaybackSettings.trackPreferences.choose(audio: audio, subtitles: subtitles, keeping: trackOverride)
        var chosenAudio = choice.audio
        var chosenSubtitle = choice.subtitle
        if let picked = pickedTracks, picked.copy == copy.id {
            if let id = picked.audio { chosenAudio = id }
            if let id = picked.subtitle { chosenSubtitle = id }
        }
        audioTracks = audio.map { $0.selected($0.id == chosenAudio) }
        subtitleTracks = subtitles.map { $0.selected($0.id == chosenSubtitle) }
        chapters = []
        let sound = audio.first { $0.id == chosenAudio }?.language ?? "unknown"
        let shown = subtitles.first { $0.id == chosenSubtitle }.map { $0.language ?? "unknown" }
        let kind = audioOnly ? "Audio only" : "Converted stream"
        Log.playback("\(kind): \(audio.count) sound, \(subtitles.count) subtitles. Sound \(sound), subtitles \(shown ?? "off")")
        return (chosenAudio, chosenSubtitle)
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

    // MARK: Next and Previous

    /// Starts what is next now, without waiting for the countdown.
    func playNext() {
        guard case let .next(next, _, _) = ending, let sitting = currentSitting else { return }
        countdownTask?.cancel()
        Task {
            // Looked up again: its server may have gone since the offer.
            if let fresh = app.playlistCatalog.current(next), fresh.isPlayable, change(to: fresh) != .whenInFront,
               let index = sitting.queue.index(of: next) {
                await app.playOn(from: self, with: fresh, in: sitting.moving(to: index, from: item, having: historyIDs))
            } else if !offerNext() {
                app.closePlayback()
            }
        }
    }

    /// The show being played, when an episode is.
    var showID: ShowID? {
        if case let .episode(_, show) = item { show.id } else { nil }
    }

    /// Whether the player shows Next and Previous: what plays is part of
    /// an ordered list, and has not ended.
    var offersNextAndPrevious: Bool { sitting != nil && ending == nil }

    /// Whether Next has anything to go to: something follows in the list,
    /// playable now or not (Next then says it cannot be played).
    var canGoNext: Bool {
        guard offersNextAndPrevious, let sitting else { return false }
        return sitting.queue.hasEntry(after: sitting.index, covered: sitting.covered.union(historyIDs))
    }

    /// Whether Previous does anything: back to the start of this one, or
    /// to the one before.
    var canGoPrevious: Bool {
        guard offersNextAndPrevious, let sitting else { return false }
        return positionForPrevious > PlaybackQueue.previousRestartsAfter
            || sitting.queue.hasEntry(before: sitting.index, playing: Set(historyIDs))
    }

    /// How far into this entry Previous counts it: its position, but no
    /// more than the time since its picture showed until the person moves
    /// in it: an entry carried on from its saved place has only just begun
    /// for the person.
    var positionForPrevious: Duration {
        guard !seekedByHand, let pictureSince else { return position }
        return min(position, ContinuousClock.now - pictureSince)
    }

    /// The sitting with its queue as the catalog has it now.
    private var currentSitting: PlaybackSitting? {
        sitting?.refreshed(show: showID.flatMap(app.showEntry(for:)), playing: item)
    }

    /// Goes on to the list's next entry that can be played, before this
    /// one has ended. Its place is saved as when the player closes.
    func skipToNext() {
        guard offersNextAndPrevious, let sitting = currentSitting else { return }
        let step = nextStep(in: sitting)
        guard let index = step.next, let entry = step.entry else {
            show(step.skipped.isEmpty
                ? "This is the last \(sitting.entryName) in \(sitting.listName)."
                : "Nothing after this in \(sitting.listName) can be played now.")
            return
        }
        guard mayChange(to: entry) else { return }
        Log.playback("Next: entry \(index + 1) of \(sitting.queue.entries.count)\(skippedForLog(step.skipped))")
        Task { await app.playOn(from: self, with: entry, in: sitting.moving(to: index, from: item, having: historyIDs)) }
    }

    /// Back to the start of this entry when more than five seconds into
    /// it, else to the list's entry before it that can be played.
    func skipToPrevious() {
        guard offersNextAndPrevious, let sitting = currentSitting else { return }
        switch sitting.queue.back(
            from: sitting.index, at: positionForPrevious, playing: Set(historyIDs), current: { self.stateForDevice($0) }
        ) {
        case .restart:
            Log.playback("Previous: back to the start")
            seek(to: .zero)
        case let .entry(index, entry):
            guard mayChange(to: entry) else { return }
            Log.playback("Previous: entry \(index + 1) of \(sitting.queue.entries.count)")
            Task { await app.playOn(from: self, with: entry, in: sitting.moving(to: index, from: item, having: historyIDs, byHand: true)) }
        case let .none(skipped):
            show(skipped.isEmpty
                ? "This is the first \(sitting.entryName) in \(sitting.listName)."
                : "Nothing before this in \(sitting.listName) can be played now.")
        }
    }

    /// The list's next entry that can be played where the person is. On an
    /// AirPlay device in the background, what only this device can play (a
    /// download no server online holds) is stepped over; with nothing else
    /// left, it is the next one, and waits for the app. `avoiding` servers
    /// found not to answer, only what would play at once will do.
    private func nextStep(in sitting: PlaybackSitting, avoiding silent: Set<RemoteID> = []) -> PlaybackQueue.Step {
        let covered = sitting.covered.union(historyIDs)
        if !silent.isEmpty {
            func ready(_ entry: Item?) -> Item? { entry.flatMap { $0.isReady(without: silent) ? $0 : nil } }
            let step = sitting.queue.step(after: sitting.index, covered: covered) { ready(self.stateForDevice($0)) }
            if step.next != nil { return step }
            return sitting.queue.step(after: sitting.index, covered: covered) { ready(self.app.playlistCatalog.current($0)) }
        }
        if isOnDevice, !isOnScreen {
            let step = sitting.queue.step(after: sitting.index, covered: covered) { self.stateForDevice($0) }
            if step.next != nil { return step }
        }
        return sitting.queue.step(after: sitting.index, covered: covered, current: app.playlistCatalog.current)
    }

    /// An entry as it is now, or nil when the AirPlay device in use with
    /// the app in the background cannot show it.
    private func stateForDevice(_ entry: Item) -> Item? {
        let now = app.playlistCatalog.current(entry)
        guard isOnDevice, !isOnScreen else { return now }
        return now.flatMap { $0.serversCopy == nil ? nil : $0 }
    }

    /// False, with a word in the log, when `entry` cannot start where the
    /// person is (`EntryChange`): a picture with the app in the background,
    /// or one that Picture in Picture cannot show.
    private func mayChange(to entry: Item) -> Bool {
        guard change(to: entry) == .whenInFront else { return true }
        Log.playback("Next or Previous waits until the app is in front")
        show("Next and Previous work once the app is in front.")
        return false
    }

    /// How this sitting goes to `entry` from where the person is now.
    private func change(to entry: Item) -> EntryChange {
        #if os(iOS)
        let place: EntryChange.Place = switch UIApplication.shared.applicationState {
        case .active: .inFront
        case .background: .background
        default: .inactive
        }
        return EntryChange(
            place: place, soundAlone: isAudioOnly && output == .here, inWindow: isInPictureInPicture,
            windowCanShow: isInPictureInPicture && pictureInPictureCanShow(entry),
            onDevice: isOnDevice, deviceCanShow: entry.serversCopy != nil
        )
        #else
        return .countdown
        #endif
    }

    /// Whether this plays with nobody looking at the player: the sound
    /// alone or an AirPlay device in the background, or the picture in the
    /// window.
    private var isAway: Bool {
        #if os(iOS)
        isInPictureInPicture || (((isAudioOnly && output == .here) || isOnDevice) && !isOnScreen)
        #else
        false
        #endif
    }

    /// Whether the stream goes to an AirPlay device, or was started for one
    /// that has not taken the picture yet.
    private var isOnDevice: Bool {
        #if os(tvOS)
        false
        #else
        output != .here && player is AirPlayPlayer
        #endif
    }

    /// Whether it may play where the app is now: not a picture in the
    /// background with no window and no AirPlay device to show it.
    private var mayPlayHere: Bool {
        isAway || output != .here || isOnScreen
    }

    /// False with another app in front or the device locked.
    private var isOnScreen: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState != .background
        #else
        true
        #endif
    }

    private var isInWindow: Bool {
        #if os(iOS)
        isInPictureInPicture
        #else
        false
        #endif
    }

    private func skippedForLog(_ skipped: [Item]) -> String {
        skipped.isEmpty ? "" : ", stepping over \(skipped.count) not available"
    }

    /// Offers the list's next entry that can be played. False when nothing
    /// follows this one: a lone film, a special, the last of the list.
    private func offerNext() -> Bool {
        guard let sitting = currentSitting else { return false }
        let step = nextStep(in: sitting)
        let skipped = step.skipped
        guard let next = step.entry else {
            guard let first = skipped.first else { return false }
            let reason = first.unavailableReason(serverName: app.serverName) ?? "no server holding it is online"
            if sitting.isShow {
                ending = .unavailable(skipped.count == 1
                    ? "The next episode, \(first.shortName), cannot be played now: \(reason)."
                    : "The next \(skipped.count) episodes cannot be played now. No server holding them is online.")
            } else {
                ending = .unavailable(skipped.count == 1
                    ? "The last in \(sitting.listName), \(first.name), cannot be played now: \(reason)."
                    : "The rest of \(sitting.listName), \(skipped.count) more, cannot be played now. No server holding them is online.")
            }
            #if os(iOS)
            BackgroundTime.shared.end()
            #endif
            Log.playback("The \(skipped.count) left in the list have no copy online; nothing to play on with")
            return true
        }
        var note: String?
        if let first = skipped.first, let last = skipped.last {
            if skipped.count == 1 {
                note = "\(first.shortName(in: sitting)) is skipped: \(first.unavailableReason(serverName: app.serverName) ?? "not available")."
            } else if sitting.isShow {
                note = "\(first.shortName) to \(last.shortName) are skipped: no server holding them is online."
            } else {
                note = "\(skipped.count) are skipped: no server holding them is online."
            }
            Log.playback("Skipping \(skipped.count) unavailable in the list")
        }
        Log.playback("Next in the list: entry \((step.next ?? 0) + 1) of \(sitting.queue.entries.count)")
        startCountdown(to: next, note: note)
        return true
    }

    /// `atOnce`: a title was skipped, and the next starts as soon as it may.
    private func startCountdown(to next: Item, note: String?, atOnce: Bool = false) {
        ending = .next(next, note: note, secondsLeft: Self.countdown)
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            var left = Self.countdown
            var saidWaiting = false
            while left > 0 {
                guard !Task.isCancelled, let self, case .next = self.ending else { return }
                switch self.change(to: next) {
                case .countdown where atOnce, .atOnce:
                    left = 0
                case .countdown:
                    try? await Task.sleep(for: .seconds(1))
                    left -= 1
                case .whenInFront:
                    // Offered in front, and left for the background since:
                    // the AirPlay device may have another it can show.
                    if let sitting = self.currentSitting, !atOnce, let other = self.nextStep(in: sitting).entry, other.allIDs != next.allIDs {
                        _ = self.offerNext()
                        return
                    }
                    if !saidWaiting { Log.playback("The next entry waits until the app is in front") }
                    saidWaiting = true
                    #if os(iOS)
                    BackgroundTime.shared.end()
                    #endif
                    try? await Task.sleep(for: .milliseconds(500))
                }
                guard !Task.isCancelled, case .next = self.ending else { return }
                self.ending = .next(next, note: note, secondsLeft: left)
            }
            self?.playNext()
        }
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
    /// `staysUp`: until another takes its place.
    private func show(_ message: String, log: String? = nil, staysUp: Bool = false) {
        Log.playback(log ?? message)
        notice = message
        noticeTask?.cancel()
        guard !staysUp else { return }
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.notice = nil }
        }
    }
}

extension PlaylistEntry {
    /// The copy a server would play it from now; nil when no server holding
    /// it answers, downloaded or not.
    fileprivate var serversCopy: PlaybackModel.Copy? {
        switch self {
        case let .film(entry): entry.nearestCopy.map(PlaybackModel.Copy.film)
        case let .episode(entry, _): entry.nearestCopy.map(PlaybackModel.Copy.episode)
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

        /// The file's container, as the server names it (`mkv`,
        /// `mov,mp4,m4a`).
        var container: String? {
            switch self {
            case let .film(copy): copy.sources.first?.container
            case let .episode(copy): copy.sources.first?.container
            }
        }

        var video: VideoInfo? {
            switch self {
            case let .film(copy): copy.sources.first?.video
            case let .episode(copy): copy.sources.first?.video
            }
        }

        /// The file's pixels are not square.
        var isAnamorphic: Bool { video?.anamorphicAspect != nil }

        /// The file's average bitrate, in bits a second, from its size and
        /// length.
        var bitrate: Int? {
            let (size, runtime): (Int64?, TimeInterval?) = switch self {
            case let .film(copy): (copy.sources.first?.sizeInBytes, copy.runtime)
            case let .episode(copy): (copy.sources.first?.sizeInBytes, copy.runtime)
            }
            return PlayableFile.bitrate(size: size, runtime: runtime)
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
///
/// The device fetches its stream from a server, so for a download it is
/// given a server's copy of the same title, when one is online, and the
/// download plays again once it is handed back.
extension PlaybackModel {
    /// Whether the player shows the AirPlay button: not for a download no
    /// server online holds.
    var offersAirPlay: Bool {
        !(isPlayingLocal || waitsForPlay) || output != .here || onlineCopy != nil
    }

    /// The copy a server would play this from now.
    private var onlineCopy: Copy? {
        (app.playlistCatalog.current(item) ?? item).serversCopy
    }

    /// Containers AVPlayer opens as they are.
    private static let playableContainers: Set<String> = ["mp4", "m4v", "mov"]

    fileprivate static func avPlayerOpens(_ container: String?) -> Bool {
        guard let container else { return false }
        return container.lowercased().split(separator: ",").contains { playableContainers.contains(String($0)) }
    }

    fileprivate static func avPlayerOpens(_ file: URL) -> Bool {
        playableContainers.contains(file.pathExtension.lowercased())
    }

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
        airPlay.onSoundEvent = { Self.airPlayListener?.soundChanged($0) }
        // A device is already chosen: the film goes straight to it.
        // Not when a speaker is chosen that only takes the sound, nor when
        // the picture is in the Picture in Picture window.
        guard airPlay.isRouted || (followsDevice && !isOnScreen), !staysHere, !(player is AirPlayPlayer) else { return }
        if let localFile, firstCopy == nil, !Self.avPlayerOpens(localFile) {
            Log.playback("An AirPlay device is chosen, and no server online holds this download: playing it here")
            return
        }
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
            AirPlay.shared.onSoundEvent = nil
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
        let before = self.copy?.id
        guard let copy = self.copy ?? (isPlayingLocal ? onlineCopy : nil), phase == .playing || phase == .paused, !isChangingCopy,
              let connection = try? await app.store.connection(for: copy.remoteID),
              let url = connection.airPlayStreamURL(itemID: copy.itemID, mediaSourceID: copy.mediaSourceID, isAnamorphic: copy.isAnamorphic)
        else { return }
        let sender = AirPlayPlayer()
        candidate = sender
        output = .connecting(AirPlay.shared.deviceName)
        sender.prepare(url, from: position)
        let sending = await waitUntilSending(sender)
        guard candidate === sender else { return }
        candidate = nil
        guard sending, before == self.copy?.id, phase == .playing || phase == .paused else {
            sender.stop()
            output = .here
            Log.playback("No AirPlay device took the picture; playing on here")
            return
        }

        let wasPaused = isPaused
        player.stop()
        if isPlayingLocal { leaveDownload(for: copy, on: connection) }
        // The device fetches its own stream: the conversion this screen
        // played, if any, is over, and there is no quality to choose.
        if let leaving = conversion {
            conversion = nil
            Task { try? await leaving.connection.stopConverting(playSessionID: leaving.playSessionID) }
        }
        quality = nil
        qualityNote = nil
        // The device shows its own stream, picture and all.
        if isAudioOnly { Log.playback("AirPlay takes the picture too: audio only is left while sending") }
        isAudioOnly = false
        convertedPicture = nil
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

    /// The device plays `copy` in place of the download, whose file stays
    /// for when it is handed back.
    private func leaveDownload(for copy: Copy, on connection: RemoteConnection) {
        let leaving = session
        let reached = position
        let session = makeSession(for: copy, on: connection, playSessionID: UUID().uuidString, isConverted: false)
        self.session = session
        Task {
            await leaving?.stopped(at: reached)
            await session?.started(at: reached)
        }
        isPlayingLocal = false
        streamSubtitles = []
        self.copy = copy
        streamAddress = connection.address
        serverName = app.serverName(copy.remoteID)
        logName = app.logName(copy.remoteID)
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
        prepare(sender)
        sender.onSendingChange = { [weak self, weak sender] sending in
            guard let self, let sender, self.player === sender else { return }
            if sending {
                self.output = .airPlay(AirPlay.shared.deviceName)
                return
            }
            // Noted now: the app may be suspended before it hands back.
            let isUnseen = !self.isOnScreen
            // A moment without a device can be AVPlayer changing streams.
            self.airPlayTask?.cancel()
            self.airPlayTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.player === sender, !sender.isSendingToDevice else { return }
                Log.playback("The AirPlay device was let go of")
                await self.handBack(unseen: isUnseen)
            }
        }
    }

    /// Carries on here, on the everyday engine, from the position reached.
    /// Paused when nobody would see it: `unseen`, a device let go of with
    /// the app in the background, or still there now.
    fileprivate func handBack(unseen: Bool = false) async {
        guard let sender = player as? AirPlayPlayer, let local = Engine.makePlayer() else { return }
        let wasPaused = isPaused
        player.stop()
        #if os(iOS)
        pictureInPicture?.release()
        #endif
        player = local
        prepare(local)
        output = .here
        listen(to: local)
        if let localFile, isPlayingLocal || !sender.isForPictureInPicture {
            Log.playback("Playing here again from the download at \(position.formattedAsTime)")
            if isPlayingLocal {
                phase = .loading
                lastMovement = .now
                local.play(localFile, from: position, subtitles: streamSubtitles)
            } else {
                // The device played a server's copy of it.
                let reached = position
                if let leaving = session { Task { [hasStarted] in await leaving.stopped(at: reached, savesPlace: hasStarted) } }
                session = nil
                startLocal(localFile)
            }
            if wasPaused || staysPaused(unseen: unseen) { local.pause(); phase = .paused } else { followQuality() }
            return
        }
        // While waiting for a server, the next copy starts on this player.
        guard let copy else { return }
        await stopConverting()
        let playSessionID = session?.playSessionID ?? UUID().uuidString
        guard let connection = try? await app.store.connection(for: copy.remoteID),
              let stream = await stream(of: copy, from: connection, playSessionID: playSessionID)
        else {
            await copyFailed(.connectionLost, at: position)
            return
        }
        let url = stream.url
        if stream.isConverted { conversion = (connection, playSessionID) }
        isAudioOnly = stream.level == .audioOnly
        streamSubtitles = stream.subtitles
        Log.playback("Playing here again from \(logName) at \(position.formattedAsTime)")
        streamAddress = connection.address
        phase = .loading
        lastMovement = .now
        local.play(url, from: position, subtitles: stream.subtitles, shape: stream.shape)
        if wasPaused || staysPaused(unseen: unseen) {
            local.pause()
            phase = .paused
        } else {
            // Another size may have been picked meanwhile.
            followQuality()
        }
    }

    /// Whether playback handed back to this device waits for the person:
    /// a picture that came back with the app in the background. The sound
    /// alone plays on there.
    private func staysPaused(unseen: Bool) -> Bool {
        guard !mayPlayHere || (unseen && !isAudioOnly) else { return false }
        Log.playback("In the background: paused here")
        return true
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

// MARK: Picture in Picture

#if os(iOS)
import UIKit

/// mpv and VLC cannot be in the system's Picture in Picture window. When
/// it opens (the player's button, or the app going to the background
/// while something plays), the stream is readied on an AVPlayer
/// (`AirPlayPlayer` made `forPictureInPicture`) while the everyday engine
/// plays on; once it has opened, playback is handed over at the position
/// reached and its frames go to the window. When the window closes, the
/// everyday engine takes over again from where it got to, once the app
/// is in front. AVPlayer plays the file as it is when it can (MP4 and
/// QuickTime), else the server's conversion at the quality in use, else
/// its conversion for TVs; a download only when it is an MP4.
extension PlaybackModel {
    /// How long the AVPlayer has to open the stream.
    private static let pictureInPicturePatience: Duration = .seconds(20)

    /// Whether the player's button can open the window now.
    var canEnterPictureInPicture: Bool {
        guard pictureInPicture != nil, output == .here, !isInPictureInPicture, !isAudioOnly else { return false }
        switch phase {
        case .playing, .paused: return true
        default: return false
        }
    }

    /// The player's button.
    func enterPictureInPicture() {
        guard canEnterPictureInPicture else { return }
        Log.playback("Picture in Picture asked for")
        openedByButton = true
        pictureInPicture?.start()
    }

    /// Whether the window can go on to `entry`: from a server, which
    /// converts what AVPlayer does not open, or from a download AVPlayer
    /// opens.
    fileprivate func pictureInPictureCanShow(_ entry: Item) -> Bool {
        entry.serversCopy != nil
            || app.downloads.source(for: entry.allIDs, picking: app.sessionQuality.level, canStream: false).download
            .map { Self.avPlayerOpens(app.downloads.file(of: $0)) } == true
    }

    /// Once the entry gone on to plays, or waits for a server, the app
    /// needs no time of its own in the background.
    fileprivate func settledInBackground() {
        switch phase {
        case .playing, .paused: BackgroundTime.shared.end()
        // A playlist waits a moment only, and then goes on.
        case .waiting: if !isInPlaylist || !isAway { BackgroundTime.shared.end() }
        // `fail` and the end of an entry see to theirs.
        case .loading, .failed, .ended: break
        }
    }

    /// The window, still open, for the list's next entry to go on in. Only
    /// once this one has finished (`finish(goingOn:)`).
    func passOnPictureInPicture() -> OpenWindow? {
        guard isInPictureInPicture, let window = pictureInPicture else { return nil }
        pictureInPicture = nil
        return OpenWindow(window: window, openedByButton: openedByButton)
    }

    /// The Picture in Picture window as one entry leaves it to the next.
    struct OpenWindow {
        fileprivate let window: PictureInPicture
        fileprivate let openedByButton: Bool
    }

    /// Goes on in the window the entry before was in. Before `begin()`,
    /// with a player made for the window.
    func adopt(_ open: OpenWindow) {
        guard let sender = player as? AirPlayPlayer, sender.isForPictureInPicture else { return }
        openedByButton = open.openedByButton
        isInPictureInPicture = true
        pictureInPicture = open.window
        connect(open.window)
        open.window.show(sender)
        Log.playback("Engine: AVPlayer, for Picture in Picture; the window stays open")
    }

    /// The sound alone has no window, nor has a picture on an AirPlay
    /// device: the system opened an armed one as the app went even with
    /// automatic opening turned off. It comes back with the picture.
    fileprivate func windowNeedChanged() {
        if isAudioOnly || isOnDevice {
            guard !isInPictureInPicture, let window = pictureInPicture else { return }
            window.invalidate()
            pictureInPicture = nil
        } else if !tasks.isEmpty {
            setUpPictureInPicture()
        }
    }

    fileprivate func setUpPictureInPicture() {
        guard PictureInPicture.isSupported, pictureInPicture == nil, !isAudioOnly, !isOnDevice else { return }
        let window = PictureInPicture()
        connect(window)
        pictureInPicture = window
        pictureInPictureStateChanged()
    }

    /// What the window asks and says goes to this playback.
    private func connect(_ window: PictureInPicture) {
        window.isPaused = { [weak self] in self?.isPaused ?? true }
        window.position = { [weak self] in self?.position ?? .zero }
        window.duration = { [weak self] in self?.duration }
        window.setPlaying = { [weak self] playing in playing ? self?.play() : self?.pause() }
        window.skip = { [weak self] amount in self?.skip(by: amount) }
        window.willStart = { [weak self] in self?.pictureInPictureWillStart() }
        window.didStop = { [weak self] restored in self?.pictureInPictureDidStop(restored: restored) }
        window.failedToStart = { [weak self] reason in
            guard let self else { return }
            Log.playback("Picture in Picture did not open (\(reason))")
            self.openedByButton = false
            self.isInPictureInPicture = false
            self.pictureInPictureTask?.cancel()
        }
    }

    /// Arms the window while something plays here, and tells it the state.
    fileprivate func pictureInPictureStateChanged() {
        guard let pictureInPicture else { return }
        // The sound alone plays on in the background by itself.
        pictureInPicture.startsAutomatically = output == .here && !isAudioOnly && (phase == .playing || isInPictureInPicture)
        pictureInPicture.playbackChanged()
    }

    private func pictureInPictureWillStart() {
        isInPictureInPicture = true
        handsBackWhenActive = false
        Log.playback("Picture in Picture opening")
        if let sender = player as? AirPlayPlayer, sender.isForPictureInPicture {
            // Still on AVPlayer from the last time: its frames go there again.
            pictureInPicture?.show(sender)
            return
        }
        guard !(player is AirPlayPlayer) else {
            // Sending to an AirPlay device: nothing to show here.
            pictureInPicture?.stop()
            return
        }
        pictureInPictureTask?.cancel()
        pictureInPictureTask = Task { [weak self] in await self?.handOverToPictureInPicture() }
    }

    /// Readies the stream on AVPlayer while this engine plays on, then hands
    /// over at the position reached.
    private func handOverToPictureInPicture() async {
        typealias Choice = (url: URL, conversion: (connection: RemoteConnection, playSessionID: String)?)
        let sender = AirPlayPlayer(forPictureInPicture: true)
        prepare(sender)
        let readiedCopy = copy
        var primary: Choice?
        // Should AVPlayer not open the file after all: the server's
        // conversion for TVs.
        var fallback: Choice?
        if isPlayingLocal, let localFile {
            if Self.avPlayerOpens(localFile) { primary = (localFile, nil) }
        } else if let copy, let connection = try? await app.store.connection(for: copy.remoteID) {
            let playSessionID = UUID().uuidString
            if let stream = await pictureInPictureStream(of: copy, from: connection, playSessionID: playSessionID) {
                primary = (stream.url, stream.isConverted ? (connection, playSessionID) : nil)
            }
            if primary?.conversion == nil {
                let other = UUID().uuidString
                fallback = connection.airPlayStreamURL(itemID: copy.itemID, mediaSourceID: copy.mediaSourceID, isAnamorphic: copy.isAnamorphic, playSessionID: other)
                    .map { ($0, (connection, other)) }
            }
        }
        guard var used = primary ?? fallback else {
            leavePictureInPicture(because: "This can't be shown in Picture in Picture.", log: "nothing AVPlayer can open")
            return
        }
        var opened = await open(sender, used.url)
        if !opened, primary != nil, let fallback, !Task.isCancelled, isInPictureInPicture {
            Log.playback("Picture in Picture: AVPlayer could not open the file; trying the server's conversion")
            used = fallback
            opened = await open(sender, fallback.url)
        }
        guard opened, !Task.isCancelled, isInPictureInPicture, copy?.id == readiedCopy?.id, !isChangingCopy else {
            sender.stop()
            if let leaving = used.conversion {
                Task { try? await leaving.connection.stopConverting(playSessionID: leaving.playSessionID) }
            }
            if isInPictureInPicture, !Task.isCancelled {
                leavePictureInPicture(because: "This can't be shown in Picture in Picture.", log: "AVPlayer could not open the stream")
            }
            return
        }
        let newConversion = used.conversion

        let wasPaused = isPaused
        let reached = player.position > .zero ? player.position : position
        player.stop()
        if let leaving = conversion {
            conversion = nil
            Task { try? await leaving.connection.stopConverting(playSessionID: leaving.playSessionID) }
        }
        conversion = newConversion
        Log.playback("Engine: AVPlayer, for Picture in Picture")
        player = sender
        listen(to: sender)
        await sender.seek(to: reached)
        position = reached
        if !wasPaused { sender.resume() }
        lastMovement = .now
        pictureInPicture?.show(sender)
        pictureInPictureStateChanged()
        Log.playback("Picture in Picture from \(logName) at \(reached.formattedAsTime)")
    }

    /// Loads `url` on `sender` without playing it, and waits until it has
    /// opened or failed.
    private func open(_ sender: AirPlayPlayer, _ url: URL) async -> Bool {
        sender.prepare(url, from: player.position > .zero ? player.position : position)
        let deadline = ContinuousClock.now + Self.pictureInPicturePatience
        while sender.isOpening, ContinuousClock.now < deadline, !Task.isCancelled, isInPictureInPicture {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return sender.isLoaded
    }

    private func leavePictureInPicture(because message: String, log: String) {
        Log.playback("Picture in Picture: \(log)")
        pictureInPicture?.stop()
        show(message, log: nil)
    }

    /// The stream AVPlayer is given for the window.
    private func pictureInPictureStream(of copy: Copy, from connection: RemoteConnection, playSessionID: String) async -> Stream? {
        var wanted = app.sessionQuality.level ?? quality ?? PlaybackSettings.quality(for: connection.address.network)
        // The window is there for a picture: the smallest one.
        if wanted == .audioOnly { wanted = .kbps720 }
        let level = wanted.resolved(width: copy.video?.width, height: copy.video?.height, bitrate: copy.bitrate)
        if level.conversion == nil, Self.avPlayerOpens(copy.container), !convertedForWindow.contains(copy.id) {
            return connection.directStreamURL(itemID: copy.itemID, mediaSourceID: copy.mediaSourceID)
                .map { Stream(url: $0, isConverted: false, level: .original) }
        }
        // The file as it is is not something AVPlayer opens: the best
        // conversion that is lighter than it.
        let converted = level.conversion != nil ? level : StreamLevel.mbps20
        guard let conversion = converted.conversion else { return nil }
        let tracks = await convertedTracks(of: copy, from: connection)
        return connection.hlsStreamURL(
            itemID: copy.itemID, mediaSourceID: copy.mediaSourceID, conversion: conversion, playSessionID: playSessionID,
            audioStreamIndex: tracks.audio, subtitleStreamIndex: tracks.subtitle
        ).map { Stream(url: $0, isConverted: true, level: converted) }
    }

    /// Closes the window and plays here again, as its own button for the
    /// full player does.
    func leavePictureInPicture() {
        guard isInPictureInPicture else { return }
        bringingBack = true
        pictureInPicture?.stop()
    }

    private func pictureInPictureDidStop(restored: Bool) {
        let restored = restored || bringingBack
        bringingBack = false
        openedByButton = false
        isInPictureInPicture = false
        pictureInPictureTask?.cancel()
        pictureInPictureTask = nil
        Log.playback(restored ? "Picture in Picture closed for the full player" : "Picture in Picture closed")
        // Closed with its button: playback pauses, as in other apps.
        if !restored { pause() }
        if isAudioOnly { windowNeedChanged() }
        guard let sender = player as? AirPlayPlayer, sender.isForPictureInPicture else {
            pictureInPictureStateChanged()
            return
        }
        if UIApplication.shared.applicationState == .active {
            Task { await handBack() }
        } else {
            handsBackWhenActive = true
        }
        pictureInPictureStateChanged()
    }

    /// The app is in front again.
    func becameActive() {
        // A download that played its sound alone in the background, after
        // an entry that was sound alone: here is its picture, unless audio
        // only is on.
        if isAudioOnly, isPlayingLocal, !isSoundAloneVersion, !leavesPictureOut { isAudioOnly = false }
        // So does a stream, when a size with a picture is picked.
        if isAudioOnly, !isPlayingLocal, let level = app.sessionQuality.level, !level.isAudioOnly { followQuality() }
        if isInPictureInPicture, !openedByButton {
            Log.playback("Back in the app: Picture in Picture closes")
            leavePictureInPicture()
            return
        }
        guard handsBackWhenActive, !isInPictureInPicture else { return }
        handsBackWhenActive = false
        Task { await handBack() }
    }

    /// The app went to the background. Without the window, playback
    /// pauses; the system opens the window, when it does, as the app goes.
    /// The sound alone plays on (the `audio` background mode), with the
    /// lock screen's and the headphones' controls, and so does a film on
    /// an AirPlay device, which fetches its own stream.
    func enteredBackground() {
        app.keepOpenPlayback(self)
        if isAudioOnly, output == .here {
            Log.playback("In the background with audio only: playing on")
            return
        }
        if case .airPlay = output {
            Log.playback("In the background, sending to an AirPlay device: playing on")
            return
        }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            // A device chosen just before: whether it takes the picture
            // shows in a few seconds.
            while case .connecting = self?.output { try? await Task.sleep(for: .milliseconds(250)) }
            guard let self, !self.mayPlayHere else { return }
            if self.phase == .playing || self.phase == .loading {
                Log.playback("In the background without Picture in Picture: pausing")
                self.pause()
            }
        }
    }
}
#else
extension PlaybackModel {
    fileprivate func pictureInPictureStateChanged() {}
    fileprivate func settledInBackground() {}
    fileprivate func windowNeedChanged() {}
}
#endif
