// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Merging
import WatchHistory

/// An ordered list being played in one sitting of the player: a playlist
/// (in order or shuffled once), a show's episodes, or a collection's films.
/// Next and Previous, and the countdown at the end of each entry, go
/// through its queue. A lone film has none.
struct PlaybackSitting: Equatable {
    enum Source: Equatable {
        case playlist(PlaylistID, shuffled: Bool)
        case show(ShowID)
        case collection(CollectionID)
    }

    let source: Source
    let queue: PlaybackQueue
    /// The entry playing now.
    let index: Int
    /// History IDs played in this sitting by a file opened as another
    /// entry (a file of several episodes), so that they are not played
    /// again. An entry played as itself is not in it: Previous may go back
    /// to it, and Next on again.
    var covered: Set<MovieID> = []
    /// What a shuffled list was shuffled with, to make its order again.
    var seed: UInt64?
    /// The playlist's row it was played from, to make its order again.
    var from: PlaylistItemID?
    /// What a playlist shuffled from that row started with.
    var first: MovieID?
    /// The person asked for this very entry, with Previous or by playing
    /// one brought back at launch: it is not skipped for not starting.
    var isByHand = false

    /// The sitting at the entry `index`, once `entry`, playing now, has
    /// played `ids`.
    func moving(to index: Int, from entry: PlaylistEntry, having ids: [MovieID], byHand: Bool = false) -> PlaybackSitting {
        let own = Set(entry.allIDs)
        return PlaybackSitting(
            source: source, queue: queue, index: index, covered: covered.union(ids.filter { !own.contains($0) }),
            seed: seed, from: from, first: first, isByHand: byHand
        )
    }

    /// The same sitting with its queue made again: a show's from the show
    /// as the catalog has it now, so episodes that arrived meanwhile are
    /// in it. `entry` is what plays now.
    func refreshed(show: ShowEntry?, playing entry: PlaylistEntry) -> PlaybackSitting {
        guard case .show = source, let show else { return self }
        let queue = PlaybackQueue(show: show)
        guard let index = queue.index(of: entry) else { return self }
        return PlaybackSitting(source: source, queue: queue, index: index, covered: covered, seed: seed, isByHand: isByHand)
    }

    var isPlaylist: Bool {
        if case .playlist = source { true } else { false }
    }

    var isShow: Bool {
        if case .show = source { true } else { false }
    }

    /// What the list is called in messages: "the playlist".
    var listName: String {
        switch source {
        case .playlist: "the playlist"
        case .show: "the show"
        case .collection: "the collection"
        }
    }

    /// A word for one of its entries.
    var entryName: String {
        switch source {
        case .playlist: "title"
        case .show: "episode"
        case .collection: "film"
        }
    }
}

extension PlaybackModel {
    /// The heading of the card that counts down into the next entry.
    var upNextTitle: String {
        switch sitting?.source {
        case .playlist: "Up Next in the Playlist"
        case .collection: "Up Next in the Collection"
        case .show, nil: "Up Next"
        }
    }
}
