// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if !os(tvOS)
import CatalogCache
import Downloads
import Foundation
import HealthChecks
import Merging
import Observation
import PlayerKit
import Remotes
import WatchHistory
#if os(iOS)
import UIKit
#endif

/// Films and episodes downloaded to this device, for the screens.
///
/// The work is the core's (`DownloadManager`, `DownloadStore`); this keeps
/// the list for the screens and tells the library which titles are
/// downloaded, so they stay playable with every server offline. Not on
/// the Apple TV, which may only keep files in its caches.
@MainActor @Observable
final class DownloadsModel {
    /// The background session's identifier, which the system hands back
    /// when it wakes the app for it.
    nonisolated static let sessionIdentifier = "com.penard.potluckplayer.downloads"

    @ObservationIgnored let manager: DownloadManager
    @ObservationIgnored private let kept: KeptPlaylists
    /// The manager taking up what was under way before the launch: nothing
    /// is queued by itself until it has.
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private let library: MergedLibrary
    @ObservationIgnored private let remotes: RemoteStore
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    /// The one the app made, for the system's call when it wakes the app
    /// for the background session.
    private static weak var current: DownloadsModel?
    private static var pendingCompletion: (@Sendable () -> Void)?

    /// The system woke the app because downloads ended in the background:
    /// `handler` is called once the session has said everything.
    static func handleBackgroundEvents(_ handler: @escaping @Sendable () -> Void) {
        if let current {
            current.manager.setBackgroundCompletionHandler(handler)
        } else {
            pendingCompletion = handler
        }
    }

    /// Every download, oldest first.
    private(set) var all: [Download] = []
    /// Whether `all` is what is on the device, and not still to be read.
    private(set) var hasLoaded = false
    /// The playlists this device keeps downloaded, and at what size. Never
    /// synced: downloads are each device's own.
    private(set) var keptPlaylists: [PlaylistID: KeptPlaylist] = [:]
    /// The bytes downloads take on the device.
    private(set) var bytesUsed: Int64 = 0
    /// How fast each download under way comes in, by its ID: asked of the
    /// manager each second while anything downloads. Never saved.
    private(set) var speeds: [UUID: DownloadSpeed] = [:]

    #if os(iOS)
    /// iOS 26's continued processing, when the system has it.
    @ObservationIgnored private var continued: AnyObject?
    #endif

    init(dataDirectory: URL, library: MergedLibrary, store: RemoteStore, health: HealthMonitor) {
        self.library = library
        remotes = store
        #if os(iOS)
        // Carries on while the app is in the background or suspended, and
        // the system wakes the app when it ends.
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        // Every remaining segment is handed over when the app leaves the
        // front; one at a time, in order, is what keeps Jellyfin converting
        // in one go (it starts again at a segment asked for ahead of it, and
        // with two at a time a request could hang as it did).
        configuration.httpMaximumConnectionsPerHost = 1
        // A slow server may take a while over a 30-second segment; a
        // request that times out in the background is tried again only at
        // the system's discretion.
        configuration.timeoutIntervalForRequest = 180
        // Launched by the system for the session, the app is in the
        // background from the start.
        let queuesAhead = UIApplication.shared.applicationState == .background
        #else
        // A Mac app keeps running in the background, so an ordinary session
        // does. (The system's background downloader also refuses an app
        // that is not sandboxed, as a debug build is.) A download stopped
        // by quitting starts again at the next launch.
        let configuration = URLSessionConfiguration.default
        let queuesAhead = false
        #endif
        // Nothing of a download is kept in a shared cache.
        configuration.urlCache = nil
        kept = KeptPlaylists(dataDirectory: dataDirectory)
        manager = DownloadManager(
            store: DownloadStore(dataDirectory: dataDirectory),
            sources: LibrarySources(library: library, store: store, health: health),
            configuration: configuration,
            queuesAhead: queuesAhead,
            chooseSound: { streams, sound in Self.chooseSound(in: streams, sound) },
            log: { Log.app($0) }
        )
        Self.current = self
        if let handler = Self.pendingCompletion {
            manager.setBackgroundCompletionHandler(handler)
            Self.pendingCompletion = nil
        }
        #if os(iOS)
        if #available(iOS 26.0, *) {
            let manager = manager
            continued = ContinuedDownloads { ids in
                Task { await manager.pause(ids) }
            }
        }
        #endif
    }

    #if os(iOS)
    /// The app came to the front or left it. Leaving it (already when
    /// inactive: a transfer asked for in the background is left to the
    /// system's discretion), every remaining segment is handed to the
    /// background session, so it carries on with the display off without
    /// waking the app for each few.
    func sceneBecame(active: Bool) {
        let manager = manager
        guard !active else {
            Task { await manager.setQueuesAhead(false) }
            return
        }
        // Time to hand them over even if the app is suspended meanwhile.
        let identifier = UIApplication.shared.beginBackgroundTask(withName: "Queue downloads")
        Task { @MainActor in
            await manager.setQueuesAhead(true)
            if identifier != .invalid { UIApplication.shared.endBackgroundTask(identifier) }
        }
    }

    /// Asks the system to let downloads carry on in the background with
    /// its progress on screen (iOS 26), once what was asked for is listed.
    private func continueInBackground() {
        guard #available(iOS 26.0, *), let continued = continued as? ContinuedDownloads else { return }
        Task { @MainActor in
            continued.request(await manager.store.all)
        }
    }

    private func updateContinued() {
        guard #available(iOS 26.0, *), let continued = continued as? ContinuedDownloads else { return }
        continued.update(all)
    }
    #else
    private func continueInBackground() {}
    private func updateContinued() {}
    #endif

    func start() {
        guard tasks.isEmpty else { return }
        let starting = Task { [manager] in await manager.start() }
        self.starting = starting
        tasks = [
            Task { [self] in
                for await playlists in await kept.updates() { keptPlaylists = playlists }
            },
            Task { [self] in
                for await downloads in await manager.store.updates() {
                    let finishedChanged = Set(downloads.filter(\.isDone).map(\.id)) != Set(all.filter(\.isDone).map(\.id))
                    all = downloads
                    hasLoaded = true
                    updateContinued()
                    if finishedChanged || bytesUsed == 0 { await refreshSpace() }
                    await library.setDownloaded(Set(downloads.filter(\.isDone).flatMap(\.historyIDs)))
                }
            },
            Task { [self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    updateContinued()
                    if all.contains(where: { $0.state == .downloading }) {
                        speeds = await manager.speeds()
                    } else if !speeds.isEmpty {
                        speeds = [:]
                    }
                }
            },
            Task { [self] in
                await starting.value
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    if all.contains(where: { $0.state == .downloading }) { await refreshSpace() }
                }
            },
        ]
    }

    private func refreshSpace() async {
        bytesUsed = await manager.store.bytesUsed
    }

    // MARK: Looking up

    /// Every version of a film or episode, a file of several episodes that
    /// holds it included: the best first.
    func versions(for ids: [MovieID]) -> [Download] {
        all.filter { $0.covers(ids) }.versionsInOrder(languages: Self.languages)
    }

    func versions(for entry: LibraryEntry) -> [Download] {
        versions(for: entry.movie.allIDs)
    }

    func versions(for episode: EpisodeEntry) -> [Download] {
        versions(for: episode.episode.allIDs)
    }

    /// The person's languages, which settle a tie between versions.
    private static var languages: [String] { PlaybackSettings.trackPreferences.languages }

    /// The downloads of a show's episodes.
    func downloads(of show: ShowEntry) -> [Download] {
        let ids = Set(show.episodes.flatMap(\.episode.allIDs))
        return all.filter { $0.historyIDs.contains(where: ids.contains) }
    }

    /// Where the downloads of a season, or of any set of episodes, stand.
    func state(of episodes: [EpisodeEntry]) -> EpisodeDownloadState {
        EpisodeDownloadState(of: episodes, in: all)
    }

    /// Where the downloads of a collection's films stand.
    func state(of films: [LibraryEntry]) -> EpisodeDownloadState {
        EpisodeDownloadState(of: films, in: all)
    }

    /// The space left on the device, when the system says.
    var availableBytes: Int64? { manager.store.availableBytes }

    /// The version the person asked to play from its row, while its playback
    /// starts (`AppModel.play(_:)`). It is for that playback only: nothing
    /// is remembered, and Play goes back to the rule the next time.
    @ObservationIgnored var asked: UUID?

    /// What a playback of a film or episode takes: the version asked for by
    /// name, else what the core's rule says for the size picked
    /// (`source(picking:canStream:)`). A playback keeps the version it
    /// started with, so that its file, its subtitles and whether it is sound
    /// alone are always the same version's.
    func source(for ids: [MovieID], picking pick: StreamLevel?, canStream: Bool, besides failed: Set<UUID> = []) -> PlaybackSource {
        let here = here(ids, besides: failed)
        if let named = here.first(where: { $0.id == asked }) { return .download(named) }
        return here.source(picking: pick, canStream: canStream, languages: Self.languages)
    }

    /// Whether a finished version of it has a picture.
    func hasPicture(for ids: [MovieID], besides failed: Set<UUID> = []) -> Bool {
        here(ids, besides: failed).contains { $0.effectiveQuality != .audio }
    }

    /// The finished versions whose file is there.
    private func here(_ ids: [MovieID], besides failed: Set<UUID>) -> [Download] {
        all.filter {
            $0.isDone && $0.covers(ids) && !failed.contains($0.id) && FileManager.default.fileExists(atPath: file(of: $0).path)
        }
    }

    /// At how many of these titles, each by every ID it is known by, a size
    /// plays from the device: "Play At" says so. Audio only takes the sound
    /// of any version, and automatic (nil) any version.
    func counts(of titles: [[MovieID]]) -> [StreamLevel?: Int] {
        var counts: [StreamLevel?: Int] = [:]
        let finished = all.filter(\.isDone)
        guard !finished.isEmpty else { return counts }
        for ids in titles {
            let versions = finished.filter { $0.covers(ids) }
            guard !versions.isEmpty else { continue }
            for level in StreamLevel.allCases where level.isAudioOnly || versions.contains(where: { $0.isAt(level) }) {
                counts[level, default: 0] += 1
            }
            counts[.none, default: 0] += 1
        }
        return counts
    }

    /// Where a finished download's file is.
    func file(of download: Download) -> URL {
        manager.store.fileURL(of: download)
    }

    /// The subtitles kept beside a finished download's file, with where
    /// each one is.
    func subtitles(of download: Download) -> [(url: URL, file: SubtitleFile)] {
        manager.store.subtitleFiles(of: download)
    }

    var isEmpty: Bool { all.isEmpty }

    /// How fast a download comes in, while it downloads.
    func speed(of download: Download) -> DownloadSpeed? {
        download.state == .downloading ? speeds[download.id] : nil
    }

    /// Bytes a second across every download under way; nil when none is
    /// measured yet.
    var totalSpeed: Double? {
        DownloadSpeed.total(all.compactMap { speed(of: $0) })
    }

    /// True when every download under way has stalled.
    var isStalled: Bool {
        let speeds = all.compactMap { speed(of: $0) }
        return !speeds.isEmpty && speeds.allSatisfy(\.isStalled)
    }

    // MARK: Sound

    /// The languages a copy has sound in, as tags in the file's order, by
    /// copy: fetched when a title's page opens (`loadSoundLanguages`), so
    /// that its download menus can offer them. A copy with sound in one
    /// language or none has an empty list.
    private(set) var soundLanguages: [CopyID: [String]] = [:]

    /// Asks the copy's server which sound tracks it has, once per copy.
    func loadSoundLanguages(of copy: DownloadCopy?) async {
        guard let copy, soundLanguages[copy.id] == nil,
              let connection = try? await remotes.connection(for: copy.id.remoteID),
              let streams = try? await connection.sourceStreams(
                  itemID: copy.id.itemID, mediaSourceID: copy.mediaSourceID, timeout: .seconds(8)
              )
        else { return }
        soundLanguages[copy.id] = Self.languagesWithSound(in: streams)
    }

    /// The languages to offer: each sound track's, once, when there are
    /// two or more.
    nonisolated static func languagesWithSound(in streams: [SourceStream]) -> [String] {
        let tags = TrackLanguage.tags(streams.filter { $0.kind == .audio }.compactMap(\.language))
        return tags.count > 1 ? tags : []
    }

    /// The sound stream a converted download keeps: in the language asked
    /// for, else as the player would choose it from the person's languages.
    nonisolated static func chooseSound(in streams: [SourceStream], _ sound: DownloadSound) -> Int? {
        let audio = streams.filter { $0.kind == .audio }.map { stream in
            PlayerTrack(
                id: stream.index, title: stream.title, languageCode: stream.language, isForced: false,
                isDefault: stream.isDefault, isSelected: false, fallbackName: ""
            )
        }
        var preferences = PlaybackSettings.trackPreferences
        if case let .language(tag) = sound { preferences.languages = TrackLanguage.tags([tag] + preferences.languages) }
        return preferences.choose(audio: audio, subtitles: []).audio
    }

    // MARK: Changing

    func download(_ entry: LibraryEntry, at quality: DownloadQuality = .standard, sound: DownloadSound = .myLanguages) {
        let copy = entry.nearestCopy ?? entry.movie.copies.first
        Log.app("Download asked for \(Log.labels.film(entry.id)) at \(quality.rawValue)")
        add(
            Download(
                item: .film(entry.id).joining(all, ids: entry.movie.allIDs), title: entry.movie.title, quality: quality,
                sound: sound, runtime: copy?.runtime ?? entry.movie.runtime
            ),
            from: copy.map(DownloadCopy.init)
        )
    }

    func download(
        _ episode: EpisodeEntry, of show: ShowEntry, at quality: DownloadQuality = .standard, sound: DownloadSound = .myLanguages
    ) {
        let copy = episode.nearestCopy ?? episode.episode.copies.first
        Log.app("Download asked for \(Log.labels.episode(episode.episode.number, of: show.id)) at \(quality.rawValue)")
        add(
            Download(
                item: .episode(episode.id, show: show.id).joining(all, ids: episode.episode.allIDs), title: show.show.title,
                detail: episode.episode.label, quality: quality, sound: sound, runtime: copy?.runtime ?? episode.episode.runtime
            ),
            from: copy.map(DownloadCopy.init)
        )
    }

    /// Queues one download. What `copy` would give is noted first: the size
    /// it comes out as, so that the same file is not asked for twice, and
    /// the other episodes a file of several brings.
    private func add(_ download: Download, from copy: DownloadCopy?) {
        var download = download
        if let copy { download.expect(copy) }
        Task { [download] in
            await manager.download([download])
            continueInBackground()
        }
    }

    /// Queues every download of a season, a show or a collection, in order.
    func queue(_ batch: any DownloadBatch) {
        guard !batch.isEmpty else { return }
        let what = (batch as? EpisodeBatch).map { "episodes of \(Log.labels.show($0.show))" } ?? "films of a collection"
        Log.app("Downloads asked for \(batch.count) \(what) at \(batch.quality.rawValue)")
        Task {
            await manager.download(batch.downloads, scope: batch.scope)
            continueInBackground()
        }
    }

    /// Removes several downloads at once: a season's, a show's or a
    /// collection's.
    func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        Task {
            await manager.remove(ids)
            await refreshSpace()
        }
    }

    func pause(_ download: Download) {
        Task { await manager.pause(download.id) }
    }

    func resume(_ download: Download) {
        Task {
            await manager.resume(download.id)
            continueInBackground()
        }
    }

    func remove(_ download: Download) {
        Task { await manager.remove(download.id) }
    }

    /// Whether anything could be paused: queued, downloading or waiting.
    var canPauseAll: Bool { all.contains { $0.state.isActive } }

    /// Whether the person paused anything.
    var canResumeAll: Bool { all.contains { $0.state == .paused } }

    /// Pauses everything that has not ended, keeping what each has.
    func pauseAll() {
        Log.app("Pause all downloads asked for")
        Task { await manager.pauseAll() }
    }

    /// Resumes everything the person paused, in its old order.
    func resumeAll() {
        Log.app("Resume all downloads asked for")
        Task {
            await manager.resumeAll()
            continueInBackground()
        }
    }

    /// Pauses several downloads: a show's.
    func pause(_ ids: Set<UUID>) {
        Task { await manager.pause(ids) }
    }

    /// Resumes several paused downloads: a show's, in the list's order.
    func resume(_ ids: Set<UUID>) {
        let ordered = all.filter { ids.contains($0.id) && $0.state == .paused }.map(\.id)
        Task {
            for id in ordered { await manager.resume(id) }
            continueInBackground()
        }
    }

    /// Removes every download, and stops keeping playlists downloaded.
    func removeAll() {
        Task {
            await kept.stopAll()
            await manager.removeAll()
            await refreshSpace()
        }
    }
}

// MARK: Playlists

extension DownloadsModel {
    /// Keeps a playlist downloaded at this size, on this device: what it
    /// holds is queued now, and what is added to it later when it comes.
    /// `scope` says whether what it holds now at another size comes too.
    func keep(
        _ playlist: PlaylistID, at qualities: [DownloadQuality], also: Bool, sound: DownloadSound, scope: DownloadScope,
        from playlists: PlaylistsSnapshot, in catalog: PlaylistCatalog
    ) async {
        Log.app("A playlist is kept downloaded at \(also ? "one more size: " : "")\(qualities.map(\.rawValue).joined(separator: " and "))")
        if also, let quality = qualities.first {
            await kept.keepAlso(playlist, at: quality, sound: sound, scope: scope)
        } else {
            await kept.keep(playlist, at: qualities, sound: sound, scope: scope)
        }
        await pickUp(from: playlists, in: catalog)
        continueInBackground()
    }

    /// Stops keeping a playlist downloaded; its downloads stay.
    func stopKeeping(_ playlist: PlaylistID) {
        Log.app("A playlist is no longer kept downloaded")
        Task { await kept.stop(playlist) }
    }

    /// Removes a playlist's downloads, and stops keeping it downloaded.
    func remove(_ ids: Set<UUID>, of playlist: PlaylistID) {
        Task {
            await kept.stop(playlist)
            remove(ids)
        }
    }

    /// Queues what was added to the playlists kept downloaded, here or on
    /// another device.
    func pickUp(from playlists: PlaylistsSnapshot, in catalog: PlaylistCatalog) async {
        await starting?.value
        let manager = manager
        await kept.pickUp(
            from: playlists, in: catalog,
            existing: { await manager.store.all },
            detail: { $0.episode.label },
            queue: { batch in
                Log.app("Downloads queued for a kept playlist: \(batch.count) at \(batch.quality.rawValue)")
                await manager.download(batch.downloads, scope: batch.scope)
            }
        )
    }
}

/// `POTLUCK_DOWNLOAD_PLAYLIST`: what to ask about downloading, once the
/// playlist's page is open.
struct LaunchPlaylistDownload: Equatable {
    let playlist: PlaylistID
    /// One or two.
    let qualities: [DownloadQuality]
}

/// `POTLUCK_DOWNLOAD_SEASON`: what to ask about downloading, once the
/// show's page is open.
struct LaunchEpisodeDownload: Equatable {
    let show: ShowID
    let selection: EpisodeSelection
    let quality: DownloadQuality
}

extension AppModel {
    /// Plays this very version, from its file, whichever Play would take.
    /// Nothing is remembered: Play takes the best one again the next time.
    ///
    /// `isNamed` is false for a Play that names the title and not a version,
    /// and is given the one that plays first: with the title in the corner
    /// already, whichever version of it plays there comes back full.
    func play(_ version: Download, isNamed: Bool = true, fromBeginning: Bool = false) {
        guard version.isDone, playback == nil || isPlayerMini, let entry = entry(of: version) else { return }
        var place: TimeInterval? = fromBeginning ? 0 : nil
        // In the corner: this very version comes back full, below. Another
        // one of the same title makes way for it, as any other title does,
        // and is taken up where that one had got to.
        if isNamed, let playback, !playback.isOf(version) {
            if !fromBeginning, playback.isStillAt(entry) { place = playback.position.inSeconds }
            guard makeWay() else { return }
        }
        // Read as the playback is made, before this returns.
        if isNamed { downloads.asked = version.id }
        defer { downloads.asked = nil }
        switch entry {
        case let .film(film): play(film, fromBeginning: fromBeginning, startAt: place)
        case let .episode(episode, show): play(episode, of: show, fromBeginning: fromBeginning, startAt: place)
        }
    }

    /// What Play takes of a title now, at the size picked.
    func source(for ids: [MovieID]) -> PlaybackSource {
        let entry = playlistCatalog.entry(for: ids)
        return downloads.source(for: ids, picking: sessionQuality.level, canStream: entry?.answers() == true)
    }

    /// The downloaded version Play takes, or, when it streams, would take
    /// with no server there: nil when nothing is finished.
    func versionToPlay(for ids: [MovieID]) -> Download? {
        downloads.source(for: ids, picking: sessionQuality.level, canStream: false).download
    }

    /// What a finished download plays: its title in the library, else one
    /// made from the download. Nil while the library loads, when it is not
    /// known yet whether the title is in it.
    private func entry(of version: Download) -> PlaylistEntry? {
        switch version.item {
        case let .film(id):
            if let film = entries.first(where: { $0.movie.allIDs.contains(id) }) { return .film(film) }
        case let .episode(id, showID):
            if let show = showEntry(for: showID), let episode = show.episode(for: id) { return .episode(episode, of: show) }
        }
        return hasLoadedLibrary ? entryOnItsOwn(version) : nil
    }

    /// A finished download whose title is no longer in the library, to play
    /// from its file, with what was noted when it was downloaded. History is
    /// kept under the name it was downloaded with, and nothing follows it.
    func entryOnItsOwn(_ download: Download) -> PlaylistEntry? {
        // "S1 E3 · Name" gives the episode's name; the number is in its ID.
        let name = download.detail.map { detail in
            detail.firstRange(of: " · ").map { String(detail[$0.upperBound...]) } ?? detail
        }
        return download.entryOnItsOwn(episodeTitle: name)
    }

    // MARK: What of the downloads is watched

    /// The names a download's film or episodes are kept under in history,
    /// under every ID the catalog knows when it has the title.
    private func watchIDs(of download: Download) -> [[MovieID]] {
        switch download.item {
        case let .film(id):
            download.watchIDs(film: entries.first { $0.movie.allIDs.contains(id) }?.movie)
        case let .episode(_, show):
            download.watchIDs(show: showEntry(for: show)?.show)
        }
    }

    /// How far a download has been watched: the same entry the title's page
    /// shows, there with no server online or the title gone from the library.
    func watch(of download: Download) -> DownloadWatch {
        DownloadWatch(watchIDs(of: download).map { watchEntry(for: $0) }, runtime: download.runtime)
    }

    /// How many of these downloads' episodes on the device are watched.
    func watchCount(of downloads: [Download]) -> DownloadWatchCount {
        DownloadWatchCount(of: downloads, ids: watchIDs, isPlayed: { self.watchEntry(for: $0)?.isPlayed == true })
    }

    /// Marks what these downloads hold watched or not, in the app's history.
    func setPlayed(_ isPlayed: Bool, for downloads: [Download]) {
        setPlayed(isPlayed, for: downloads.flatMap(watchIDs).compactMap(\.first))
    }

    /// Everything a playlist plays, each film and episode once.
    func playlistEntries(_ id: PlaylistID) -> [PlaylistEntry] {
        PlaybackQueue(rows: rows(in: id)).entries
    }

    /// The downloads a playlist would add at one size or two, before
    /// anything is queued. `besides`: the size it is kept at already.
    func downloadPlan(
        _ playlist: PlaylistID, at qualities: [DownloadQuality], besides kept: [DownloadQuality] = [],
        sound: DownloadSound = .myLanguages, scope: DownloadScope = .missing
    ) -> PlaylistSizesBatch {
        PlaylistSizesBatch(
            playlistEntries(playlist), at: qualities, besides: kept, sound: sound, existing: downloads.all, scope: scope,
            detail: { $0.episode.label }
        )
    }

    /// Downloads a playlist at one size or two, and what is added to it
    /// later. `also`: beside the size it is kept at already.
    func keepDownloaded(
        _ playlist: PlaylistID, at qualities: [DownloadQuality], also: Bool = false, sound: DownloadSound = .myLanguages, scope: DownloadScope = .missing
    ) {
        Task {
            await downloads.keep(
                playlist, at: qualities, also: also, sound: sound, scope: scope, from: await playlistsStore.snapshot, in: playlistCatalog
            )
        }
    }

    /// Queues what was added to the playlists kept downloaded: called when
    /// a playlist or the library changes.
    func pickUpKeptPlaylists() {
        Task { await downloads.pickUp(from: await playlistsStore.snapshot, in: playlistCatalog) }
    }

    /// The downloads `selection` of `show` would add at `quality`, from
    /// the app's history for "unwatched", before anything is queued.
    func downloadPlan(
        _ selection: EpisodeSelection, of show: ShowEntry, at quality: DownloadQuality, sound: DownloadSound = .myLanguages,
        scope: DownloadScope = .missing
    ) -> EpisodeBatch {
        EpisodeBatch(
            selection, of: show, at: quality, sound: sound, existing: downloads.all, scope: scope,
            isPlayed: { self.watchEntry(for: $0.episode)?.isPlayed == true },
            next: nextEpisode(in: show)?.episode.episode.number,
            detail: { $0.episode.label }
        )
    }
}
#endif
