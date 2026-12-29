// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if DEBUG
import CatalogCache
#if !os(tvOS)
import Downloads
#endif
import Foundation
import Merging
import PlayerKit
import Remotes
import Search
import WatchHistory
#if os(iOS)
import AVFAudio
import UIKit
#endif

/// Things a debug build does at launch when asked through its environment,
/// so the app can be driven from a terminal for pictures and checks. With
/// `xcrun simctl launch`, prefix each name with `SIMCTL_CHILD_`.
///
/// - `POTLUCK_DATA_DIR`: keep the app's files in this folder (read in
///   `AppModel`), to start from nothing without touching real data.
/// - `POTLUCK_REMOTES`: remotes to sign in to when missing, as
///   `host:port:name:password` joined by `;`. An address with a scheme is
///   written `https://demo.example/jellyfin|name|password`: an entry that
///   starts with `http://` or `https://` has its three fields joined by `|`,
///   the address in any form the add-server form takes. For the dev
///   servers' throwaway accounts; a real password does not belong in a shell history. The same
///   server and account at another address (`localhost` and `127.0.0.1`)
///   adds that address to the remote.
/// - `POTLUCK_SCREEN_STATE=/path/file`: write there, twice a second, whether
///   the system may put the screen to sleep (its own idle-timer switch), for
///   `scripts/touch`'s steps `awake` and `asleep`. iPhone and iPad.
/// - `POTLUCK_SCREEN=servers`: open the servers screen. `=about` opens About &
///   Licences (on the Mac, the sheet the app menu opens). `=feedback` opens
///   Send Feedback, when the two variables below are set. `=addresses`
///   opens the addresses of the first server that has several.
/// - `POTLUCK_ADD_SERVER='https://jellyfin.example.com/jellyfin'`: open the
///   add-server form with this in its address field, as if pasted, so it is
///   split into the scheme, host, port and path fields. With
///   `POTLUCK_QUICK_CONNECT=1` it also starts Quick Connect, once the server
///   says it offers it, and shows the code. `POTLUCK_QUICK_CONNECT_APPROVE=
///   'viewer:potluck-dev'` then approves the code itself after eight seconds
///   (`POTLUCK_QUICK_CONNECT_APPROVE_DELAY`), signed in as that dev-server
///   account in a sign-in of its own that is ended afterwards: the code never
///   leaves the app. Dev servers' throwaway accounts only.
/// - `POTLUCK_ORFIS_URL` and `POTLUCK_ORFIS_KEY`: the address and a product
///   key of a laptop's Orfis (`http://localhost:4100`), read in
///   `Feedback.swift`. Send Feedback is only offered in a debug build when
///   both are set: a debug build never sends to the real Orfis.
/// - `POTLUCK_FEEDBACK_SEND='bug:<message>'` (or `feedback:<message>`): send
///   that report to the laptop's Orfis without the form, and log what became
///   of it. For a simulator, whose form a terminal cannot type into.
/// - `POTLUCK_IMPORT=1`: import watch history again from every remote.
/// - `POTLUCK_OPEN`: open the first title whose name contains this.
///   With `POTLUCK_FROM_COLLECTION=<part of its name>`, the page is opened
///   from that collection's page, so the film plays on through it.
/// - `POTLUCK_AUTOPLAY=1`: with `POTLUCK_OPEN`, play it once it is playable.
///   `POTLUCK_START` gives the second to start from, in place of the saved
///   position. `POTLUCK_SEEK=15:500` then seeks to second 500 after 15
///   seconds, to reach past what the engine has buffered.
/// - `POTLUCK_FRAME_SHOT='/path/frame.png'`: once playing, have the engine
///   save the frame on screen with its subtitles, at the seconds after
///   launch in `POTLUCK_FRAME_SHOT_DELAY` (`10,15`; later ones `-2`, `-3`).
///   The Mac's own picture (`POTLUCK_SNAPSHOT`) leaves the video out; this
///   is how to see subtitles there. VLC only (`-playerEngine vlc`): this
///   build of mpv cannot save a picture.
/// - `POTLUCK_AIRPLAY='Living Room TV'`: pretend an AirPlay device of that
///   name is chosen, so a film starts on the AirPlay engine (AVPlayer, the
///   server's converted version) and the player shows "Playing on" with the
///   picture kept here (`AirPlay.pretend`). With `POTLUCK_AIRPLAY_AT=15:40`
///   the device is chosen 15 seconds after playback starts, which shows the
///   hand-over, and let go of at 40, which shows the hand-back; `=15` only
///   chooses it. Not on the Apple TV.
/// - `POTLUCK_SERVER_ENCODING=videotoolbox`: pretend every server converts
///   with these Transcoding settings, for the colour warnings of HDR and
///   Dolby Vision films (`ConvertedColours.swift`): the hardware
///   acceleration, then `+tonemap` (Enable tone mapping) or `+vttonemap`
///   (VideoToolbox tone mapping). The conversion itself is the server's.
/// - `POTLUCK_SECTION=shows`: show the grid of shows (`=films` for films).
/// - `POTLUCK_TAB=search`: open this tab (`AppTab`: home, films, shows,
///   genres, collections, search, downloads). On the Apple TV its own tabs
///   (`TVTab`: home, films, shows, search, servers).
/// - `POTLUCK_SEARCH`: type this in the search field (the Search tab's,
///   which it opens).
/// - `POTLUCK_FILTERS='{"genres":["Animation"]}'`: set these filters
///   (`LibraryFilters` as JSON) on the section's grid, or with
///   `POTLUCK_TAB=search` on the Search tab's. `POTLUCK_FILTER_PANEL=1` opens
///   the filters beside it (on the Apple TV, over it).
/// - `POTLUCK_BROWSE=genre:<name>`: open a page once the catalog is in:
///   `person:<name>`, `collection:<part of its name>`, `genres`,
///   `collections`, `recentlyAdded` or `newEpisodes`.
/// - `POTLUCK_SORT=dateAdded`: sort the grid's section by this field
///   (`LibrarySort.Field`), in its usual direction; `dateAdded:asc` or
///   `:desc` sets the direction.
/// - `POTLUCK_OPEN_SHOW`: open the first show whose name contains this.
///   `POTLUCK_EPISODE=s1e3` names an episode of it, and with
///   `POTLUCK_AUTOPLAY=1` that episode is played once it is playable (with no
///   `POTLUCK_EPISODE`, the one the show's page would play). `POTLUCK_START`
///   and `POTLUCK_SEEK` work as for a film; a negative `POTLUCK_START` counts
///   back from the end (`-20` starts 20 seconds before it), to reach the
///   countdown into the next episode quickly.
/// - `POTLUCK_WATCHED=s1e1,s1e2`: with `POTLUCK_OPEN_SHOW`, mark these
///   episodes of it watched first, for pictures of a show partly watched.
/// - `POTLUCK_QUALITY=3mbps`: play at this quality (`original`, `20mbps`,
///   `10mbps`, `6mbps`, `3mbps`, `1.5mbps`, `720kbps`, `audio`) whatever the network,
///   as if chosen from a Play button or the player's Quality menu: every
///   playback until the app quits (`AppModel.sessionQuality`). The setting for each kind
///   of network can be given as launch arguments: `-qualityAtHome 3mbps
///   -qualityAway 720kbps`.
/// - `POTLUCK_QUALITY_AT=15:original`: 15 seconds after playback starts,
///   change the quality as the menu would (`automatic` too). Several are
///   joined by `,` (`15:3mbps,30:audio`).
/// - `POTLUCK_PLAY_MENU=1`: a film's or a collection's page shows its Play button's "Play
///   At" choices in a popover, for pictures.
/// - `POTLUCK_QUALITY_MENU=1`: once a stream plays, show the Quality
///   choices (on the TV, the panel's Quality tab), for pictures.
/// - `POTLUCK_RATE=1.5`: once playback starts, play at this speed.
///   `POTLUCK_VOLUME=25` sets the player's own volume (100, 50, 25 or 10
///   percent) and `POTLUCK_NIGHT=1` turns night mode on (`0` off), as
///   its Volume menu does; `POTLUCK_VOLUME_MENU=1` shows that menu's
///   choices once a stream plays (on the TV, the panel's Volume tab), for
///   pictures. The setting goes in as launch arguments: `-playerVolume 50
///   -nightMode 1`.
///   `POTLUCK_SLEEP=0.5` sets the sleep timer to that many minutes (`end`
///   for the end of the film or episode). `POTLUCK_CHAPTER=3` jumps to that
///   chapter, counted from 1, once the stream has listed them.
///   The languages and subtitles setting can be given as launch arguments:
///   `-preferredLanguages es,en -subtitleMode always`.
/// - `POTLUCK_FAVOURITE='Big Buck;Sintel'`: make the first film or show whose
///   name contains each part a favourite, once it is listed.
/// - `POTLUCK_PLAYLIST='Night;Big Buck;Elephants'`: the playlist named by
///   the first part (made when there is none of that name), with the first
///   film or show whose name contains each other part added, once listed.
///   `<show>@s2` adds that season, `<show>@s2e3` that episode.
/// - `POTLUCK_OPEN_PLAYLIST=Night`: open the first playlist whose name
///   contains this. With `POTLUCK_AUTOPLAY=1` it plays once something in it
///   can, shuffled with `POTLUCK_SHUFFLE=1` (`POTLUCK_SHUFFLE_SEED=42` for
///   the same order each time, a row's Shuffle from Here too). `POTLUCK_START` then applies to every
///   entry of the sitting (`-20` is 20 seconds before each one's end, for
///   the countdown into the next), and `POTLUCK_PLAYLIST_SKIP=15` presses
///   Next 15 seconds after each entry starts.
/// - `POTLUCK_PRESS=10:next,25:previous,27:previous`: that many seconds
///   after playback starts, press Next or Previous in whatever plays then,
///   as the player's buttons would.
/// - `POTLUCK_SYSTEM_PAUSE=15:unplug,25:interrupt,30:interruptionEnds`: that
///   many seconds after playback starts, stop the sound as the system does,
///   without the app's own pause (`SystemPauseRehearsal`): `unplug` as when
///   headphones are unplugged, `interrupt` as when a call or Siri takes
///   the sound (`interruptionEnds` and `interruptionEndsForGood` give it
///   back, with and without leave to play on), and `halt` with no word from
///   the system at all. Not on the Apple TV.
/// - `POTLUCK_PLAYLIST_MENU=1`: on a film's page, the Add to Playlist
///   menu's items in a popover, for pictures, since a menu cannot be
///   opened from code.
/// - `POTLUCK_DOWNLOAD='Big Buck@720p'`: download the first film whose name
///   contains this, at the size after `@` (`480p`, `720p`, `1080p`,
///   `original`, `audio`; 1080p when left out). When no film matches, the first
///   show that does, with the episode `POTLUCK_EPISODE` names (else its
///   first). Several titles go in one, joined by `;`, queued in that
///   order. Not on the Apple TV. `POTLUCK_DOWNLOAD_SOUND=es` gives a
///   converted download's sound language, as the menu's Sound choice
///   would; left out, the person's languages choose.
/// - `POTLUCK_DOWNLOAD_PAUSE_ALL=20`: 20 seconds after launch, pause every
///   download, as Pause All on the Downloads page does;
///   `POTLUCK_DOWNLOAD_RESUME_ALL=40` resumes them at 40. Not on the
///   Apple TV.
/// - `POTLUCK_DOWNLOAD_SEASON='<show>@s1'`: open the first show whose name
///   contains this and ask to download that season, as its menu would,
///   with the confirmation up (nothing is queued until it is pressed).
///   `@all` asks for every episode, `@unwatched` for those not watched; a
///   size may follow (`@s1@720p`). With `POTLUCK_DOWNLOAD_CONFIRM=1` it is
///   queued at once, with no question. Not on the Apple TV.
/// - `POTLUCK_DOWNLOAD_PLAYLIST='Night@480p'`: open the first playlist whose
///   name contains this and ask to download it, and keep it downloaded, at
///   the size after `@` (1080p when left out), as its menu would. With
///   `POTLUCK_DOWNLOAD_CONFIRM=1` it is done at once, with no question, and
///   not again when it is kept at that size already. Not on the Apple TV.
/// - `POTLUCK_DOWNLOAD_MENU=season` (or `show`): on a show's page, the
///   season's (or the show's) download menu in a popover, for pictures,
///   since a menu cannot be opened from code; `film` does the same for a
///   film's page (`POTLUCK_OPEN`), `playlist` for a playlist's
///   (`POTLUCK_OPEN_PLAYLIST`). Not on the Apple TV.
/// - `POTLUCK_DOWNLOAD_BLIP=20`: 20 seconds after launch, drop every
///   download's connection as a network blip would
///   (`DownloadManager.simulateDroppedConnection`); `=20,45` does it at each
///   of these times. Not on the Apple TV.
/// - `POTLUCK_WINDOW=third|half|twothirds|<points>` (or `full,15:third` to
///   change it 15 seconds after launch): the iPad app laid out
///   at a Split View width beside a stand-in for the other app
///   (`App/Debug/DebugMenu.swift`).
/// - `POTLUCK_DEBUG_BUTTON=hidden`: no debug button on the iPad and iPhone,
///   for pictures of the app (`DebugState`).
///
/// What these log never repeats the text they were given: it is often part
/// of a title (`Log`).
extension AppModel {
    /// `POTLUCK_QUALITY`: the quality every playback starts at, as if
    /// chosen in the player. Nil when not asked for.
    static let launchQuality: StreamLevel? = {
        guard let name = ProcessInfo.processInfo.environment["POTLUCK_QUALITY"] else { return nil }
        guard let level = StreamLevel(name: name) else {
            Log.playback("POTLUCK_QUALITY: no such quality (want original, 20mbps, 10mbps, 6mbps, 3mbps, 1.5mbps or 720kbps)")
            return nil
        }
        Log.playback("POTLUCK_QUALITY: playing at \(level.logName)")
        return level
    }()

    /// What was open at the last quit comes back only when nothing is asked
    /// of this launch but where its data and servers are.
    static let mayBringBack: Bool = {
        let harmless: Set = [
            "POTLUCK_DATA_DIR", "POTLUCK_REMOTES", "POTLUCK_DEBUG_BUTTON", "POTLUCK_SCREEN_STATE", "POTLUCK_WINDOW",
            "POTLUCK_SNAPSHOT", "POTLUCK_SNAPSHOT_DELAY", "POTLUCK_SHUFFLE_SEED", "POTLUCK_ORFIS_URL", "POTLUCK_ORFIS_KEY",
        ]
        return ProcessInfo.processInfo.environment.keys.allSatisfy { !$0.hasPrefix("POTLUCK_") || harmless.contains($0) }
    }()

    /// A new data folder starts from nothing, the sound settings the player
    /// changes included: they are in the simulator's `UserDefaults`, where
    /// the last run left them. Never on a Mac, whose settings are a person's.
    static func forgetSoundOfEarlierRuns() {
        #if targetEnvironment(simulator)
        guard let path = ProcessInfo.processInfo.environment["POTLUCK_DATA_DIR"] else { return }
        let mark = URL(fileURLWithPath: path, isDirectory: true).appending(path: "sound-settings-reset")
        guard !FileManager.default.fileExists(atPath: mark.path) else { return }
        for key in [PlaybackSettings.volumeKey, PlaybackSettings.nightModeKey, PlaybackSettings.audioOnlyKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        try? FileManager.default.createDirectory(at: mark.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: mark)
        #endif
    }

    /// `POTLUCK_SERVER_ENCODING`: the Transcoding settings to pretend every
    /// server has. Nil when not asked for.
    static let pretendedEncoding: ServerEncoding? = {
        guard let text = ProcessInfo.processInfo.environment["POTLUCK_SERVER_ENCODING"] else { return nil }
        let parts = text.lowercased().split(separator: "+").map(String.init)
        let encoding = ServerEncoding(
            hardwareAcceleration: parts.first ?? "none", toneMapping: parts.contains("tonemap"),
            videoToolboxToneMapping: parts.contains("vttonemap"), hardwareDecodingCodecs: ["h264", "hevc"]
        )
        Log.playback("POTLUCK_SERVER_ENCODING: pretending every server converts with \(encoding.hardwareAcceleration)")
        return encoding
    }()

    /// `POTLUCK_QUALITY_MENU=1`: the player shows the Quality choices once
    /// a stream plays, for pictures: beside the Quality button on the Mac,
    /// iPad and iPhone (a SwiftUI menu cannot be opened from code, so it is
    /// the same choices in a popover), and the panel's Quality tab on the TV.
    static let opensQualityMenu = ProcessInfo.processInfo.environment["POTLUCK_QUALITY_MENU"] == "1"

    /// `POTLUCK_VOLUME_MENU=1`: the same for the Volume choices.
    static let opensVolumeMenu = ProcessInfo.processInfo.environment["POTLUCK_VOLUME_MENU"] == "1"

    /// `POTLUCK_PLAY_MENU=1`: a film's page shows the Play button's "Play
    /// At" choices in a popover, for pictures (`playAtMenuForPictures`).
    static let opensPlayMenu = ProcessInfo.processInfo.environment["POTLUCK_PLAY_MENU"] == "1"

    /// `POTLUCK_DOWNLOAD_MENU=season|show|film|playlist`: a show's, film's or playlist's page shows that
    /// download menu's items in a popover, for pictures.
    static let downloadMenuPicture: String? = {
        guard let menu = ProcessInfo.processInfo.environment["POTLUCK_DOWNLOAD_MENU"] else { return nil }
        guard ["season", "show", "film", "playlist"].contains(menu) else {
            Log.app("POTLUCK_DOWNLOAD_MENU: no such menu (want season, show, film or playlist)")
            return nil
        }
        return menu
    }()

    func runLaunchRequests() async {
        let environment = ProcessInfo.processInfo.environment

        #if os(iOS)
        if let path = environment["POTLUCK_SCREEN_STATE"] {
            Task {
                while true {
                    let state = UIApplication.shared.isIdleTimerDisabled ? "kept awake" : "may sleep"
                    try? state.write(toFile: path, atomically: true, encoding: .utf8)
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        #endif

        if let list = environment["POTLUCK_REMOTES"] {
            let known = await store.remotes
            for item in list.split(separator: ";").map(String.init) {
                guard let (address, name, password) = Self.remoteEntry(item) else {
                    Log.app("POTLUCK_REMOTES: cannot read an entry (want host:port:name:password or https://host/path|name|password)")
                    continue
                }
                let isKnown = known.contains {
                    $0.addresses.contains(address) && $0.username.caseInsensitiveCompare(name) == .orderedSame
                }
                if isKnown { continue }
                do {
                    try await signIn(address: address, username: name, password: password)
                } catch {
                    // The network's kind only: the address may be a real one.
                    Log.app("POTLUCK_REMOTES: could not sign in \(address.network.phrase): \(error)")
                }
            }
        }

        if environment["POTLUCK_SCREEN"] == "servers" { showsServers = true }
        if let text = environment["POTLUCK_ADD_SERVER"] {
            addServerAtLaunch = (text, environment["POTLUCK_QUICK_CONNECT"] != nil)
            showsServers = true
        }
        if environment["POTLUCK_SCREEN"] == "addresses" {
            // The first server with more than one address, else the first.
            let remotes = await store.remotes
            showsAddressesOf = (remotes.first { $0.addresses.count > 1 } ?? remotes.first)?.id
            showsServers = true
        }
        if environment["POTLUCK_SCREEN"] == "about" {
            showsAbout = true
            #if !os(macOS)
            showsServers = true
            #endif
        }
        if environment["POTLUCK_SCREEN"] == "feedback", Feedback.isAvailable {
            showsServers = true
            showsFeedback = true
        }
        if let request = environment["POTLUCK_FEEDBACK_SEND"] {
            let parts = request.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2, ["bug", "feedback"].contains(parts[0]) {
                let outcome = await Feedback.send(bug: parts[0] == "bug", message: parts[1])
                Log.app("POTLUCK_FEEDBACK_SEND: \(outcome)")
            } else {
                Log.app("POTLUCK_FEEDBACK_SEND: cannot read it (want bug:<message> or feedback:<message>)")
            }
        }
        if let list = environment["POTLUCK_FAVOURITE"] {
            Task { await addFavourites(named: list.split(separator: ";").map(String.init)) }
        }
        #if !os(tvOS)
        if let wanted = environment["POTLUCK_DOWNLOAD"] {
            let episode = environment["POTLUCK_EPISODE"]
            Task {
                for request in wanted.split(separator: ";") {
                    await downloadAtLaunch(String(request), episode: episode)
                }
            }
        }
        for (variable, resumes) in [("POTLUCK_DOWNLOAD_PAUSE_ALL", false), ("POTLUCK_DOWNLOAD_RESUME_ALL", true)] {
            guard let value = environment[variable] else { continue }
            guard let seconds = Double(value) else {
                Log.app("\(variable): cannot read it (want seconds after launch)")
                continue
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if resumes { downloads.resumeAll() } else { downloads.pauseAll() }
            }
        }
        if let wanted = environment["POTLUCK_DOWNLOAD_SEASON"] {
            let confirmed = environment["POTLUCK_DOWNLOAD_CONFIRM"] == "1"
            Task { await downloadEpisodesAtLaunch(wanted, confirmed: confirmed) }
        }
        if let times = environment["POTLUCK_DOWNLOAD_BLIP"] {
            let seconds = times.split(separator: ",").compactMap { Double($0) }.sorted()
            if seconds.isEmpty { Log.app("POTLUCK_DOWNLOAD_BLIP: cannot read it (want seconds, as 20 or 20,45)") }
            let manager = downloads.manager
            Task {
                var elapsed = 0.0
                for at in seconds {
                    try? await Task.sleep(for: .seconds(at - elapsed))
                    elapsed = at
                    Log.app("POTLUCK_DOWNLOAD_BLIP: dropping the downloads' connections")
                    await manager.simulateDroppedConnection()
                }
            }
        }
        #endif
        if environment["POTLUCK_IMPORT"] != nil { await importHistoryAgain() }
        if let wanted = environment["POTLUCK_SECTION"], let section = LibrarySection(rawValue: wanted.capitalized) {
            self.section = section
            #if os(tvOS)
            tvTab = section == .films ? .films : .shows
            #else
            tab = section == .films ? .films : .shows
            #endif
        }
        if let wanted = environment["POTLUCK_TAB"] {
            #if os(tvOS)
            // The TV's own tabs; `tab` stays at home there.
            if let tab = TVTab(rawValue: wanted) { tvTab = tab } else { Log.app("POTLUCK_TAB: no such tab") }
            #else
            if let tab = AppTab(rawValue: wanted) { self.tab = tab } else { Log.app("POTLUCK_TAB: no such tab") }
            #endif
        }
        #if os(tvOS)
        let isSearchTab = tvTab == .search || environment["POTLUCK_SEARCH"] != nil
        #else
        let isSearchTab = tab == .search
        #endif
        if let json = environment["POTLUCK_FILTERS"] {
            let scope: BrowseScope = isSearchTab ? .search : section == .films ? .films : .shows
            if let filters = try? JSONDecoder().decode(LibraryFilters.self, from: Data(json.utf8)) {
                browseFilters[scope] = filters
            } else {
                Log.app("POTLUCK_FILTERS: cannot read it (want LibraryFilters as JSON)")
            }
        }
        if environment["POTLUCK_FILTER_PANEL"] != nil {
            filterPanels.insert(isSearchTab ? .search : section == .films ? .films : .shows)
        }
        if let wanted = environment["POTLUCK_SORT"] {
            let parts = wanted.split(separator: ":").map(String.init)
            if let field = LibrarySort.Field(rawValue: parts[0]) {
                let ascending = parts.count > 1 ? parts[1] == "asc" : nil
                sorts[section] = LibrarySort(field, ascending: ascending)
            } else {
                Log.app("POTLUCK_SORT: no such field")
            }
        }
        if let text = environment["POTLUCK_SEARCH"] {
            searchText = text
            #if os(tvOS)
            tvTab = .search
            #else
            tab = .search
            #endif
        }
        if let wanted = environment["POTLUCK_BROWSE"] { await openBrowsePage(wanted) }
        if let list = environment["POTLUCK_PLAYLIST"] {
            await makePlaylistAtLaunch(list.split(separator: ";").map(String.init))
        }
        #if !os(tvOS)
        if let wanted = environment["POTLUCK_DOWNLOAD_PLAYLIST"] {
            await downloadPlaylistAtLaunch(wanted, confirmed: environment["POTLUCK_DOWNLOAD_CONFIRM"] == "1")
            return
        }
        #endif
        if let wanted = environment["POTLUCK_OPEN_PLAYLIST"] {
            await openPlaylist(named: wanted, environment: environment)
            return
        }
        if let wanted = environment["POTLUCK_OPEN_SHOW"] {
            await openShow(named: wanted, environment: environment)
            return
        }

        guard let wanted = environment["POTLUCK_OPEN"] else { return }
        let autoplay = environment["POTLUCK_AUTOPLAY"] != nil
        var opened = false
        // Wait for the title to be listed, then (to play) for it to be playable.
        for _ in 0 ..< 120 {
            if let entry = entries.first(where: { $0.movie.title.localizedCaseInsensitiveContains(wanted) }) {
                if !opened {
                    let collection = environment["POTLUCK_FROM_COLLECTION"].flatMap { name in
                        browse.collections.first { $0.displayName.localizedCaseInsensitiveContains(name) }
                    }
                    if environment["POTLUCK_FROM_COLLECTION"] != nil, collection == nil {
                        // The collections are worked out after the films are listed.
                        try? await Task.sleep(for: .milliseconds(250))
                        continue
                    }
                    path = (collection.map { [Route.collection($0.id)] } ?? []) + [.title(entry.id)]
                    opened = true
                }
                if !autoplay { return }
                if entry.isPlayable {
                    if let start = environment["POTLUCK_START"].flatMap(Double.init) {
                        await history.setPlayed(false, for: entry.movie.id)
                        await history.record(position: start, duration: entry.movie.runtime, for: entry.movie.id)
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                    SystemPauseRehearsal.shared.prepare()
                    pretendAirPlayIfAsked(environment, atStart: true)
                    play(entry)
                    pretendAirPlayIfAsked(environment, atStart: false)
                    await seekIfAsked(environment)
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.app("POTLUCK_OPEN: no title matches")
    }

    #if !os(tvOS)
    /// `POTLUCK_DOWNLOAD`: waits for the title to be listed, then downloads it.
    private func downloadAtLaunch(_ request: String, episode: String?) async {
        let parts = request.split(separator: "@", maxSplits: 1).map(String.init)
        let wanted = parts.first ?? ""
        var quality = DownloadQuality.standard
        if parts.count > 1 {
            guard let asked = DownloadQuality(rawValue: parts[1].lowercased()) else {
                Log.app("POTLUCK_DOWNLOAD: no such size (want 480p, 720p, 1080p or original)")
                return
            }
            quality = asked
        }
        let sound = ProcessInfo.processInfo.environment["POTLUCK_DOWNLOAD_SOUND"]
            .map { DownloadSound.language(TrackLanguage.tag($0) ?? $0) } ?? .myLanguages
        for _ in 0 ..< 120 {
            if let entry = entries.first(where: { $0.movie.title.localizedCaseInsensitiveContains(wanted) }) {
                downloads.download(entry, at: quality, sound: sound)
                return
            }
            if let show = showEntries.first(where: { $0.show.title.localizedCaseInsensitiveContains(wanted) }) {
                let number = episode.flatMap(EpisodeNumber.init)
                guard let chosen = number.flatMap({ show.episode($0) }) ?? show.regularEpisodes.first else { break }
                downloads.download(chosen, of: show, at: quality, sound: sound)
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.app("POTLUCK_DOWNLOAD: no title matches")
    }

    /// `POTLUCK_DOWNLOAD_SEASON`: waits for the show to be listed, opens its
    /// page, and asks about the season or the show there; queues it at once
    /// when `confirmed`.
    private func downloadEpisodesAtLaunch(_ request: String, confirmed: Bool) async {
        let parts = request.split(separator: "@").map(String.init)
        guard parts.count >= 2 else {
            Log.app("POTLUCK_DOWNLOAD_SEASON: cannot read it (want <show>@s1, @all or @unwatched, then an optional @720p)")
            return
        }
        let selection: EpisodeSelection
        switch parts[1].lowercased() {
        case "all": selection = .all
        case "unwatched": selection = .unwatched
        case let season where season.hasPrefix("s") && Int(season.dropFirst()) != nil:
            selection = .season(Int(season.dropFirst())!)
        default:
            Log.app("POTLUCK_DOWNLOAD_SEASON: no such choice (want s1, all or unwatched)")
            return
        }
        var quality = DownloadQuality.standard
        if parts.count > 2 {
            guard let asked = DownloadQuality(rawValue: parts[2].lowercased()) else {
                Log.app("POTLUCK_DOWNLOAD_SEASON: no such size (want 480p, 720p, 1080p or original)")
                return
            }
            quality = asked
        }
        for _ in 0 ..< 120 {
            if let show = showEntries.first(where: { $0.show.title.localizedCaseInsensitiveContains(parts[0]) }) {
                section = .shows
                path = [.show(show.id)]
                if confirmed {
                    let batch = downloadPlan(selection, of: show, at: quality)
                    Log.app("POTLUCK_DOWNLOAD_SEASON: queueing \(batch.count), \(batch.alreadyThere) already there")
                    downloads.queue(batch)
                } else {
                    launchEpisodeDownload = LaunchEpisodeDownload(show: show.id, selection: selection, quality: quality)
                }
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.app("POTLUCK_DOWNLOAD_SEASON: no show matches")
    }

    /// `POTLUCK_DOWNLOAD_PLAYLIST`: opens the playlist's page and asks about
    /// it there; downloads it at once when `confirmed`.
    private func downloadPlaylistAtLaunch(_ request: String, confirmed: Bool) async {
        let parts = request.split(separator: "@", maxSplits: 1).map(String.init)
        var qualities = [DownloadQuality.standard]
        if parts.count > 1 {
            // One size, or two: "audio+480p".
            let names = parts[1].lowercased().split(separator: "+")
            qualities = names.compactMap { DownloadQuality(rawValue: String($0)) }
            guard !names.isEmpty, qualities.count == names.count, qualities.count <= KeptPlaylist.most else {
                Log.app("POTLUCK_DOWNLOAD_PLAYLIST: no such size (want 480p, 720p, 1080p, original or audio, or two joined by +)")
                return
            }
            qualities = DownloadQuality.lighterFirst(qualities)
        }
        let wanted = parts.first ?? ""
        await openPlaylist(named: wanted, environment: [:])
        guard let playlist = playlists.playlists.first(where: { $0.name.localizedCaseInsensitiveContains(wanted) }) else { return }
        // Until the library has the titles, there is nothing to count.
        for _ in 0 ..< 120 where playlistEntries(playlist.id).isEmpty {
            try? await Task.sleep(for: .milliseconds(250))
        }
        if !confirmed {
            launchPlaylistDownload = LaunchPlaylistDownload(playlist: playlist.id, qualities: qualities)
        } else if downloads.keptPlaylists[playlist.id]?.qualities != qualities {
            keepDownloaded(playlist.id, at: qualities)
        }
    }
    #endif

    /// One entry of `POTLUCK_REMOTES`: `host:port:name:password`, or, for an
    /// address with a scheme, `<address>|name|password`, the address in any
    /// form the add-server form takes (`https://demo.example/jellyfin`).
    static func remoteEntry(_ item: String) -> (RemoteAddress, String, String)? {
        let lowered = item.lowercased()
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") {
            let parts = item.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, !parts[1].isEmpty else { return nil }
            var entry = AddressEntry()
            entry.host = parts[0]
            guard let address = entry.address else { return nil }
            return (address, parts[1], parts[2])
        }
        let parts = item.split(separator: ":", maxSplits: 3).map(String.init)
        guard parts.count == 4, let port = Int(parts[1]) else { return nil }
        return (RemoteAddress(host: parts[0], port: port), parts[2], parts[3])
    }

    /// `POTLUCK_QUICK_CONNECT_APPROVE`: approves a Quick Connect code as a
    /// dev-server account would from another device, after a pause for a
    /// picture of the code.
    func approveQuickConnectIfAsked(_ request: RemoteConnection.QuickConnectRequest) {
        let environment = ProcessInfo.processInfo.environment
        guard let login = environment["POTLUCK_QUICK_CONNECT_APPROVE"] else { return }
        let parts = login.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else {
            Log.app("POTLUCK_QUICK_CONNECT_APPROVE: cannot read it (want name:password)")
            return
        }
        let delay = environment["POTLUCK_QUICK_CONNECT_APPROVE_DELAY"].flatMap(Double.init) ?? 8
        Task {
            try? await Task.sleep(for: .seconds(delay))
            // A store of its own, kept in memory: the approving sign-in is
            // "another device", never saved with the app's logins.
            let approver = RemoteStore(credentials: InMemoryCredentialStore(), identity: ClientIdentity(deviceName: "approver"))
            do {
                let remote = try await approver.signIn(address: request.address, username: parts[0], password: parts[1])
                try await approver.connection(for: remote.id).approveQuickConnect(code: request.code)
                try? await approver.signOut(remote.id)
                Log.app("POTLUCK_QUICK_CONNECT_APPROVE: approved")
            } catch {
                Log.app("POTLUCK_QUICK_CONNECT_APPROVE: could not approve: \(error)")
            }
        }
    }

    private func openBrowsePage(_ wanted: String) async {
        // Wait for the catalog.
        for _ in 0 ..< 240 where index == nil {
            try? await Task.sleep(for: .milliseconds(250))
        }
        let (kind, name) = wanted.firstIndex(of: ":").map {
            (String(wanted[..<$0]), String(wanted[wanted.index(after: $0)...]))
        } ?? (wanted, "")
        if kind == "collection" {
            // The first catalog may be an empty one, before a server has
            // answered: wait for the collection itself.
            for _ in 0 ..< 240 {
                if browse.collections.contains(where: { $0.displayName.localizedCaseInsensitiveContains(name) }) { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        let route: Route? = switch kind {
        case "genre": .genre(name)
        case "person": .person(name)
        case "collection": browse.collections
            .first { $0.displayName.localizedCaseInsensitiveContains(name) }
            .map { .collection($0.id) }
        case "genres": .genres
        case "collections": .collections
        case "recentlyAdded": .recentlyAdded
        case "newEpisodes": .newEpisodes
        default: nil
        }
        if let route { path.append(route) } else { Log.app("POTLUCK_BROWSE: cannot open it") }
    }

    /// `POTLUCK_START` and `POTLUCK_PLAYLIST_SKIP`, for every entry of a
    /// playlist played: read once.
    static let playlistStart: Double? = ProcessInfo.processInfo.environment["POTLUCK_OPEN_PLAYLIST"] == nil
        ? nil : ProcessInfo.processInfo.environment["POTLUCK_START"].flatMap(Double.init)
    static let playlistSkip: Double? = ProcessInfo.processInfo.environment["POTLUCK_PLAYLIST_SKIP"].flatMap(Double.init)
    /// `POTLUCK_SHUFFLE_SEED`, also for Shuffle from Here.
    static let shuffleSeed = ProcessInfo.processInfo.environment["POTLUCK_SHUFFLE_SEED"].flatMap(UInt64.init)
    static let opensPlaylistMenu = ProcessInfo.processInfo.environment["POTLUCK_PLAYLIST_MENU"] != nil

    /// Where a playlist's entry starts when `POTLUCK_START` asks: a negative
    /// time counts from the end.
    static func playlistStart(for entry: PlaylistEntry) -> TimeInterval? {
        guard let start = playlistStart else { return nil }
        guard start < 0 else { return start }
        let length: TimeInterval? = switch entry {
        case let .film(film): film.nearestCopy?.runtime ?? film.movie.runtime
        case let .episode(episode, _): episode.nearestCopy?.runtime ?? episode.episode.runtime
        }
        return max(0, (length ?? 0) + start)
    }

    /// `POTLUCK_PLAYLIST`: makes the playlist, or finds it, and adds the
    /// titles named once each is listed.
    private func makePlaylistAtLaunch(_ parts: [String]) async {
        guard let name = parts.first, !name.isEmpty else {
            Log.app("POTLUCK_PLAYLIST: cannot read it (want <name>;<title>;<title>)")
            return
        }
        let found = await playlistsStore.snapshot.playlists.first { $0.name == name }?.id
        let id: PlaylistID
        if let found { id = found } else { id = await playlistsStore.create(named: name) }
        var left = Array(parts.dropFirst())
        for _ in 0 ..< 120 where !left.isEmpty {
            // In the order given, whichever server lists its titles first.
            while let part = left.first, let ids = launchItemIDs(part) {
                await playlistsStore.add(ids, to: id)
                left.removeFirst()
            }
            if !left.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
        }
        // One is on no server: the rest go in without it.
        for ids in left.compactMap(launchItemIDs) { await playlistsStore.add(ids, to: id) }
        left.removeAll { launchItemIDs($0) != nil }
        if !left.isEmpty { Log.app("POTLUCK_PLAYLIST: \(left.count) with no film or show matching") }
        // The snapshot reaches the screens through the store's updates.
        try? await Task.sleep(for: .milliseconds(200))
    }

    /// The names of the title a launch request part names, once listed.
    private func launchItemIDs(_ part: String) -> [PlaylistItemID]? {
        let pieces = part.split(separator: "@", maxSplits: 1).map(String.init)
        guard let wanted = pieces.first else { return nil }
        if pieces.count == 2 {
            guard let show = showEntries.first(where: { $0.show.title.localizedCaseInsensitiveContains(wanted) })
            else { return nil }
            let which = pieces[1].lowercased()
            if let number = EpisodeNumber(which), let episode = show.episode(number) {
                return show.show.playlistItemIDs(episode: episode.episode)
            }
            if which.hasPrefix("s"), let season = Int(which.dropFirst()) {
                return show.show.playlistItemIDs(season: season)
            }
            return nil
        }
        if let film = entries.first(where: { $0.movie.title.localizedCaseInsensitiveContains(wanted) }) {
            return film.movie.playlistItemIDs
        }
        return showEntries.first { $0.show.title.localizedCaseInsensitiveContains(wanted) }?.show.playlistItemIDs
    }

    /// `POTLUCK_OPEN_PLAYLIST`: opens the playlist's page and, with
    /// `POTLUCK_AUTOPLAY`, plays it once something in it can be played.
    private func openPlaylist(named wanted: String, environment: [String: String]) async {
        let autoplay = environment["POTLUCK_AUTOPLAY"] != nil
        let shuffled = environment["POTLUCK_SHUFFLE"] == "1"
        let seed = Self.shuffleSeed
        var opened = false
        for _ in 0 ..< 120 {
            if let playlist = playlists.playlists.first(where: { $0.name.localizedCaseInsensitiveContains(wanted) }) {
                if !opened {
                    #if !os(tvOS)
                    if hasPlaylistsTab { tab = .playlists }
                    #endif
                    // The tab's navigation must be on screen to take a page.
                    try? await Task.sleep(for: .milliseconds(800))
                    path = [.playlist(playlist.id)]
                    opened = true
                }
                if !autoplay { return }
                if canPlay(playlist.id) {
                    pretendAirPlayIfAsked(environment, atStart: true)
                    playPlaylist(playlist.id, shuffled: shuffled, seed: seed)
                    pretendAirPlayIfAsked(environment, atStart: false)
                    await seekIfAsked(environment)
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.app("POTLUCK_OPEN_PLAYLIST: no playlist matches, or nothing in it is playable")
    }

    #if !os(tvOS)
    /// The sidebar has a Playlists tab; the iPhone's tab bar does not.
    private var hasPlaylistsTab: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }
    #endif

    private func addFavourites(named names: [String]) async {
        var left = names
        // Wait for each title to be listed.
        for _ in 0 ..< 120 where !left.isEmpty {
            for name in left {
                if let film = entries.first(where: { $0.movie.title.localizedCaseInsensitiveContains(name) }) {
                    await favourites.setFavourite(true, for: film.movie)
                } else if let show = showEntries.first(where: { $0.show.title.localizedCaseInsensitiveContains(name) }) {
                    await favourites.setFavourite(true, for: show.show)
                } else {
                    continue
                }
                left.removeAll { $0 == name }
            }
            if !left.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
        }
        if !left.isEmpty { Log.app("POTLUCK_FAVOURITE: \(left.count) with no film or show matching") }
    }

    /// `POTLUCK_AIRPLAY` and `POTLUCK_AIRPLAY_AT`, before playback starts
    /// (`atStart`) and after.
    func pretendAirPlayIfAsked(_ environment: [String: String], atStart: Bool) {
        #if !os(tvOS)
        guard let name = environment["POTLUCK_AIRPLAY"] else { return }
        let times = (environment["POTLUCK_AIRPLAY_AT"] ?? "").split(separator: ":").compactMap { Double($0) }
        if atStart {
            if times.isEmpty {
                Log.playback("POTLUCK_AIRPLAY: pretending an AirPlay device is chosen")
                AirPlay.shared.pretend(name)
            }
            return
        }
        guard let on = times.first else { return }
        Task {
            try? await Task.sleep(for: .seconds(on))
            Log.playback("POTLUCK_AIRPLAY_AT: pretending an AirPlay device was chosen")
            AirPlay.shared.pretend(name)
            guard times.count > 1, times[1] > on else { return }
            try? await Task.sleep(for: .seconds(times[1] - on))
            Log.playback("POTLUCK_AIRPLAY_AT: pretending the AirPlay device was let go of")
            AirPlay.shared.pretend(nil)
        }
        #endif
    }

    private func seekIfAsked(_ environment: [String: String]) async {
        await applyPlayerRequests(environment)
        for change in (environment["POTLUCK_QUALITY_AT"] ?? "").split(separator: ",") {
            let parts = change.split(separator: ":", maxSplits: 1)
            if parts.count == 2, let seconds = Double(parts[0]), let choice = QualityChoice(name: String(parts[1])) {
                Task {
                    try? await Task.sleep(for: .seconds(seconds))
                    Log.playback("POTLUCK_QUALITY_AT: changing to \(choice.level?.logName ?? "automatic")")
                    playback?.setQuality(choice, remembers: false)
                }
            } else {
                Log.playback("POTLUCK_QUALITY_AT: cannot read it (want seconds:level, as 15:original or 15:3mbps,30:audio)")
            }
        }
        for press in (environment["POTLUCK_PRESS"] ?? "").split(separator: ",") {
            let parts = press.split(separator: ":", maxSplits: 1)
            if parts.count == 2, let seconds = Double(parts[0]), ["next", "previous"].contains(parts[1]) {
                let next = parts[1] == "next"
                Task {
                    try? await Task.sleep(for: .seconds(seconds))
                    Log.playback("POTLUCK_PRESS: pressing \(next ? "Next" : "Previous")")
                    if next { playback?.skipToNext() } else { playback?.skipToPrevious() }
                }
            } else {
                Log.playback("POTLUCK_PRESS: cannot read it (want seconds:next or seconds:previous, joined by ,)")
            }
        }
        rehearseSystemPauses(environment)
        let seek = (environment["POTLUCK_SEEK"] ?? "").split(separator: ":").compactMap { Double($0) }
        guard seek.count == 2 else { return }
        try? await Task.sleep(for: .seconds(seek[0]))
        Log.playback("POTLUCK_SEEK: seeking to \(Duration.seconds(seek[1]).formattedAsTime)")
        playback?.seek(to: .seconds(seek[1]))
    }

    /// `POTLUCK_SYSTEM_PAUSE`.
    private func rehearseSystemPauses(_ environment: [String: String]) {
        #if os(iOS)
        for request in (environment["POTLUCK_SYSTEM_PAUSE"] ?? "").split(separator: ",") {
            let parts = request.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let seconds = Double(parts[0]) else {
                Log.playback("POTLUCK_SYSTEM_PAUSE: cannot read it (want seconds:unplug, joined by ,)")
                continue
            }
            let kind = String(parts[1])
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                Self.rehearseSystemPause(kind)
            }
        }
        #endif
    }

    #if os(iOS)
    private static func rehearseSystemPause(_ kind: String) {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        func interruption(_ type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions = []) {
            center.post(name: AVAudioSession.interruptionNotification, object: session, userInfo: [
                AVAudioSessionInterruptionTypeKey: type.rawValue, AVAudioSessionInterruptionOptionKey: options.rawValue,
            ])
        }
        var stopped = 0
        switch kind {
        case "unplug":
            stopped = SystemPauseRehearsal.shared.stopTheSound()
            center.post(name: AVAudioSession.routeChangeNotification, object: session, userInfo: [
                AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue,
            ])
        case "interrupt":
            stopped = SystemPauseRehearsal.shared.stopTheSound()
            interruption(.began)
        case "interruptionEnds": interruption(.ended, options: .shouldResume)
        case "interruptionEndsForGood": interruption(.ended)
        case "halt": stopped = SystemPauseRehearsal.shared.stopTheSound()
        default:
            Log.playback("POTLUCK_SYSTEM_PAUSE: no such kind")
            return
        }
        Log.playback("POTLUCK_SYSTEM_PAUSE: \(kind), \(stopped) stopped")
    }
    #endif

    private func applyPlayerRequests(_ environment: [String: String]) async {
        guard let playback else { return }
        if let path = environment["POTLUCK_FRAME_SHOT"] {
            let delays = (environment["POTLUCK_FRAME_SHOT_DELAY"] ?? "10").split(separator: ",").compactMap { Double($0) }
            Task {
                var waited = 0.0
                for (index, delay) in delays.enumerated() {
                    try? await Task.sleep(for: .seconds(max(0, delay - waited)))
                    waited = max(waited, delay)
                    var url = URL(fileURLWithPath: path)
                    if index > 0 {
                        url = url.deletingLastPathComponent()
                            .appending(path: url.deletingPathExtension().lastPathComponent + "-\(index + 1)")
                            .appendingPathExtension("png")
                    }
                    let saved = await (playback.player as? FrameSavingPlayer)?.saveFrame(to: url) ?? false
                    Log.playback("POTLUCK_FRAME_SHOT: \(saved ? "saved" : "not saved")")
                }
            }
        }
        if let rate = environment["POTLUCK_RATE"].flatMap(Double.init) { playback.setRate(rate) }
        if let volume = environment["POTLUCK_VOLUME"].flatMap(Int.init) {
            if PlaybackSettings.volumes.contains(volume) {
                playback.setVolume(volume, remembers: false)
            } else {
                Log.app("POTLUCK_VOLUME: want 100, 50, 25 or 10")
            }
        }
        if let night = environment["POTLUCK_NIGHT"] { playback.setNightMode(night == "1", remembers: false) }
        if let sleep = environment["POTLUCK_SLEEP"] {
            if sleep == "end" {
                playback.setSleepTimer(.endOfItem)
            } else if let minutes = Double(sleep) {
                playback.setSleepTimer(.at(.now + .seconds(minutes * 60)))
            }
            Log.playback("POTLUCK_SLEEP: sleep timer \(sleep)")
        }
        if let chapter = environment["POTLUCK_CHAPTER"].flatMap(Int.init) {
            Task {
                for _ in 0 ..< 120 where playback.chapters.isEmpty {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                Log.playback("POTLUCK_CHAPTER: jumping to chapter \(chapter) of \(playback.chapters.count)")
                playback.jump(toChapter: chapter - 1)
            }
        }
    }

    private func openShow(named wanted: String, environment: [String: String]) async {
        let autoplay = environment["POTLUCK_AUTOPLAY"] != nil
        let number = environment["POTLUCK_EPISODE"].flatMap { EpisodeNumber($0.lowercased()) }
        if environment["POTLUCK_EPISODE"] != nil, number == nil {
            Log.app("POTLUCK_EPISODE: cannot read it (want s1e3)")
        }
        var opened = false
        // Wait for the show to be listed, then (to play) for the episode to
        // be playable.
        for _ in 0 ..< 120 {
            if let show = showEntries.first(where: { $0.show.title.localizedCaseInsensitiveContains(wanted) }) {
                if !opened {
                    section = .shows
                    path = [.show(show.id)]
                    opened = true
                    let watched = (environment["POTLUCK_WATCHED"] ?? "").split(separator: ",")
                        .compactMap { EpisodeNumber($0.lowercased()) }
                        .compactMap { show.episode($0)?.id }
                    if !watched.isEmpty {
                        await history.setPlayed(true, for: watched)
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
                if !autoplay { return }
                let episode = number.map { show.episode($0) } ?? nextEpisode(in: show)?.episode
                if let episode, episode.isPlayable {
                    var start = environment["POTLUCK_START"].flatMap(Double.init)
                    if let asked = start, asked < 0 {
                        let length = episode.nearestCopy?.runtime ?? episode.episode.runtime
                        start = max(0, (length ?? 0) + asked)
                    }
                    SystemPauseRehearsal.shared.prepare()
                    pretendAirPlayIfAsked(environment, atStart: true)
                    play(episode, of: show, startAt: start)
                    pretendAirPlayIfAsked(environment, atStart: false)
                    await seekIfAsked(environment)
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.app("POTLUCK_OPEN_SHOW: no show matches, or its episode is not playable")
    }
}
#endif
