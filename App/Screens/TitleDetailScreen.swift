// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import HealthChecks
import Merging
import Search
import SwiftUI
import WatchHistory

/// One title: what it is, where its copies are, and the button to play it.
struct TitleDetailScreen: View {
    @Environment(AppModel.self) private var app
    let id: MovieID
    @State private var width: CGFloat = 0
    #if DEBUG
    /// `POTLUCK_PLAYLIST_MENU`: the Add to Playlist items in a popover.
    @State private var showsPlaylistMenu = false
    #endif

    /// Looked up each time, so the screen follows servers going and coming.
    private var entry: LibraryEntry? {
        app.entries.first { $0.movie.allIDs.contains(id) }
    }

    var body: some View {
        Group {
            if let entry {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        Group {
                            // Side by side when there is room, stacked on a
                            // narrow window or a phone.
                            if width >= 640 {
                                HStack(alignment: .top, spacing: 28) {
                                    poster(entry).frame(width: 240)
                                    details(entry).frame(maxWidth: 640, alignment: .leading)
                                    Spacer(minLength: 0)
                                }
                            } else {
                                VStack(alignment: .leading, spacing: 20) {
                                    poster(entry).frame(maxWidth: 200)
                                    details(entry)
                                }
                            }
                        }
                        .padding([.horizontal, .top])
                        CastRow(metadata: entry.movie.metadata)
                        MoreLikeThisRow(id: .movie(entry.id))
                    }
                    .padding(.bottom)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .navigationTitle(entry.movie.title)
            } else {
                ContentUnavailableView(
                    "No longer in the library",
                    systemImage: "film",
                    description: Text("The server that held this was removed, or the film was taken off it.")
                )
            }
        }
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func poster(_ entry: LibraryEntry) -> some View {
        PosterImage(title: entry.movie.title, sources: app.posterSources(for: entry))
            .saturation(entry.isPlayable ? 1 : 0)
            .opacity(entry.isPlayable ? 1 : 0.5)
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func details(_ entry: LibraryEntry) -> some View {
        let movie = entry.movie
        let watch = app.watchEntry(for: movie)
        let resume = app.resumePosition(for: movie)

        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(movie.title)
                    .font(.largeTitle.bold())
                TitleFactsLine(facts: facts(movie, watch: watch), metadata: movie.metadata, video: movie.video)
            }

            if let reason = entry.unavailableReason(serverName: app.serverName) {
                Label(reason, systemImage: "wifi.slash")
                    .foregroundStyle(.secondary)
                Text("It will be playable again when a server holding it comes back.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                // Side by side when they fit; one above the other on a
                // narrow screen, where "Resume from 1:21" would wrap.
                VStack(alignment: .leading, spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { playButtons(entry, resume: resume) }
                        VStack(alignment: .leading, spacing: 12) { playButtons(entry, resume: resume) }
                    }
                    .playAtMenuForPictures(file: PlayableFile(entry)) { app.play(entry) }
                    SessionQualityNote()
                }
            }

            // On two lines or more where one is too narrow for them all.
            FlowLayout(spacing: 20) {
                Button {
                    app.setPlayed(watch?.isPlayed != true, for: movie)
                } label: {
                    Label(
                        watch?.isPlayed == true ? "Mark as Unwatched" : "Mark as Watched",
                        systemImage: watch?.isPlayed == true ? "circle" : "checkmark.circle"
                    )
                }
                FavouriteButton(isFavourite: app.isFavourite(movie)) { app.setFavourite($0, for: movie) }
                AddToPlaylistMenu(ids: movie.playlistItemIDs)
                    #if DEBUG
                    .popover(isPresented: $showsPlaylistMenu) {
                        List { AddToPlaylistItems(ids: movie.playlistItemIDs) }
                            .frame(minWidth: 260, minHeight: 220)
                            .presentationCompactAdaptation(.popover)
                    }
                    .task {
                        guard AppModel.opensPlaylistMenu else { return }
                        try? await Task.sleep(for: .seconds(1))
                        showsPlaylistMenu = true
                    }
                    #endif
                DownloadButton(target: .film(entry))
            }
            .buttonStyle(.borderless)

            if let overview = movie.overview, !overview.isEmpty {
                Text(overview)
                    .fixedSize(horizontal: false, vertical: true)
            }

            CollectionMembership(collections: app.collections(containing: movie))

            TitleDetails(title: movie.title, metadata: movie.metadata, isShow: false)

            VStack(alignment: .leading, spacing: 8) {
                Text(entry.copies.count == 1 ? "On one server" : "On \(entry.copies.count) servers")
                    .font(.headline)
                ForEach(entry.copies, id: \.copy.id) { status in
                    CopyRow(status: status, isNearest: status.copy.id == entry.nearestCopy?.id && entry.copies.count > 1)
                }
            }
            .padding(.top, 4)
        }
    }

    /// Play or Resume, and From the Beginning when there is a place to
    /// resume from.
    @ViewBuilder
    private func playButtons(_ entry: LibraryEntry, resume: TimeInterval) -> some View {
        Button {
            app.play(entry)
        } label: {
            Label(
                resume > 0 ? "Resume from \(Duration.seconds(resume).formattedAsTime)" : "Play",
                systemImage: "play.fill"
            )
            .padding(.horizontal, 6)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .keyboardShortcut(.defaultAction)
        // Held, the sizes to play at until the app quits.
        .contextMenu { PlayAtItems(file: PlayableFile(entry)) { app.play(entry) } }

        if resume > 0 {
            Button("From the Beginning") { app.play(entry, fromBeginning: true) }
                .controlSize(.large)
        }
    }

    private func facts(_ movie: MergedMovie, watch: WatchEntry?) -> [String] {
        var facts: [String] = []
        if let year = movie.year { facts.append(String(year)) }
        if let runtime = movie.runtime { facts.append(runtime.formattedAsLength) }
        if watch?.isPlayed == true { facts.append("Watched") }
        return facts
    }
}

/// One copy of a title: its server, that server's state, and the file.
private struct CopyRow: View {
    @Environment(AppModel.self) private var app
    let status: LibraryEntry.CopyStatus
    let isNearest: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(status.health.color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.serverName(status.copy.remoteID))
                    if isNearest {
                        Text("Nearest")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.tint.opacity(0.2), in: Capsule())
                    }
                }
                Text(([status.health.summary] + fileFacts).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var fileFacts: [String] {
        guard let source = status.copy.sources.first else { return [] }
        var facts: [String] = []
        if let container = source.container { facts.append(container.uppercased()) }
        if let size = source.sizeInBytes { facts.append(size.formatted(.byteCount(style: .file))) }
        if let picture = source.video?.label { facts.append(picture) }
        return facts
    }
}
