// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if DEBUG
import Foundation
import Merging

/// Things a debug build does at launch when asked through its environment,
/// so the app can be driven from a terminal for pictures and checks. With
/// `xcrun simctl launch`, prefix each name with `SIMCTL_CHILD_`.
///
/// - `POTLUCK_DATA_DIR`: keep the app's files in this folder (read in
///   `AppModel`), to start from nothing without touching real data.
/// - `POTLUCK_REMOTES`: remotes to sign in to when missing, as
///   `host:port:name:password` joined by `;`. For the dev servers' throwaway
///   accounts; a real password does not belong in a shell history.
/// - `POTLUCK_SCREEN=servers`: open the servers screen. `=about` opens About &
///   Licences (on the Mac, the sheet the app menu opens).
/// - `POTLUCK_IMPORT=1`: import watch history again from every remote.
/// - `POTLUCK_OPEN`: open the first title whose name contains this.
/// - `POTLUCK_AUTOPLAY=1`: with `POTLUCK_OPEN`, play it once it is playable.
///   `POTLUCK_START` gives the second to start from, in place of the saved
///   position. `POTLUCK_SEEK=15:500` then seeks to second 500 after 15
///   seconds, to reach past what the engine has buffered.
extension AppModel {
    func runLaunchRequests() async {
        let environment = ProcessInfo.processInfo.environment

        if let list = environment["POTLUCK_REMOTES"] {
            let known = await store.remotes
            for item in list.split(separator: ";") {
                let parts = item.split(separator: ":", maxSplits: 3).map(String.init)
                guard parts.count == 4, let port = Int(parts[1]) else {
                    Log.app("POTLUCK_REMOTES: cannot read an entry (want host:port:name:password)")
                    continue
                }
                let isKnown = known.contains {
                    $0.address.host == parts[0] && $0.address.port == port
                        && $0.username.caseInsensitiveCompare(parts[2]) == .orderedSame
                }
                if isKnown { continue }
                do {
                    try await signIn(host: parts[0], port: port, username: parts[2], password: parts[3])
                } catch {
                    Log.app("POTLUCK_REMOTES: could not sign in to \(parts[0]):\(port): \(error)")
                }
            }
        }

        if environment["POTLUCK_SCREEN"] == "servers" { showsServers = true }
        if environment["POTLUCK_SCREEN"] == "about" {
            showsAbout = true
            #if !os(macOS)
            showsServers = true
            #endif
        }
        if environment["POTLUCK_IMPORT"] != nil { await importHistoryAgain() }

        guard let wanted = environment["POTLUCK_OPEN"] else { return }
        let autoplay = environment["POTLUCK_AUTOPLAY"] != nil
        var opened = false
        // Wait for the title to be listed, then (to play) for it to be playable.
        for _ in 0 ..< 120 {
            if let entry = entries.first(where: { $0.movie.title.localizedCaseInsensitiveContains(wanted) }) {
                if !opened {
                    path = [.title(entry.id)]
                    opened = true
                }
                if !autoplay { return }
                if entry.isPlayable {
                    if let start = environment["POTLUCK_START"].flatMap(Double.init) {
                        await history.setPlayed(false, for: entry.movie.id)
                        await history.record(position: start, duration: entry.movie.runtime, for: entry.movie.id)
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                    play(entry)
                    let seek = (environment["POTLUCK_SEEK"] ?? "").split(separator: ":").compactMap { Double($0) }
                    if seek.count == 2 {
                        try? await Task.sleep(for: .seconds(seek[0]))
                        Log.playback("POTLUCK_SEEK: seeking to \(Duration.seconds(seek[1]).formattedAsTime)")
                        playback?.seek(to: .seconds(seek[1]))
                    }
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.app("POTLUCK_OPEN: no title containing \"\(wanted)\"")
    }
}
#endif
