// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import CloudKit
import Foundation
import HealthChecks
import Merging
import Network
import Observation
import PlayerKit
import Remotes
import Search
import WatchHistory
#if os(iOS)
import UIKit
#endif

/// Where the app's navigation can go. Titles are named by their catalog ID,
/// so a screen always shows the title as it is now, not as it was when it
/// was opened.
enum Route: Hashable {
    case title(MovieID)
    case show(ShowID)
    /// A show's page at one of its seasons, by the season's number.
    case season(ShowID, Int)
    /// A genre's films and shows, by the genre's name.
    case genre(String)
    /// Everything a person is credited in, by their name.
    case person(String)
    case collection(CollectionID)
    /// Every genre, with its count.
    case genres
    /// Every collection.
    case collections
    /// Every film, newest arrival first.
    case recentlyAdded
    /// Every show, newest episode first.
    case newEpisodes
    /// Everything downloaded to this device. Not on the Apple TV.
    case downloads
    /// What is downloaded of a film: its versions. Not on the Apple TV.
    case downloadedFilm(MovieID)
    /// What is downloaded of a show: its episodes. Not on the Apple TV.
    case downloadedShow(ShowID)
    /// Every playlist.
    case playlists
    case playlist(PlaylistID)
    /// The episodes of one show that a playlist holds.
    case playlistShow(PlaylistID, ShowID)
}

/// The two halves of the catalog, as the grid's switch names them.
enum LibrarySection: String, CaseIterable, Identifiable {
    case films = "Films"
    case shows = "Shows"

    var id: Self { self }
}

/// How syncing watch history through iCloud is going.
enum SyncState: Equatable {
    /// This build cannot use iCloud, or the device has no iCloud account.
    case unavailable(String)
    case waiting
    case syncing
    case synced(Date)
    case failed(String)
}

/// The app's state: the core wired together, and what the screens show.
///
/// The core does the work (remotes, health, catalogs, merging, history).
/// This class starts it, listens to it and holds the latest of everything
/// for SwiftUI.
@MainActor
@Observable
final class AppModel {
    // MARK: The core

    let store: RemoteStore
    let health: HealthMonitor
    let cache: CatalogCache
    let refresher: CatalogRefresher
    let library: MergedLibrary
    let history: WatchHistoryStore
    /// The person's favourite films and shows, synced like history.
    let favourites: FavouritesStore
    /// The person's playlists, synced like favourites.
    let playlistsStore: PlaylistsStore
    /// Brings in what was watched on the servers before or outside the app.
    let importer: WatchHistoryImporter
    let posters: PosterLoader
    #if !os(tvOS)
    /// Films and episodes downloaded to this device.
    let downloads: DownloadsModel
    /// `POTLUCK_DOWNLOAD_SEASON`: a season or a show to ask about
    /// downloading, which its page takes once open.
    var launchEpisodeDownload: LaunchEpisodeDownload?
    /// `POTLUCK_DOWNLOAD_PLAYLIST`, for the playlist's page to ask.
    var launchPlaylistDownload: LaunchPlaylistDownload?
    #endif
    let loginStorage: LoginStorage
    let usesCloudKit: Bool

    // MARK: What screens show

    private(set) var remotes: [Remote] = []
    private(set) var healthSnapshot: HealthSnapshot = [:]
    /// The address each remote is used at now, as the health checks chose.
    private(set) var addressesInUse: [RemoteID: RemoteAddress] = [:]
    private(set) var entries: [LibraryEntry] = []
    /// False until the merged catalog has been read once.
    private(set) var hasLoadedLibrary = false
    private(set) var showEntries: [ShowEntry] = []
    /// The catalog made ready for queries; nil until it has been read once.
    private(set) var searchCatalog: SearchCatalog?
    /// What the grid's search field holds.
    var searchText = ""
    /// The grid's order, per section, kept between launches.
    var sorts: [LibrarySection: LibrarySort] = AppModel.savedSorts() {
        didSet { AppModel.saveSorts(sorts) }
    }
    /// Filters of the grids that have them, kept between launches.
    var browseFilters: [BrowseScope: LibraryFilters] = AppModel.savedFilters() {
        didSet { AppModel.saveFilters(browseFilters) }
    }
    /// The search screen's order, kept between launches.
    var searchSort: LibrarySort = AppModel.savedSearchSort() {
        didSet { AppModel.saveSearchSort(searchSort) }
    }
    /// The grids whose filters are open beside them.
    var filterPanels: Set<BrowseScope> = []
    /// The order of the genre pages, for as long as the app runs.
    var pageSort = LibrarySort()
    /// The home screen's rows and the filters' choices, for this catalog.
    private(set) var browse = BrowseSnapshot()
    /// What a random order shuffles by: one order per launch.
    @ObservationIgnored let randomSeed = UInt64.random(in: 0 ... .max)
    private(set) var watchEntries: [MovieID: WatchEntry] = [:]
    /// Every favourite and removal of one, by the name it is kept under.
    private(set) var favouriteEntries: [FavouriteID: Favourite] = [:]
    /// Every playlist and what it holds.
    private(set) var playlists = PlaylistsSnapshot()
    /// "New Playlist…" asked for, with the title to put in it, if any:
    /// the window's prompt for a name takes it.
    var newPlaylistRequest: NewPlaylistRequest?
    /// The catalog as playlists look titles up in it.
    private(set) var playlistCatalog = PlaylistCatalog(films: [], shows: [])
    /// What to carry on with, most recently watched first.
    var continueWatching: [ContinueItem] = []
    private(set) var syncState: SyncState
    private(set) var isImportingHistory = false
    /// What the last "import again" did, in a sentence.
    private(set) var importResult: String?

    /// The tab or sidebar item on show (Mac, iPad and iPhone; the Apple
    /// TV has its own tabs).
    var tab: AppTab = .home
    #if os(tvOS)
    /// The Apple TV's tab along the top. `tab` stays at home there: one
    /// navigation, `path`, goes over every tab.
    var tvTab: TVTab = .home
    #endif
    /// Each tab's own navigation.
    var paths: [AppTab: [Route]] = [:]
    /// The navigation of the tab on show.
    var path: [Route] {
        get { paths[tab] ?? [] }
        set { paths[tab] = newValue }
    }
    /// Which half of the catalog the grid shows.
    var section: LibrarySection = .films
    var showsServers = false
    /// About & Licences asked for from outside the servers screen: on the
    /// Mac a sheet of its own, from the app menu; elsewhere the servers
    /// screen opens showing it.
    var showsAbout = false
    #if DEBUG
    /// Send Feedback asked for by a launch request: the servers screen opens
    /// showing it.
    var showsFeedback = false
    /// A server's addresses asked for by a launch request: the servers
    /// screen opens showing them.
    var showsAddressesOf: RemoteID?
    /// The add-server form asked for by a launch request
    /// (`POTLUCK_ADD_SERVER`): what to put in its address field, as if
    /// pasted, and whether to start Quick Connect at once.
    var addServerAtLaunch: (text: String, quickConnect: Bool)?
    #endif
    /// What is playing, if anything. The player covers the whole window,
    /// or is a small picture in its corner (`isPlayerMini`).
    private(set) var playback: PlaybackModel?
    /// The player is the small picture in the corner and the app can be
    /// used behind it. Never on the Apple TV.
    private(set) var isPlayerMini = false
    /// The quality chosen from a Play button or the player's Quality menu,
    /// for every playback until the app quits; in memory only, except audio
    /// only, which stays (`SessionQuality.swift`).
    private(set) var sessionQuality: QualityChoice = AppModel.sessionQualityAtLaunch

    /// Each server's settings for converting video, read once a launch
    /// for the first HDR title asked about (`ConvertedColours.swift`).
    var serverEncodings: [RemoteID: ServerEncoding] = [:]
    @ObservationIgnored var askingForEncoding: Set<RemoteID> = []

    /// When what is open was last noted (`ComingBack.swift`).
    @ObservationIgnored var openPlaybackSaved: ContinuousClock.Instant?

    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    init() {
        let data = Self.dataDirectory()
        let (storage, credentials) = LoginStorage.resolve(dataDirectory: data)
        loginStorage = storage
        usesCloudKit = LoginStorage.mayUseCloudKit(given: storage)

        store = RemoteStore(credentials: credentials, identity: Self.identity())
        health = HealthMonitor(store: store, lastSeenFile: data.appending(path: "last-seen.json"))
        cache = CatalogCache(directory: data.appending(path: "Catalogs", directoryHint: .isDirectory))
        refresher = CatalogRefresher(store: store, health: health, cache: cache)
        library = MergedLibrary(store: store, health: health, cache: cache)
        history = WatchHistoryStore(
            file: data.appending(path: "watch-history.json"),
            sync: usesCloudKit ? CloudKitWatchHistorySync(tokenFile: data.appending(path: "cloud-token")) : nil
        )
        favourites = FavouritesStore(
            file: data.appending(path: "favourites.json"),
            sync: usesCloudKit ? CloudKitFavouritesSync(tokenFile: data.appending(path: "cloud-token-favourites")) : nil
        )
        playlistsStore = PlaylistsStore(
            file: data.appending(path: "playlists.json"),
            sync: usesCloudKit ? CloudKitPlaylistsSync(tokenFile: data.appending(path: "cloud-token-playlists")) : nil
        )
        importer = WatchHistoryImporter(store: store, history: history)
        posters = PosterLoader(
            directory: URL.cachesDirectory.appending(path: "PotluckPlayer/Posters", directoryHint: .isDirectory)
        )
        #if !os(tvOS)
        downloads = DownloadsModel(dataDirectory: data, library: library, store: store, health: health)
        #endif
        syncState = usesCloudKit ? .waiting : .unavailable("This build is not signed for iCloud.")
        Log.app("Logins: \(storage). iCloud history: \(usesCloudKit ? "on" : "off").")
    }

    /// Starts the background work. Safe to call more than once.
    func start() {
        guard tasks.isEmpty else { return }
        tasks = [
            Task { [self] in
                for await remotes in await store.updates() {
                    if remotes.count != self.remotes.count { Log.app("\(remotes.count) remotes in the profile") }
                    self.remotes = remotes
                }
            },
            Task { [self] in
                // Films, shows and collections merged in one go, and made
                // ready for search away from the main thread.
                for await index in library.indexUpdates() {
                    let (catalog, browse, playlistCatalog) = await Task.detached(priority: .userInitiated) {
                        let catalog = SearchCatalog(index)
                        return (catalog, BrowseSnapshot(catalog), PlaylistCatalog(films: index.movies, shows: index.shows))
                    }.value
                    entries = index.movies
                    showEntries = index.shows
                    self.playlistCatalog = playlistCatalog
                    searchCatalog = catalog
                    self.browse = browse
                    hasLoadedLibrary = true
                    refreshContinueWatching()
                    #if !os(tvOS)
                    pickUpKeptPlaylists()
                    #endif
                }
            },
            Task { [self] in
                var before: HealthSnapshot = [:]
                for await snapshot in await health.updates() {
                    logChanges(from: before, to: snapshot)
                    before = snapshot
                    healthSnapshot = snapshot
                }
            },
            Task { [self] in
                for await addresses in await store.addressUpdates() {
                    for (id, address) in addresses where addressesInUse[id].map({ $0 != address }) ?? false {
                        // The kind of network only: the log holds no address.
                        Log.app("\(logName(id)) is now reached \(address.network.phrase)")
                    }
                    addressesInUse = addresses
                }
            },
            Task { [self] in
                // Coming home, a server's address on the local network
                // answers again and is preferred: try every address at once
                // when the network changes, not only at the next recheck.
                var first = true
                for await _ in NetworkChanges.stream() {
                    if first {
                        first = false
                        continue
                    }
                    // A change comes in a burst while the new network settles.
                    try? await Task.sleep(for: .seconds(2))
                    Log.app("Network changed; trying every server address")
                    healthSnapshot = await health.recheckAddresses()
                }
            },
            Task { [self] in
                // State changes arrive above; this keeps response times fresh.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    healthSnapshot = await health.snapshot
                }
            },
            Task { [self] in
                for await entries in await history.updates() {
                    watchEntries = Dictionary(entries.map { ($0.id, $0) }) { first, _ in first }
                    refreshContinueWatching()
                }
            },
            Task { [self] in
                for await all in await favourites.updates() {
                    favouriteEntries = Dictionary(all.map { ($0.id, $0) }) { first, _ in first }
                }
            },
            Task { [self] in
                for await snapshot in await playlistsStore.updates() where snapshot != playlists {
                    playlists = snapshot
                    #if !os(tvOS)
                    pickUpKeptPlaylists()
                    #endif
                }
            },
            Task { [self] in
                await health.start()
                await refresher.start()
                // Imports from each remote once, when it is added.
                await importer.start()
            },
            Task { [self] in
                while !Task.isCancelled {
                    await syncHistory()
                    try? await Task.sleep(for: .seconds(120))
                }
            },
            Task { [self] in
                // Logins added on another of the person's devices arrive
                // through iCloud Keychain with no notice, so look again now
                // and then.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    await reloadLogins()
                }
            },
        ]
        #if !os(tvOS)
        downloads.start()
        tasks.append(Task { [self] in await bringBackOpenPlayback() })
        #endif
        #if DEBUG
        tasks.append(Task { [self] in await runLaunchRequests() })
        #endif
    }

    /// The app came to the front: look for what other devices changed.
    func becameActive() {
        Feedback.sendWaiting()
        Task {
            await reloadLogins()
            // The device may have moved between networks while away.
            await health.recheckAddresses()
            await syncHistory()
        }
    }

    // MARK: Remotes

    func remote(_ id: RemoteID) -> Remote? {
        remotes.first { $0.id == id }
    }

    /// The server's name for the screens: its own, or the short name of the
    /// address in use when its own is only an ID (`Remote.displayName`).
    /// Never for the log, since it can hold an address: see `logName`.
    func serverName(_ id: RemoteID) -> String {
        remote(id)?.displayName(at: address(of: id)) ?? "a server"
    }

    /// The server's name for the log: the one it reports, which holds no
    /// address.
    func logName(_ id: RemoteID) -> String {
        remote(id)?.serverName ?? "a server"
    }

    func health(of id: RemoteID) -> RemoteHealth {
        healthSnapshot[id] ?? .unknown
    }

    /// Says in the log when a server starts reconnecting, goes offline or
    /// answers again: its name and the kind of network, never an address.
    private func logChanges(from before: HealthSnapshot, to after: HealthSnapshot) {
        for (id, state) in after {
            let previous = before[id]
            guard !(previous?.isSameState(as: state) ?? false) else { continue }
            let network = addressesInUse[id].map { " " + $0.network.phrase } ?? ""
            switch state {
            case .reconnecting:
                Log.app("\(logName(id)) stopped answering\(network); reconnecting")
            case .offline:
                if case .reconnecting = previous { Log.app("\(logName(id)) did not answer for the grace window; offline") }
                else { Log.app("\(logName(id)) is offline") }
            case .online:
                if case .reconnecting = previous { Log.app("\(logName(id)) answers again\(network)") }
                else if case .offline = previous { Log.app("\(logName(id)) is back\(network)") }
            case .unknown, .needsSignIn:
                break
            }
        }
    }

    /// The address a remote is used at now: the one the health checks
    /// chose, or its first before they have.
    func address(of id: RemoteID) -> RemoteAddress? {
        addressesInUse[id] ?? remote(id)?.firstAddress
    }

    /// Signs in to a server and adds it. When it is the same account on a
    /// server the profile has, the remote is repaired, and an address it did
    /// not have is added to it.
    func signIn(address: RemoteAddress, username: String, password: String) async throws {
        let before = remotes.count
        let remote = try await store.signIn(address: address, username: username, password: password)
        await signedIn(remote, at: address, before: before, how: "")
    }

    /// Whether the server at an address offers Quick Connect. False when it
    /// cannot be asked.
    func quickConnectEnabled(at address: RemoteAddress) async -> Bool {
        (try? await store.quickConnectEnabled(at: address)) ?? false
    }

    /// Asks the server for a Quick Connect code. `remote` when signing in to
    /// one again.
    func startQuickConnect(at address: RemoteAddress, for remote: RemoteID?) async throws -> RemoteConnection.QuickConnectRequest {
        let request = try await store.startQuickConnect(at: address, for: remote)
        // The code and its secret never go in the log.
        Log.app("Quick Connect started \(address.network.phrase)")
        return request
    }

    /// Waits until the person approves the code on another device, then
    /// saves the login as a sign-in with a password does. Cancelling the
    /// task stops the checks.
    func finishQuickConnect(_ request: RemoteConnection.QuickConnectRequest) async throws {
        let before = remotes.count
        let remote = try await store.finishQuickConnect(request)
        await signedIn(remote, at: request.address, before: before, how: " with Quick Connect")
    }

    private func signedIn(_ remote: Remote, at address: RemoteAddress, before: Int, how: String) async {
        let added = await store.remotes.count > before
        Log.app("Signed in to \(remote.serverName)\(how) \(address.network.phrase)\(address.scheme == .https ? " over https" : "")\(added ? "" : "; \(remote.addresses.count) addresses")")
        healthSnapshot = await health.recheckAddresses()
    }

    /// Adds an address to a remote, once its own server answers there.
    func addAddress(_ address: RemoteAddress, to id: RemoteID) async throws {
        let remote = try await store.addAddress(address, to: id)
        Log.app("\(remote.serverName) has \(remote.addresses.count) addresses")
        healthSnapshot = await health.recheckAddresses()
    }

    func removeAddress(_ address: RemoteAddress, from id: RemoteID) async throws {
        try await store.removeAddress(address, from: id)
        healthSnapshot = await health.recheckAddresses()
    }

    func remove(_ remote: Remote) async {
        try? await store.signOut(remote.id)
        healthSnapshot = await health.checkAll()
    }

    private func reloadLogins() async {
        guard loginStorage == .iCloudKeychain else { return }
        do {
            try await store.reload()
        } catch {
            Log.app("Keychain could not be read: \(error)")
        }
    }

    // MARK: Watch history

    /// What the app remembers about a title, under any of its IDs.
    func watchEntry(for movie: MergedMovie) -> WatchEntry? {
        watchEntry(for: movie.allIDs)
    }

    func watchEntry(for ids: [MovieID]) -> WatchEntry? {
        ids.compactMap { watchEntries[$0] }.reduce(nil) { best, entry in
            best.map { WatchEntry.winner($0, entry) } ?? entry
        }
    }

    /// Where playing a title would carry on from, in seconds. Zero when it
    /// was never started or was played to the end. A title watched before
    /// and stopped partway through again has a place too: finishing it, or
    /// marking it either way, puts it back to zero.
    func resumePosition(for movie: MergedMovie) -> TimeInterval {
        watchEntry(for: movie)?.position ?? 0
    }

    func setPlayed(_ isPlayed: Bool, for movie: MergedMovie) {
        Task {
            await history.setPlayed(isPlayed, for: movie.id)
            await syncHistory()
        }
    }

    func syncHistory() async {
        guard usesCloudKit, syncState != .syncing else { return }
        syncState = .syncing
        do {
            let status = try await CKContainer(identifier: CloudKitWatchHistorySync.appContainer).accountStatus()
            guard status == .available else {
                syncState = .unavailable(Self.describe(status))
                Log.sync("Not syncing: \(Self.describe(status))")
                return
            }
            try await history.synchronize()
            try await favourites.synchronize()
            syncState = .synced(Date())
            Log.sync("Synced; \(await history.entries.count) entries and \(await favourites.favourites.count) favourites here")
            await syncPlaylists()
        } catch {
            Log.sync("Sync failed: \(error)")
            syncState = .failed(Self.describe(error))
        }
    }

    /// Reads every remote's own played state again. It only fills gaps:
    /// what the app recorded itself is never replaced.
    func importHistoryAgain() async {
        guard !isImportingHistory else { return }
        isImportingHistory = true
        defer { isImportingHistory = false }
        let outcome = await importer.importAgain()
        let changed = outcome.changed.count
        var result = changed == 0
            ? "Nothing new on the servers."
            : "Brought in \(changed) \(changed == 1 ? "title" : "titles")."
        if !outcome.failed.isEmpty {
            let names = outcome.failed.map(serverName).sorted().joined(separator: ", ")
            result += " Could not read \(names)."
        }
        importResult = result
        let failed = outcome.failed.map(logName).sorted().joined(separator: ", ")
        Log.sync("Import again: \(changed) changed\(failed.isEmpty ? "" : "; could not read \(failed)")")
        await syncHistory()
    }

    #if os(macOS)
    /// Opens About & Licences from the app menu. A sheet cannot go up while
    /// another is on its way down, so the servers screen is closed first.
    func showAbout() {
        guard showsServers else {
            showsAbout = true
            return
        }
        showsServers = false
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            showsAbout = true
        }
    }
    #endif

    // MARK: Playback

    /// Shrinks the player into the corner; it plays on.
    func minimizePlayer() {
        guard let playback, !isPlayerMini else { return }
        isPlayerMini = true
        keepOpenPlayback(playback)
        Log.playback("The player goes to the corner")
    }

    /// The full player again.
    func showPlayer() {
        guard isPlayerMini else { return }
        isPlayerMini = false
        if let playback { keepOpenPlayback(playback) }
        Log.playback("The full player again")
    }

    /// Asked by everything that starts a title, before it does. True when
    /// nothing plays, or when what played in the corner has been closed for
    /// it, its place saved. False when `entry` is what plays in the corner,
    /// which is shown full and plays on, and with the full player up, which
    /// covers every Play button.
    func makeWay(for entry: PlaylistEntry? = nil, fromBeginning: Bool = false) -> Bool {
        guard let model = playback else {
            isPlayerMini = false
            return true
        }
        guard isPlayerMini else { return false }
        if let entry, model.isStillAt(entry) {
            showPlayer()
            if fromBeginning { model.seek(to: .zero) }
            model.followQuality()
            model.play()
            return false
        }
        closePlayback()
        isPlayerMini = false
        return true
    }

    /// A film started from a collection's page plays on through the
    /// collection's films; from anywhere else, alone.
    /// `startAt` gives the second to start from, in place of the saved
    /// position.
    func play(_ entry: LibraryEntry, fromBeginning: Bool = false, startAt: TimeInterval? = nil) {
        guard entry.isPlayable, makeWay(for: .film(entry), fromBeginning: fromBeginning) else { return }
        let position = startAt ?? (fromBeginning ? 0 : resumePosition(for: entry.movie))
        begin(.film(entry), at: position, sitting: collectionSitting(for: entry))
    }

    /// `startAt` gives the second to start from, in place of the saved
    /// position. A numbered episode outside the specials plays on through
    /// the show's episodes.
    func play(_ episode: EpisodeEntry, of show: ShowEntry, fromBeginning: Bool = false, startAt: TimeInterval? = nil) {
        guard episode.isPlayable, makeWay(for: .episode(episode, of: show), fromBeginning: fromBeginning) else { return }
        let position = startAt ?? (fromBeginning ? 0 : resumePosition(for: episode.episode))
        let item = PlaylistEntry.episode(episode, of: show)
        let queue = PlaybackQueue(show: show)
        let sitting = queue.index(of: item).map { PlaybackSitting(source: .show(show.id), queue: queue, index: $0) }
        begin(item, at: position, sitting: sitting)
    }

    /// The collection whose page the film's page was opened from, with the
    /// film in it: the route before the film's is the collection's.
    private func collectionSitting(for entry: LibraryEntry) -> PlaybackSitting? {
        let ids = Set(entry.movie.allIDs)
        guard let last = path.last, case let .title(id) = last, ids.contains(id), path.count >= 2,
              case let .collection(collectionID) = path[path.count - 2],
              let collection = index?.collection(collectionID)
        else { return nil }
        return sitting(for: entry, in: collection)
    }

    /// Ends the playback of one entry of a list and starts another in the
    /// same player screen. The speed, the tracks chosen by hand, the
    /// quality and the sleep timer go on.
    func playOn(from model: PlaybackModel, with entry: PlaylistEntry, in sitting: PlaybackSitting) async {
        guard playback === model, entry.isPlayable else { return }
        #if os(iOS)
        BackgroundTime.shared.begin()
        let wasInWindow = model.isInPictureInPicture
        #endif
        await model.finish(goingOn: true)
        // Closed meanwhile: that finished it for good.
        guard playback === model else { return }
        #if os(iOS)
        let window = model.passOnPictureInPicture()
        if wasInWindow, window == nil, UIApplication.shared.applicationState != .active {
            // The window was closed meanwhile, which stops playback.
            closePlayback()
            return
        }
        playback = nil
        begin(entry, at: startPosition(for: entry), carrying: model.carryover, sitting: sitting, in: window)
        #else
        playback = nil
        begin(entry, at: startPosition(for: entry), carrying: model.carryover, sitting: sitting)
        #endif
    }

    func begin(
        _ item: PlaybackModel.Item, at position: TimeInterval,
        carrying carryover: PlaybackModel.Carryover = PlaybackModel.Carryover(),
        sitting: PlaybackSitting? = nil
    ) {
        guard let player = Engine.makePlayer() else {
            Log.playback("No playback engine was built into this copy of the app")
            return
        }
        begin(item, at: position, on: player, carrying: carryover, sitting: sitting)
    }

    #if os(iOS)
    /// Starts the list's next entry in the Picture in Picture window the
    /// one before left open, or on the everyday engine without one.
    private func begin(
        _ item: PlaybackModel.Item, at position: TimeInterval, carrying carryover: PlaybackModel.Carryover,
        sitting: PlaybackSitting?, in window: PlaybackModel.OpenWindow?
    ) {
        guard let window else {
            begin(item, at: position, carrying: carryover, sitting: sitting)
            return
        }
        begin(item, at: position, on: AirPlayPlayer(forPictureInPicture: true), carrying: carryover, sitting: sitting) {
            $0.adopt(window)
        }
    }
    #endif

    private func begin(
        _ item: PlaybackModel.Item, at position: TimeInterval, on player: any Player,
        carrying carryover: PlaybackModel.Carryover, sitting: PlaybackSitting?,
        preparing: (PlaybackModel) -> Void = { _ in }
    ) {
        let model = PlaybackModel(
            item: item, startAt: .seconds(position), player: player, app: self, carrying: carryover, sitting: sitting
        )
        preparing(model)
        playback = model
        model.begin()
        keepOpenPlayback(model)
        #if DEBUG
        if sitting?.isPlaylist == true, let seconds = Self.playlistSkip {
            Task { [weak model] in
                try? await Task.sleep(for: .seconds(seconds))
                Log.app("POTLUCK_PLAYLIST_SKIP: pressing Next")
                model?.skipToNext()
            }
        }
        #endif
    }

    #if !os(tvOS)
    /// Puts a title of the last launch back in the player, waiting for the
    /// person to press Play (`ComingBack.swift`).
    /// `version` is the downloaded version the person had picked, if any.
    func bringBack(_ item: PlaybackModel.Item, version: UUID?, at position: TimeInterval, sitting: PlaybackSitting?, mini: Bool) {
        guard playback == nil, let player = Engine.makePlayer() else { return }
        downloads.asked = version
        defer { downloads.asked = nil }
        let model = PlaybackModel(item: item, startAt: .seconds(position), player: player, app: self, sitting: sitting)
        isPlayerMini = mini
        playback = model
        model.waitForPlay()
        keepOpenPlayback(model)
    }
    #endif

    /// Sets the quality for every playback until the app quits; automatic
    /// goes back to the setting for the network (`SessionQuality.swift`).
    /// Audio only is remembered, on and off, after that too, unless a launch
    /// request asks (`remembers`).
    func chooseQuality(_ choice: QualityChoice, remembers: Bool = true) {
        if remembers {
            UserDefaults.standard.set(choice.level == .audioOnly, forKey: PlaybackSettings.audioOnlyKey)
        }
        guard choice != sessionQuality else { return }
        sessionQuality = choice
        Log.playback("Quality chosen for the session: \(choice.level?.logName ?? "automatic")")
    }

    /// A size picked from a Play button ("Play At"), for what it then plays:
    /// a version of that title played by its name in the corner gives way.
    func pickQuality(_ choice: QualityChoice) {
        #if !os(tvOS)
        playback?.forgetNamedVersion()
        #endif
        chooseQuality(choice)
    }

    func closePlayback() {
        guard let model = playback else { return }
        playback = nil
        forgetOpenPlayback()
        Task {
            await model.finish()
            await syncHistory()
        }
    }

    // MARK: Setting up

    static func dataDirectory() -> URL {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["POTLUCK_DATA_DIR"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        #if os(tvOS)
        // An Apple TV app may only keep files in its caches, which the
        // system may empty while the app is not running. Nothing is lost
        // for good: logins are in the Keychain, watch history comes back
        // from iCloud and the catalogs from the servers.
        return URL.cachesDirectory.appending(path: "PotluckPlayer/Data", directoryHint: .isDirectory)
        #else
        return URL.applicationSupportDirectory.appending(path: "PotluckPlayer", directoryHint: .isDirectory)
        #endif
    }

    private static func identity() -> ClientIdentity {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return ClientIdentity(version: version ?? "0.1.0", deviceName: DeviceName.current)
    }

    private static func describe(_ status: CKAccountStatus) -> String {
        switch status {
        case .noAccount: "This device is not signed in to iCloud."
        case .restricted: "iCloud is restricted on this device."
        case .temporarilyUnavailable: "iCloud is not available right now."
        default: "The iCloud account could not be checked."
        }
    }

    private static func describe(_ error: any Error) -> String {
        guard let error = error as? CKError else { return error.localizedDescription }
        switch error.code {
        case .notAuthenticated: return "This device is not signed in to iCloud."
        case .networkUnavailable, .networkFailure: return "iCloud could not be reached."
        case .quotaExceeded: return "The iCloud storage is full."
        default: return error.localizedDescription
        }
    }
}
