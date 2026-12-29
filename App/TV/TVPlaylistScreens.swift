// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Merging
import SwiftUI
import WatchHistory

// Playlists on the Apple TV: listed and played. They are made and arranged
// on the person's other devices and arrive through iCloud; a held poster
// can still add to one.

/// A playlist's card, opening its page.
struct TVPlaylistLink: View {
    @Environment(AppModel.self) private var app
    let playlist: Playlist

    var body: some View {
        NavigationLink(value: Route.playlist(playlist.id)) {
            TVCardLayout(title: playlist.name, line: app.countLine(of: playlist.id), reason: nil) {
                PlaylistPicture(playlist: playlist.id)
            }
        }
        .buttonStyle(.card)
        .contextMenu {
            Button("Play", systemImage: "play.fill") { app.playPlaylist(playlist.id) }
                .disabled(!app.canPlay(playlist.id))
            Button("Shuffle", systemImage: "shuffle") { app.playPlaylist(playlist.id, shuffled: true) }
                .disabled(!app.canPlay(playlist.id))
        }
    }
}

/// The playlists on the home tab. Nothing is shown when there are none.
struct TVPlaylistsRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let playlists = app.playlists.playlists
        if !playlists.isEmpty {
            TVRow(title: "Playlists", seeAll: playlists.count > BrowseSnapshot.rowLength ? .playlists : nil) {
                ForEach(playlists.prefix(BrowseSnapshot.rowLength)) { playlist in
                    TVPlaylistLink(playlist: playlist).frame(width: TVMetrics.posterWidth)
                }
            }
        }
    }
}

/// Every playlist, in the person's order.
struct TVPlaylistsScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let playlists = app.playlists.playlists
        if playlists.isEmpty {
            ContentUnavailableView(
                "No playlists",
                systemImage: "music.note.list",
                description: Text("Playlists made on your iPhone, iPad or Mac appear here.")
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    TVPageHeader(title: "Playlists")
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 240, maximum: 260), spacing: 48, alignment: .top)],
                        spacing: 56
                    ) {
                        ForEach(playlists) { TVPlaylistLink(playlist: $0) }
                    }
                }
            }
        }
    }
}

/// A playlist's page: Play and Shuffle, then its titles in order, those
/// that cannot be played now greyed out with the reason. Each opens the
/// film's page, or the show's episodes in this playlist; holding one plays
/// the playlist from it on, in order or shuffled, or takes it out.
struct TVPlaylistScreen: View {
    @Environment(AppModel.self) private var app
    let id: PlaylistID

    var body: some View {
        if let playlist = app.playlist(id) {
            let rows = app.rows(in: id)
            let canPlay = rows.contains(where: \.isPlayable)
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    TVPageHeader(title: playlist.name, line: app.countLine(of: id))
                    HStack(spacing: 30) {
                        Button {
                            app.playPlaylist(id)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        // Select held: the sizes to play at until the app quits.
                        .contextMenu { PlayAtItems(titles: []) { app.playPlaylist(id) } }
                        Button {
                            app.playPlaylist(id, shuffled: true)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .contextMenu { PlayAtItems(titles: []) { app.playPlaylist(id, shuffled: true) } }
                    }
                    .disabled(!canPlay)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                    if !rows.isEmpty, !canPlay {
                        Label("Nothing in this playlist can be played now: no server holding it is online.", systemImage: "wifi.slash")
                            .foregroundStyle(.secondary)
                    }
                    if rows.isEmpty {
                        Text("Nothing in it yet. Add to it on your iPhone, iPad or Mac, or hold a poster here.")
                            .foregroundStyle(.secondary)
                    }
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(rows) { row in
                            TVPlaylistRow(row: row, playlist: id)
                        }
                    }
                    .focusSection()
                }
            }
        } else {
            ContentUnavailableView(
                "No longer here",
                systemImage: "music.note.list",
                description: Text("This playlist was deleted on another of your devices.")
            )
        }
    }
}

/// One title of a playlist. It takes the focus whether or not it can be
/// played now, so the list can be scrolled through.
private struct TVPlaylistRow: View {
    @Environment(AppModel.self) private var app
    let row: PlaylistRow
    let playlist: PlaylistID

    var body: some View {
        let reason = app.unavailableReason(of: row)
        Button {
            if let route = row.route(in: playlist) { app.path.append(route) }
        } label: {
            HStack(spacing: 30) {
                PosterImage(title: row.title, systemImage: row.systemImage, sources: app.posterSources(for: row))
                    .frame(width: 100)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .saturation(row.isPlayable ? 1 : 0)
                    .opacity(row.isPlayable ? 1 : 0.45)
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(row.kindLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let reason {
                        Label(reason, systemImage: "wifi.slash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contextMenu {
            if row.isPlayable {
                Button("Play from Here", systemImage: "play") { app.playPlaylist(playlist, from: row.item) }
                Button("Shuffle from Here", systemImage: "shuffle") { app.playPlaylist(playlist, from: row.item, shuffled: true) }
            }
            Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                app.remove(row, from: playlist)
            }
        }
    }
}

/// The episodes of one show that a playlist holds, in the playlist's order.
/// Pressing one plays the playlist on from there.
struct TVPlaylistShowScreen: View {
    @Environment(AppModel.self) private var app
    let playlist: PlaylistID
    let show: ShowID

    var body: some View {
        let episodes = app.rows(in: playlist).episodes(of: show)
        if let entry = episodes.first?.show, let name = app.playlist(playlist)?.name {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    TVPageHeader(
                        title: entry.show.title,
                        line: "\(name) · \(episodes.count == 1 ? "1 episode" : "\(episodes.count) episodes") in this playlist"
                    )
                    Button("Go to Show", systemImage: "tv") { app.path.append(.show(entry.id)) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 440), spacing: 40, alignment: .top)], alignment: .leading, spacing: 48) {
                        ForEach(episodes) { episode in
                            TVEpisodeCard(
                                episode: episode.episode, show: episode.show, isNext: false, playlist: (playlist, episode.item)
                            )
                        }
                    }
                    .focusSection()
                }
            }
        } else {
            ContentUnavailableView(
                "No longer in this playlist",
                systemImage: "tv",
                description: Text("The show's episodes were taken out of it on another of your devices.")
            )
        }
    }
}
