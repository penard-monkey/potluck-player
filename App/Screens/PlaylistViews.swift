// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Merging
import SwiftUI
import WatchHistory

// Playlists' menus, prompts and descriptions, shared by every platform's
// screens.

/// "New Playlist…" asked for from a menu, which cannot hold a prompt of
/// its own: the window shows it (`newPlaylistPrompt()`).
struct NewPlaylistRequest: Identifiable, Equatable {
    let id = UUID()
    /// The title to put in the new playlist, by every name it has; empty
    /// for an empty playlist.
    var adding: [PlaylistItemID] = []
}

/// "Add to Playlist": every playlist, a check on those holding the title
/// (choosing one of those takes it out), and "New Playlist…".
struct AddToPlaylistMenu: View {
    /// Every name of the title, the one to save it under first.
    let ids: [PlaylistItemID]

    var body: some View {
        if !ids.isEmpty {
            Menu {
                AddToPlaylistItems(ids: ids)
            } label: {
                Label("Add to Playlist", systemImage: "text.badge.plus")
            }
        }
    }
}

/// The menu's items, also shown in a list for pictures.
struct AddToPlaylistItems: View {
    @Environment(AppModel.self) private var app
    let ids: [PlaylistItemID]

    var body: some View {
        ForEach(app.playlists.playlists) { playlist in
            let holds = app.playlist(playlist.id, holds: ids)
            Button {
                if holds { app.remove(ids, from: playlist.id) } else { app.add(ids, to: playlist.id) }
            } label: {
                if holds {
                    Label(playlist.name, systemImage: "checkmark")
                } else {
                    Text(playlist.name)
                }
            }
        }
        Button("New Playlist…", systemImage: "plus") {
            app.newPlaylistRequest = NewPlaylistRequest(adding: ids)
        }
    }
}

extension View {
    /// The prompt for a new playlist's name, when one is asked for.
    func newPlaylistPrompt() -> some View {
        modifier(NewPlaylistPrompt())
    }
}

private struct NewPlaylistPrompt: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var name = ""

    func body(content: Content) -> some View {
        @Bindable var app = app
        content.alert(
            "New Playlist",
            isPresented: Binding { app.newPlaylistRequest != nil } set: { if !$0 { app.newPlaylistRequest = nil } },
            presenting: app.newPlaylistRequest
        ) { request in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) { name = "" }
            Button("Make Playlist") {
                app.createPlaylist(named: name, adding: request.adding)
                name = ""
            }
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        } message: { request in
            Text(request.adding.isEmpty ? "Give the playlist a name." : "Give the playlist a name. The title goes in it.")
        }
    }
}

/// The prompt for a playlist's new name.
struct RenamePlaylistPrompt: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var renaming: PlaylistID?
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("Rename Playlist", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Rename") {
                    if let renaming { app.renamePlaylist(renaming, to: name) }
                }
            }
            .onChange(of: renaming) { _, id in
                if let id { name = app.playlist(id)?.name ?? "" }
            }
    }
}

/// A playlist's picture: its first title's poster, or a mark when it is
/// empty.
struct PlaylistPicture: View {
    @Environment(AppModel.self) private var app
    let playlist: PlaylistID

    var body: some View {
        let first = app.rows(in: playlist).first { if case .missing = $0 { false } else { true } }
        PosterImage(
            title: app.playlist(playlist)?.name ?? "", systemImage: "music.note.list",
            sources: first.map(app.posterSources(for:)) ?? []
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

extension PlaylistRow {
    /// The title as the playlist shows it.
    var title: String {
        switch self {
        case let .film(entry, _): entry.movie.title
        case let .show(show, _): show.show.title
        case let .season(_, show, _): show.show.title
        case let .episode(entry, _, _): entry.episode.title
        case .missing: "Not on any server"
        }
    }

    /// What it is, under the title.
    var kindLine: String {
        switch self {
        case let .film(entry, _): ["Film", entry.movie.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
        case let .show(show, _): "Show · \(show.regularEpisodes.count == 1 ? "1 episode" : "\(show.regularEpisodes.count) episodes")"
        case let .season(season, _, _):
            season.isSpecials ? "Specials · \(season.episodes.count) episodes" : "Season \(season.number) · \(season.episodes.count == 1 ? "1 episode" : "\(season.episodes.count) episodes")"
        case let .episode(entry, show, _): "\(show.show.title) · \(entry.episode.shortLabel)"
        case .missing: "No server has this now. It plays again once one does."
        }
    }

    var systemImage: String {
        switch self {
        case .film: "film"
        case .show, .season, .episode: "tv"
        case .missing: "questionmark.square.dashed"
        }
    }

    /// What the row opens: a film's page, or the episodes of the show that
    /// are in this playlist.
    func route(in playlist: PlaylistID) -> Route? {
        switch self {
        case let .film(entry, _): .title(entry.id)
        case let .show(show, _), let .season(_, show, _), let .episode(_, show, _): .playlistShow(playlist, show.id)
        case .missing: nil
        }
    }
}

extension AppModel {
    /// Why nothing of a row can be played now, or nil when something can.
    func unavailableReason(of row: PlaylistRow) -> String? {
        guard !row.isPlayable else { return nil }
        switch row {
        case let .film(entry, _): return entry.unavailableReason(serverName: serverName)
        case let .show(show, _), let .season(_, show, _):
            return show.unavailableReason(health: health(of:), serverName: serverName) ?? "No server holding it is online"
        case let .episode(entry, _, _): return entry.unavailableReason(serverName: serverName)
        case .missing: return nil
        }
    }

    /// The row's picture: the film's poster or the show's.
    func posterSources(for row: PlaylistRow) -> [PosterLoader.Source] {
        switch row {
        case let .film(entry, _): posterSources(for: entry)
        case let .show(show, _), let .season(_, show, _), let .episode(_, show, _): posterSources(for: show)
        case .missing: []
        }
    }

    /// How much a playlist holds, in a line.
    func countLine(of playlist: PlaylistID) -> String {
        let rows = rows(in: playlist)
        guard !rows.isEmpty else { return "Empty" }
        let entries = PlaybackQueue(rows: rows).entries.count
        let titles = rows.count == 1 ? "1 title" : "\(rows.count) titles"
        guard rows.contains(where: { if case .film = $0 { false } else { true } }) else { return titles }
        return "\(titles) · \(entries == 1 ? "1 to play" : "\(entries) to play")"
    }
}
