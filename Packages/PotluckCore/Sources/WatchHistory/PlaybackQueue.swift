// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import CatalogCache
import Merging

/// One thing a playlist plays: a film or an episode, with where it can be
/// played now.
public enum PlaylistEntry: Sendable, Equatable, Identifiable {
    case film(LibraryEntry)
    case episode(EpisodeEntry, of: ShowEntry)

    /// The ID its history is saved under.
    public var id: MovieID {
        switch self {
        case let .film(entry): entry.id
        case let .episode(entry, _): entry.id
        }
    }

    /// Every ID its history may be under.
    public var allIDs: [MovieID] {
        switch self {
        case let .film(entry): entry.movie.allIDs
        case let .episode(entry, _): entry.episode.allIDs
        }
    }

    public var isPlayable: Bool {
        switch self {
        case let .film(entry): entry.isPlayable
        case let .episode(entry, _): entry.isPlayable
        }
    }
}

/// A title of a playlist as the catalog has it now.
public enum PlaylistRow: Sendable, Equatable, Identifiable {
    case film(LibraryEntry, item: PlaylistItemID)
    case show(ShowEntry, item: PlaylistItemID)
    case season(SeasonEntry, of: ShowEntry, item: PlaylistItemID)
    case episode(EpisodeEntry, of: ShowEntry, item: PlaylistItemID)
    /// No server has the title now, or this build cannot read the item.
    case missing(PlaylistItemID)

    /// The item it was saved as.
    public var item: PlaylistItemID {
        switch self {
        case let .film(_, item), let .show(_, item), let .season(_, _, item), let .episode(_, _, item),
             let .missing(item): item
        }
    }

    public var id: PlaylistItemID { item }

    /// False when it is to be shown greyed out: nothing of it can be played
    /// now.
    public var isPlayable: Bool {
        switch self {
        case let .film(entry, _): entry.isPlayable
        case let .show(show, _): show.regularEpisodes.contains(where: \.isPlayable)
        case let .season(season, _, _): season.isPlayable
        case let .episode(entry, _, _): entry.isPlayable
        case .missing: false
        }
    }

    /// What it plays, in order: a film, every episode of a show outside
    /// the specials, every episode of a season, or one episode.
    public var entries: [PlaylistEntry] {
        switch self {
        case let .film(entry, _): [.film(entry)]
        case let .show(show, _): show.regularEpisodes.map { .episode($0, of: show) }
        case let .season(season, show, _): season.episodes.map { .episode($0, of: show) }
        case let .episode(entry, show, _): [.episode(entry, of: show)]
        case .missing: []
        }
    }

    /// Names the title whatever ID it was saved under, so one title saved
    /// twice under two of its IDs is shown once.
    var titleKey: String {
        switch self {
        case let .film(entry, _): "film/\(entry.id)"
        case let .show(show, _): "show/\(show.id)"
        case let .season(season, show, _): "season/\(show.id)/\(season.number)"
        case let .episode(entry, _, _): "episode/\(entry.id)"
        case let .missing(item): "missing/\(item)"
        }
    }
}

/// The catalog as playlists look titles up in it: every film and show by
/// each of its IDs. Made once per catalog.
public struct PlaylistCatalog: Sendable {
    private let films: [MovieID: LibraryEntry]
    private let shows: [ShowID: ShowEntry]

    public init(films: [LibraryEntry], shows: [ShowEntry]) {
        var byFilm: [MovieID: LibraryEntry] = [:]
        for entry in films {
            for id in entry.movie.allIDs where byFilm[id] == nil { byFilm[id] = entry }
        }
        var byShow: [ShowID: ShowEntry] = [:]
        for entry in shows {
            for id in entry.show.allIDs where byShow[id] == nil { byShow[id] = entry }
        }
        self.films = byFilm
        self.shows = byShow
    }

    public func film(_ id: MovieID) -> LibraryEntry? { films[id] }
    public func show(_ id: ShowID) -> ShowEntry? { shows[id] }

    /// The film or episode known by one of `ids`.
    public func entry(for ids: [MovieID]) -> PlaylistEntry? {
        for id in ids {
            if let film = films[id] { return .film(film) }
            if let (show, number) = id.episode, let entry = shows[show], let episode = entry.episode(number) {
                return .episode(episode, of: entry)
            }
        }
        return nil
    }

    /// The title an item names, as the catalog has it now.
    public func row(for item: PlaylistItemID) -> PlaylistRow {
        switch item.kind {
        case let .film(id):
            if let entry = films[id] { return .film(entry, item: item) }
        case let .show(id):
            if let show = shows[id] { return .show(show, item: item) }
        case let .season(number, id):
            if let show = shows[id], let season = show.season(number) { return .season(season, of: show, item: item) }
        case let .episode(number, id):
            if let show = shows[id], let episode = show.episode(number) { return .episode(episode, of: show, item: item) }
        case nil:
            break
        }
        return .missing(item)
    }

    /// The rows of a playlist, in its order, each title once.
    public func rows(for items: [PlaylistItemID]) -> [PlaylistRow] {
        var seen: Set<String> = []
        return items.map(row(for:)).filter { seen.insert($0.titleKey).inserted }
    }

    /// The entry as it is now: its availability changes as servers come
    /// and go. Nil when the catalog no longer has it.
    public func current(_ entry: PlaylistEntry) -> PlaylistEntry? {
        switch entry {
        case let .film(film):
            return films[film.id].map(PlaylistEntry.film)
        case let .episode(episode, show):
            guard let show = shows[show.id], let fresh = show.episode(for: episode.id) else { return nil }
            return .episode(fresh, of: show)
        }
    }
}

/// What one sitting in the player goes through, in order, and how it goes
/// on from one entry to the next and back: a playlist (in order or
/// shuffled), a show's episodes, or a collection's films.
public struct PlaybackQueue: Sendable, Equatable {
    /// Every film and episode, each once, in the order they play.
    public let entries: [PlaylistEntry]

    /// How far into an entry Previous goes back to its start rather than
    /// to the entry before it.
    public static let previousRestartsAfter: Duration = .seconds(5)

    /// The playlist's rows flattened in their order. A film or episode
    /// that comes twice (a show and one of its episodes) plays the first
    /// time only.
    public init(rows: [PlaylistRow]) {
        var seen: Set<MovieID> = []
        entries = rows.flatMap(\.entries).filter { seen.insert($0.id).inserted }
    }

    /// The same, shuffled once with `seed`: the same seed gives the same
    /// order on every device and every run.
    public init(rows: [PlaylistRow], shuffledWith seed: UInt64) {
        var generator = SeededGenerator(seed: seed)
        entries = PlaybackQueue(rows: rows).entries.shuffled(using: &generator)
    }

    public init(entries: [PlaylistEntry]) {
        self.entries = entries
    }

    /// A show's episodes in order, as the next-episode rules have them:
    /// every numbered episode outside the specials, across seasons.
    public init(show: ShowEntry) {
        entries = show.regularEpisodes.map { .episode($0, of: show) }
    }

    /// A collection's films, in the collection's order.
    public init(collection: LibraryIndex.Collection) {
        var seen: Set<MovieID> = []
        entries = collection.movies.map(PlaylistEntry.film).filter { seen.insert($0.id).inserted }
    }

    /// The same, shuffled once with `seed`, as a playlist is.
    public init(collection: LibraryIndex.Collection, shuffledWith seed: UInt64) {
        var generator = SeededGenerator(seed: seed)
        entries = PlaybackQueue(collection: collection).entries.shuffled(using: &generator)
    }

    /// Where `entry` is, looked up under any of its IDs.
    public func index(of entry: PlaylistEntry) -> Int? {
        let ids = Set(entry.allIDs)
        return entries.firstIndex { $0.id == entry.id } ?? entries.firstIndex { $0.allIDs.contains(where: ids.contains) }
    }

    /// Where to go on to after the entry at `index` (nil to start).
    public struct Step: Sendable, Equatable {
        /// The index of the entry to play, nil when nothing that follows
        /// can be played.
        public var next: Int?
        /// The entry as it is now.
        public var entry: PlaylistEntry?
        /// Entries stepped over on the way because nothing of them can be
        /// played now, in order. With no `next`, everything that follows.
        public var skipped: [PlaylistEntry]
    }

    /// The first entry after `index` that can be played now. `covered`
    /// holds the history IDs already played in this sitting: an episode in
    /// a file played earlier (a file of several episodes) is passed over
    /// without counting as skipped. `current` gives an entry's state now;
    /// nil counts as not playable.
    public func step(
        after index: Int?, covered: Set<MovieID> = [], current: (PlaylistEntry) -> PlaylistEntry? = { $0 }
    ) -> Step {
        var skipped: [PlaylistEntry] = []
        let start = index.map { $0 + 1 } ?? 0
        for position in entries.indices where position >= start {
            let entry = entries[position]
            if entry.allIDs.contains(where: covered.contains) { continue }
            if let fresh = current(entry), fresh.isPlayable {
                return Step(next: position, entry: fresh, skipped: skipped)
            }
            skipped.append(current(entry) ?? entry)
        }
        return Step(next: nil, entry: nil, skipped: skipped)
    }
}

extension PlaybackQueue {
    /// True when anything comes after the entry at `index`, playable now
    /// or not, leaving out what `covered` has played already.
    public func hasEntry(after index: Int, covered: Set<MovieID> = []) -> Bool {
        entries.indices.contains { $0 > index && !entries[$0].allIDs.contains(where: covered.contains) }
    }

    /// True when anything comes before the entry at `index`, leaving out
    /// what is in the file playing now (`playing`).
    public func hasEntry(before index: Int, playing: Set<MovieID> = []) -> Bool {
        entries.indices.contains { $0 < index && !entries[$0].allIDs.contains(where: playing.contains) }
    }

    /// The nearest entry before `index` that can be played now. `playing`
    /// holds the history IDs of the file playing now, whose other episodes
    /// are passed over. `skipped` lists what was stepped over, nearest
    /// first; with no `next`, everything before.
    public func step(
        before index: Int, playing: Set<MovieID> = [], current: (PlaylistEntry) -> PlaylistEntry? = { $0 }
    ) -> Step {
        var skipped: [PlaylistEntry] = []
        for position in entries.indices.reversed() where position < index {
            let entry = entries[position]
            if entry.allIDs.contains(where: playing.contains) { continue }
            if let fresh = current(entry), fresh.isPlayable {
                return Step(next: position, entry: fresh, skipped: skipped)
            }
            skipped.append(current(entry) ?? entry)
        }
        return Step(next: nil, entry: nil, skipped: skipped)
    }

    /// What Previous does, `position` into the entry at `index`.
    public enum Back: Sendable, Equatable {
        /// Back to the start of the entry playing.
        case restart
        /// To the entry at `index`.
        case entry(Int, PlaylistEntry)
        /// Nothing before it can be played now; `skipped` is what there is,
        /// nearest first. Empty at the first entry.
        case none(skipped: [PlaylistEntry])
    }

    /// The usual rule of a media player: more than
    /// `previousRestartsAfter` into the entry, back to its start; else the
    /// entry before.
    public func back(
        from index: Int, at position: Duration, playing: Set<MovieID> = [],
        current: (PlaylistEntry) -> PlaylistEntry? = { $0 }
    ) -> Back {
        if position > Self.previousRestartsAfter { return .restart }
        let step = step(before: index, playing: playing, current: current)
        if let next = step.next, let entry = step.entry { return .entry(next, entry) }
        return .none(skipped: step.skipped)
    }
}

/// SplitMix64: small, fast and the same everywhere, which is all a shuffle
/// that must repeat needs.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
