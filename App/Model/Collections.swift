// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import WatchHistory

/// Collections, as their pages use them: played, summed up and marked from
/// the app's own history.
extension AppModel {
    /// How much of a collection was watched, and the film to play next.
    func summary(of collection: LibraryIndex.Collection) -> CollectionSummary {
        CollectionSummary(of: collection.movies) { self.watchEntry(for: $0) }
    }

    func setPlayed(_ isPlayed: Bool, for films: [LibraryEntry]) {
        let ids = films.map(\.id)
        Task {
            await history.setPlayed(isPlayed, for: ids)
            await syncHistory()
        }
    }

    /// Plays a film of a collection, and on through the collection's films
    /// in its order.
    func play(_ entry: LibraryEntry, in collection: LibraryIndex.Collection, fromBeginning: Bool = false) {
        guard entry.isPlayable, makeWay(for: .film(entry), fromBeginning: fromBeginning) else { return }
        let position = fromBeginning ? 0 : resumePosition(for: entry.movie)
        begin(.film(entry), at: position, sitting: sitting(for: entry, in: collection))
    }

    /// Plays a collection's films shuffled once, from the first that can be
    /// played.
    func shuffle(_ collection: LibraryIndex.Collection) {
        guard playback == nil || isPlayerMini else { return }
        let seed = UInt64.random(in: 0 ... .max)
        let queue = PlaybackQueue(collection: collection, shuffledWith: seed)
        let step = queue.step(after: nil, current: playlistCatalog.current)
        guard let index = step.next, let entry = step.entry else {
            Log.playback("Nothing in the collection can be played now")
            return
        }
        Log.playback("Playing a collection of \(queue.entries.count), shuffled, from entry \(index + 1)")
        let position = startPosition(for: entry)
        guard makeWay() else { return }
        begin(
            entry, at: position,
            sitting: PlaybackSitting(source: .collection(collection.id), queue: queue, index: index, seed: seed)
        )
    }

    /// The film's place in the collection's films; nil when it is the only
    /// one, which plays alone.
    func sitting(for entry: LibraryEntry, in collection: LibraryIndex.Collection) -> PlaybackSitting? {
        let queue = PlaybackQueue(collection: collection)
        guard queue.entries.count > 1, let index = queue.index(of: .film(entry)) else { return nil }
        Log.playback("Playing film \(index + 1) of a collection of \(queue.entries.count)")
        return PlaybackSitting(source: .collection(collection.id), queue: queue, index: index)
    }
}

extension CollectionSummary {
    /// `3 films · 2 hr 10 min · 1 of 3 watched`.
    var facts: [String] {
        guard filmCount > 0 else { return [] }
        var facts = [filmCount == 1 ? "1 film" : "\(filmCount) films"]
        if totalRuntime > 0 { facts.append((unknownRuntimes > 0 ? "over " : "") + totalRuntime.formattedAsLength) }
        if playableCount > 0, playableCount < filmCount { facts.append("\(playableCount) available now") }
        if isWatched {
            facts.append("Watched")
        } else if watchedCount > 0 {
            facts.append("\(watchedCount) of \(filmCount) watched")
        }
        return facts
    }
}

extension CollectionSummary.Next {
    /// The Play button's label: `Resume 2: <title>`.
    var buttonTitle: String {
        let name = "\(number): \(film.movie.title)"
        return switch kind {
        case .resume: "Resume \(name)"
        case .play: "Play \(name)"
        case .again: "Play Again from \(name)"
        }
    }
}
