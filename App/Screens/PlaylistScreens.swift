// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Downloads
import Merging
import SwiftUI
import WatchHistory

/// Every playlist, in the person's order: drag to reorder, swipe or the
/// menu to delete, and a button for a new one.
struct PlaylistsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var renaming: PlaylistID?
    @State private var deleting: Playlist?

    var body: some View {
        let playlists = app.playlists.playlists
        Group {
            if playlists.isEmpty {
                ContentUnavailableView {
                    Label("No playlists", systemImage: "music.note.list")
                } description: {
                    Text("Make one here, or choose Add to Playlist on a film, a show, a season or an episode.")
                } actions: {
                    Button("New Playlist") { app.newPlaylistRequest = NewPlaylistRequest() }
                }
            } else {
                List {
                    ForEach(playlists) { playlist in
                        NavigationLink(value: Route.playlist(playlist.id)) {
                            PlaylistLine(playlist: playlist)
                        }
                        .contextMenu {
                            Button("Play", systemImage: "play.fill") { app.playPlaylist(playlist.id) }
                                .disabled(!app.canPlay(playlist.id))
                            Button("Shuffle", systemImage: "shuffle") { app.playPlaylist(playlist.id, shuffled: true) }
                                .disabled(!app.canPlay(playlist.id))
                            Divider()
                            Button("Rename…", systemImage: "pencil") { renaming = playlist.id }
                            Button("Delete Playlist…", systemImage: "trash", role: .destructive) { deleting = playlist }
                        }
                    }
                    .onMove { from, to in
                        var order = playlists.map(\.id)
                        order.move(fromOffsets: from, toOffset: to)
                        app.reorderPlaylists(order)
                    }
                    .onDelete { offsets in
                        for index in offsets { app.deletePlaylist(playlists[index].id) }
                    }
                }
            }
        }
        .navigationTitle("Playlists")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Playlist", systemImage: "plus") { app.newPlaylistRequest = NewPlaylistRequest() }
            }
            #if os(iOS)
            if !playlists.isEmpty {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
            }
            #endif
        }
        .modifier(RenamePlaylistPrompt(renaming: $renaming))
        .modifier(DeletePlaylistConfirmation(deleting: $deleting))
    }
}

/// A playlist in the list: its picture, name and how much it holds.
private struct PlaylistLine: View {
    @Environment(AppModel.self) private var app
    let playlist: Playlist

    var body: some View {
        HStack(spacing: 12) {
            PlaylistPicture(playlist: playlist.id)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(app.countLine(of: playlist.id))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Asks before deleting a playlist.
private struct DeletePlaylistConfirmation: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var deleting: Playlist?
    var then: () -> Void = {}

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Delete this playlist?",
            isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
            presenting: deleting
        ) { playlist in
            Button("Delete Playlist", role: .destructive) {
                app.deletePlaylist(playlist.id)
                then()
            }
        } message: { _ in
            Text("The films and shows in it stay on your servers. It is deleted on your other devices too.")
        }
    }
}

/// A playlist's page: Play, Shuffle and Download, then its titles in order. Drag to
/// reorder, swipe or the menu to take one out. Titles that cannot be played
/// now are greyed out with the reason, and played over.
struct PlaylistScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let id: PlaylistID
    @State private var renaming: PlaylistID?
    @State private var deleting: Playlist?
    /// The playlist's downloads waiting to be confirmed.
    @State private var downloadRequest: EpisodeDownloadRequest?

    var body: some View {
        if let playlist = app.playlist(id) {
            let rows = app.rows(in: id)
            List {
                Section {
                    header(playlist, rows: rows)
                }
                if rows.isEmpty {
                    Text("Nothing in it yet. Choose Add to Playlist on a film, a show, a season or an episode.")
                        .foregroundStyle(.secondary)
                } else {
                    Section {
                        ForEach(rows) { row in
                            PlaylistRowView(row: row, playlist: id)
                        }
                        .onMove { from, to in
                            var order = rows
                            order.move(fromOffsets: from, toOffset: to)
                            app.reorder(order, in: id)
                        }
                        .onDelete { offsets in
                            for index in offsets { app.remove(rows[index], from: id) }
                        }
                    }
                }
            }
            .navigationTitle(playlist.name)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu("Playlist", systemImage: "ellipsis.circle") {
                        Button("Rename…", systemImage: "pencil") { renaming = id }
                        Button("Delete Playlist…", systemImage: "trash", role: .destructive) { deleting = playlist }
                    }
                }
                #if os(iOS)
                if !rows.isEmpty {
                    ToolbarItem(placement: .primaryAction) { EditButton() }
                }
                #endif
            }
            .modifier(RenamePlaylistPrompt(renaming: $renaming))
            .modifier(DeletePlaylistConfirmation(deleting: $deleting) { dismiss() })
            .episodeDownloadConfirmation($downloadRequest)
            .onAppear(perform: takeLaunchDownload)
            .onChange(of: app.launchPlaylistDownload) { takeLaunchDownload() }
        } else {
            ContentUnavailableView(
                "No longer here",
                systemImage: "music.note.list",
                description: Text("This playlist was deleted, here or on another of your devices.")
            )
        }
    }

    /// `POTLUCK_DOWNLOAD_PLAYLIST`: asks to confirm what the launch asked for.
    private func takeLaunchDownload() {
        guard let asked = app.launchPlaylistDownload, asked.playlist == id, let playlist = app.playlist(id) else { return }
        app.launchPlaylistDownload = nil
        downloadRequest = EpisodeDownloadRequest(playlist, at: asked.qualities, in: app)
    }

    private func header(_ playlist: Playlist, rows: [PlaylistRow]) -> some View {
        let canPlay = rows.contains(where: \.isPlayable)
        let titles = PlaybackQueue(rows: rows).entries.map(\.allIDs)
        return VStack(alignment: .leading, spacing: 12) {
            Text(app.countLine(of: id))
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button {
                    app.playPlaylist(id)
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .frame(minWidth: 90)
                }
                .buttonStyle(.borderedProminent)
                // Held, the sizes to play at until the app quits.
                .contextMenu { PlayAtItems(titles: titles) { app.playPlaylist(id) } }
                Button {
                    app.playPlaylist(id, shuffled: true)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .frame(minWidth: 90)
                }
                .buttonStyle(.bordered)
                .contextMenu { PlayAtItems(titles: titles) { app.playPlaylist(id, shuffled: true) } }
            }
            .controlSize(.large)
            .disabled(!canPlay)
            SessionQualityNote()
            PlaylistDownloads(playlist: playlist, request: $downloadRequest)
            if !rows.isEmpty, !canPlay {
                Label("Nothing in this playlist can be played now: no server holding it is online.", systemImage: "wifi.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

extension EpisodeDownloadRequest {
    /// What a playlist plays, at one size or two. `also`: beside the size it
    /// is kept at, which stays.
    @MainActor
    init(
        _ playlist: Playlist, at qualities: [DownloadQuality], also: Bool = false, sound: DownloadSound = .myLanguages, in app: AppModel
    ) {
        let kept = app.downloads.keptPlaylists[playlist.id]?.qualities ?? []
        let keep = Keep(
            playlist: playlist.id, adds: qualities, also: also, sizes: DownloadQuality.lighterFirst(also ? kept + qualities : qualities),
            drops: also ? [] : kept.filter { !qualities.contains($0) }
        )
        self.init(name: playlist.name, noun: .title, sound: sound, keep: keep) {
            app.downloadPlan(playlist.id, at: qualities, besides: also ? kept : [], sound: sound, scope: $0)
        }
    }
}

/// "Download Playlist", as a season's: a tap is 1080p, held for the other
/// sizes and for two at once, with how many are downloaded; and, while this
/// device keeps it downloaded, at what size or sizes and how far each is.
private struct PlaylistDownloads: View {
    @Environment(AppModel.self) private var app
    let playlist: Playlist
    @Binding var request: EpisodeDownloadRequest?
    /// `POTLUCK_DOWNLOAD_MENU=playlist`: the menu's items in a popover, for
    /// pictures, since a menu cannot be opened from code.
    @State private var showsItems = false

    var body: some View {
        let entries = app.playlistEntries(playlist.id)
        let kept = app.downloads.keptPlaylists[playlist.id]
        let state = EpisodeDownloadState(of: entries, keeping: kept?.qualities ?? [], in: app.downloads.all)
        // The first title's copy, whose sound languages are offered for all.
        let sample = entries.lazy.compactMap(\.downloadCopy).first
        if !entries.isEmpty || kept != nil {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if state.isComplete || entries.isEmpty {
                        Menu { items(state, kept: kept, sample: sample) } label: { label(state) }
                    } else {
                        Menu { items(state, kept: kept, sample: sample) } label: { label(state) } primaryAction: {
                            // Kept already: the rest at the same sizes.
                            ask(at: kept?.qualities ?? [.standard], sound: kept?.sizes[0].sound ?? .myLanguages)
                        }
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .fixedSize(horizontal: false, vertical: true)
                .help("Download the playlist at \(DownloadState.names(kept?.qualities ?? [.standard])); hold for other sizes")
                if let kept {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Kept downloaded at \(DownloadState.names(kept.qualities))", systemImage: "pin.fill")
                        // With two, all of one says nothing of the other.
                        if !state.kept.isEmpty, state.episodes > 0 {
                            Text(state.kept.map { "\($0.quality.name): \($0.titles) of \(state.episodes)" }.joined(separator: " · "))
                                .font(.caption)
                        }
                    }
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }
            }
            .task(id: sample?.id) { await app.downloads.loadSoundLanguages(of: sample) }
            #if DEBUG
            .popover(isPresented: $showsItems) {
                List { items(state, kept: kept, sample: sample) }
                    .frame(minWidth: 300, minHeight: 420)
            }
            .task {
                // After the page has settled, so the popover has its place.
                guard AppModel.downloadMenuPicture == "playlist" else { return }
                try? await Task.sleep(for: .seconds(1))
                showsItems = true
            }
            #endif
        }
    }

    private func label(_ state: EpisodeDownloadState) -> some View {
        DownloadBatchLabel(state: state, noun: "Playlist")
    }

    @ViewBuilder
    private func items(_ state: EpisodeDownloadState, kept: KeptPlaylist?, sample: DownloadCopy?) -> some View {
        if state.episodes > 0 {
            let languages = sample.flatMap { app.downloads.soundLanguages[$0.id] } ?? []
            if let kept {
                // Adding a size and changing it are told apart.
                if kept.sizes.count < KeptPlaylist.most {
                    Section(DownloadState.heading("Also Keep, Beside \(DownloadState.names(kept.qualities))", state)) {
                        ForEach(offeredSizes.filter { !kept.qualities.contains($0) }) { quality in
                            Button("Add \(quality.name)", systemImage: "plus") { ask(at: [quality], also: true, sound: kept.sizes[0].sound) }
                        }
                    }
                }
                Menu("Keep at Another Size Instead", systemImage: "arrow.triangle.2.circlepath") { sizes(languages) }
            } else {
                Section(DownloadState.heading(state.isComplete ? "Keep Downloaded At" : "Download Playlist", state)) { sizes(languages) }
            }
        }
        if kept != nil {
            Button("Stop Keeping Downloaded", systemImage: "pin.slash") { app.downloads.stopKeeping(playlist.id) }
        }
        DownloadBatchRemoval(state: state, playlist: playlist.id)
    }

    /// One size, or two: the sound alone with a small picture first, the
    /// other pairs in a menu of their own.
    @ViewBuilder
    private func sizes(_ languages: [String]) -> some View {
        DownloadBatchSizes(languages: languages) { ask(at: [$0], sound: $1) }
        pair([.audio, .p480], languages)
        Menu("Two Other Sizes", systemImage: "square.stack") {
            ForEach(Self.otherPairs, id: \.self) { pair($0, languages) }
        }
    }

    private func pair(_ sizes: [DownloadQuality], _ languages: [String]) -> some View {
        DownloadSizeItem(title: sizes.map(\.name).joined(separator: " + "), quality: sizes[0], languages: languages) {
            ask(at: sizes, sound: $0)
        }
    }

    private static let otherPairs: [[DownloadQuality]] = {
        let sizes = DownloadQuality.lighterFirst(DownloadQuality.allCases)
        let pairs = sizes.indices.flatMap { first in sizes[(first + 1)...].map { [sizes[first], $0] } }
        return pairs.filter { $0 != [.audio, .p480] }
    }()

    private func ask(at qualities: [DownloadQuality], also: Bool = false, sound: DownloadSound) {
        request = EpisodeDownloadRequest(playlist, at: qualities, also: also, sound: sound, in: app)
    }
}

extension PlaylistEntry {
    /// The copy a download of it would come from now.
    fileprivate var downloadCopy: DownloadCopy? {
        switch self {
        case let .film(entry): DownloadTarget.film(entry).copy
        case let .episode(entry, show): DownloadTarget.episode(entry, of: show).copy
        }
    }
}

/// One title of a playlist: its poster, name and kind, greyed out with the
/// reason when nothing of it can be played now. It opens the film's page, or
/// the show's episodes in this playlist; the buttons at its end play the
/// playlist from it on, in order or shuffled.
private struct PlaylistRowView: View {
    @Environment(AppModel.self) private var app
    #if os(iOS)
    @Environment(\.editMode) private var editMode
    private var isEditing: Bool { editMode?.wrappedValue.isEditing == true }
    #else
    private let isEditing = false
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    let row: PlaylistRow
    let playlist: PlaylistID

    var body: some View {
        let content = Group {
            if isEditing || row.route(in: playlist) == nil {
                title
            } else {
                // In a narrow window or very large text the buttons go under
                // the title, which would have no room beside them.
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(spacing: 8) {
                            title.frame(minWidth: 190, idealWidth: 190, maxWidth: .infinity, alignment: .leading)
                            buttons
                        }
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        title
                        buttons
                    }
                }
            }
        }
        .padding(.vertical, 2)

        Group {
            if let route = row.route(in: playlist) {
                NavigationLink(value: route) { content }
            } else {
                content
            }
        }
        .contextMenu {
            if row.isPlayable { FromHereItems(play: play, shuffle: shuffle) }
            Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                app.remove(row, from: playlist)
            }
        }
    }

    private func play() { app.playPlaylist(playlist, from: row.item) }
    private func shuffle() { app.playPlaylist(playlist, from: row.item, shuffled: true) }

    private var buttons: some View {
        FromHereButtons(title: row.title, isPlayable: row.isPlayable, play: play, shuffle: shuffle)
    }

    private var title: some View {
        let reason = app.unavailableReason(of: row)
        return HStack(spacing: 12) {
            PosterImage(title: row.title, systemImage: row.systemImage, sources: app.posterSources(for: row))
                .frame(width: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .saturation(row.isPlayable ? 1 : 0)
                .opacity(row.isPlayable ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.headline)
                    .lineLimit(2)
                Text(row.kindLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let reason {
                    Label(reason, systemImage: "wifi.slash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .opacity(row.isPlayable ? 1 : 0.6)
        }
    }
}

/// The episodes of one show that a playlist holds, in the playlist's order
/// and however they got in, each playing the playlist on from there; with
/// the way to the show's own page.
struct PlaylistShowScreen: View {
    @Environment(AppModel.self) private var app
    let playlist: PlaylistID
    let show: ShowID
    @State private var width: CGFloat = 0

    var body: some View {
        // Looked up each time, so it follows the playlist and the servers.
        let episodes = app.rows(in: playlist).episodes(of: show)
        Group {
            if let entry = episodes.first?.show, let name = app.playlist(playlist)?.name {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        header(entry, playlist: name, count: episodes.count)
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(episodes) { episode in
                                EpisodeRow(
                                    episode: episode.episode, show: episode.show, isNext: false,
                                    playlist: (playlist, episode.item), pictureWidth: width < 500 ? 88 : 150
                                )
                                Divider()
                            }
                        }
                    }
                    .padding()
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .navigationTitle(entry.show.title)
            } else {
                ContentUnavailableView(
                    "No longer in this playlist",
                    systemImage: "tv",
                    description: Text("The show's episodes were taken out of it, here or on another of your devices.")
                )
            }
        }
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func header(_ entry: ShowEntry, playlist: String, count: Int) -> some View {
        HStack(alignment: .top, spacing: 16) {
            PosterImage(title: entry.show.title, systemImage: "tv", sources: app.posterSources(for: entry))
                .frame(width: 72)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 8) {
                Label(playlist, systemImage: "music.note.list")
                    .font(.headline)
                    .accessibilityLabel("In the playlist \(playlist)")
                Text(count == 1 ? "1 episode in this playlist" : "\(count) episodes in this playlist")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                NavigationLink(value: Route.show(entry.id)) {
                    Label("Go to Show", systemImage: "tv")
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

/// The playlists on the home screen: each one's picture and name. Nothing
/// is shown when there are none.
struct PlaylistsRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let playlists = app.playlists.playlists
        if !playlists.isEmpty {
            BrowseRow(title: "Playlists", seeAll: .playlists) {
                ForEach(playlists.prefix(BrowseSnapshot.rowLength)) { playlist in
                    NavigationLink(value: Route.playlist(playlist.id)) {
                        VStack(alignment: .leading, spacing: 6) {
                            PlaylistPicture(playlist: playlist.id)
                            Text(playlist.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(2)
                            Text(app.countLine(of: playlist.id))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Play", systemImage: "play.fill") { app.playPlaylist(playlist.id) }
                            .disabled(!app.canPlay(playlist.id))
                        Button("Shuffle", systemImage: "shuffle") { app.playPlaylist(playlist.id, shuffled: true) }
                            .disabled(!app.canPlay(playlist.id))
                    }
                    .frame(width: RowMetrics.posterWidth)
                }
            }
        }
    }
}
