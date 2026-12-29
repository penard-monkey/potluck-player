// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import WatchHistory

/// What was open in the player when the app was closed, or ended by the
/// system, comes back at the next launch: paused at its place, full or in
/// the corner as it was. It is kept in a file of this device's own
/// (`OpenPlayback`), never synced. Not on the Apple TV.
extension AppModel {
    private static var openPlaybackFile: URL { dataDirectory().appending(path: "open-playback.json") }

    /// How often the place is saved while playing: what a force quit loses.
    private static let savesEvery: Duration = .seconds(2)

    /// Notes what `model` plays and where it has got to; at most every few
    /// seconds unless `now`.
    func keepOpenPlayback(_ model: PlaybackModel, now: Bool = true) {
        #if !os(tvOS)
        guard playback === model, model.phase != .ended else { return }
        if !now, let last = openPlaybackSaved, ContinuousClock.now - last < Self.savesEvery { return }
        openPlaybackSaved = .now
        let list: OpenPlayback.List? = switch model.sitting?.source {
        case .show: .show
        case let .collection(id): .collection(id, seed: model.sitting?.seed)
        case let .playlist(id, _): .playlist(id, seed: model.sitting?.seed, from: model.sitting?.from, first: model.sitting?.first)
        case nil: nil
        }
        let open = OpenPlayback(model.item, list: list, position: model.position.inSeconds, isMini: isPlayerMini, version: model.namedVersion)
        do { try open.save(to: Self.openPlaybackFile) } catch { Log.app("What is open could not be noted") }
        #endif
    }

    /// Closed, or played to its end: it does not come back.
    func forgetOpenPlayback() {
        #if !os(tvOS)
        openPlaybackSaved = nil
        try? FileManager.default.removeItem(at: Self.openPlaybackFile)
        #endif
    }

    #if !os(tvOS)
    /// At launch: waits a little for the title to be there and playable, and
    /// shows it paused. If it is not (its server is offline, the title is
    /// gone), the app has opened as usual, and it may come back another time.
    func bringBackOpenPlayback() async {
        #if DEBUG
        guard Self.mayBringBack else { return }
        #endif
        guard let open = OpenPlayback.load(from: Self.openPlaybackFile) else { return }
        for _ in 0 ..< 40 {
            // Something else was started meanwhile.
            guard playback == nil else { return }
            if hasLoadedLibrary, downloads.hasLoaded, let entry = open.entry(in: playlistCatalog) ?? downloadedEntry(of: open),
               entry.isPlayable {
                guard let place = open.place(given: watchEntry(for: entry.allIDs)) else {
                    forgetOpenPlayback()
                    return
                }
                // Not over a page the person has gone to already.
                let isElsewhere = tab != .home || !path.isEmpty || showsServers || showsAbout
                Log.app("Back from the last time, paused at \(Duration.seconds(place).formattedAsTime)")
                bringBack(entry, version: open.version, at: place, sitting: sitting(of: open, at: entry), mini: open.isMini || isElsewhere)
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.app("What was open the last time cannot be played now")
    }

    /// A title no server has any more, from what is downloaded of it.
    private func downloadedEntry(of open: OpenPlayback) -> PlaylistEntry? {
        downloads.versionToPlay(for: [open.titleID]).flatMap(entryOnItsOwn)
    }

    /// The list it was played in, made again from the catalog; nil when the
    /// list no longer has it.
    private func sitting(of open: OpenPlayback, at entry: PlaylistEntry) -> PlaybackSitting? {
        let source: PlaybackSitting.Source
        let queue: PlaybackQueue
        var seed: UInt64?
        var from: PlaylistItemID?
        var first: MovieID?
        switch open.list {
        case nil:
            return nil
        case .show:
            guard case let .episode(_, show) = entry else { return nil }
            (source, queue) = (.show(show.id), PlaybackQueue(show: show))
        case let .collection(id, shuffle):
            guard let collection = index?.collection(id) else { return nil }
            seed = shuffle
            source = .collection(id)
            queue = shuffle.map { PlaybackQueue(collection: collection, shuffledWith: $0) } ?? PlaybackQueue(collection: collection)
        case let .playlist(id, shuffle, row, start):
            let rows = rows(in: id)
            seed = shuffle
            from = row
            first = start
            source = .playlist(id, shuffled: shuffle != nil)
            if let shuffle, let row, let start {
                // Its row gone, what was above it is not known: it plays alone.
                guard let made = PlaybackQueue(rows: rows, from: row, startingWith: start, shuffledWith: shuffle) else { return nil }
                queue = made
            } else {
                queue = shuffle.map { PlaybackQueue(rows: rows, shuffledWith: $0) } ?? PlaybackQueue(rows: rows, from: row)
            }
        }
        return queue.index(of: entry).map {
            PlaybackSitting(source: source, queue: queue, index: $0, seed: seed, from: from, first: first, isByHand: true)
        }
    }
    #endif
}
