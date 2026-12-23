// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Downloads
import Merging
import Search
import SwiftUI
import WatchHistory

/// A collection, as a show's page: what it is, the film to play next, and
/// its films in order, each played from here and on through the rest. The
/// shows a server put in it come after, as posters.
struct CollectionScreen: View {
    @Environment(AppModel.self) private var app
    let id: CollectionID
    @State private var width: CGFloat = 0
    /// The films' downloads waiting to be confirmed.
    @State private var downloadRequest: EpisodeDownloadRequest?

    var body: some View {
        Group {
            if let collection = app.index?.collection(id), collection.movies.count + collection.shows.count > 0 {
                let summary = app.summary(of: collection)
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        // Side by side when there is room, stacked on a
                        // narrow window or a phone.
                        if width >= 640 {
                            HStack(alignment: .top, spacing: 28) {
                                poster(collection).frame(width: 200)
                                details(collection, summary: summary).frame(maxWidth: 640, alignment: .leading)
                                Spacer(minLength: 0)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 20) {
                                poster(collection).frame(maxWidth: 160)
                                details(collection, summary: summary)
                            }
                        }
                        if !collection.movies.isEmpty { films(collection, next: summary.next) }
                        if !collection.shows.isEmpty { shows(collection) }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .navigationTitle(collection.displayName)
                .episodeDownloadConfirmation($downloadRequest)
            } else {
                ContentUnavailableView(
                    "No longer in the library",
                    systemImage: "square.stack",
                    description: Text("Nothing in this collection is on your servers now.")
                )
            }
        }
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func poster(_ collection: LibraryIndex.Collection) -> some View {
        let isPlayable = collection.movies.contains(where: \.isPlayable) || collection.shows.contains(where: \.isPlayable)
        return PosterImage(title: collection.displayName, systemImage: "square.stack", sources: app.posterSources(for: collection))
            .saturation(isPlayable ? 1 : 0)
            .opacity(isPlayable ? 1 : 0.5)
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: The top of the page

    @ViewBuilder
    private func details(_ collection: LibraryIndex.Collection, summary: CollectionSummary) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(collection.displayName)
                    .font(.largeTitle.bold())
                Text(collection.factsLine(summary))
                    .foregroundStyle(.secondary)
            }

            if let next = summary.next {
                playButtons(next, in: collection, summary: summary)

                // On two lines where a phone is too narrow for one.
                FlowLayout(spacing: 20) {
                    Button {
                        app.setPlayed(!summary.isWatched, for: collection.movies)
                    } label: {
                        Label(
                            summary.isWatched ? "Mark All as Unwatched" : "Mark All as Watched",
                            systemImage: summary.isWatched ? "circle" : "checkmark.circle"
                        )
                    }
                    FilmsDownloadMenu(films: collection.movies, name: collection.displayName, request: $downloadRequest)
                }
                .buttonStyle(.borderless)
            }

            if let overview = collection.collection.overview {
                Text(overview)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func playButtons(
        _ next: CollectionSummary.Next, in collection: LibraryIndex.Collection, summary: CollectionSummary
    ) -> some View {
        let reason = next.film.unavailableReason(serverName: app.serverName)
        VStack(alignment: .leading, spacing: 8) {
            // Side by side when they fit, else one above the other.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { buttons(next, in: collection, summary: summary) }
                VStack(alignment: .leading, spacing: 12) { buttons(next, in: collection, summary: summary) }
            }
            .playAtMenuForPictures(file: PlayableFile(next.film)) { app.play(next.film, in: collection, fromBeginning: next.kind == .again) }
            if summary.playableCount == 0 {
                Label("Nothing in this collection can be played now: no server holding it is online.", systemImage: "wifi.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if let reason {
                Label("\(next.film.movie.title) cannot be played now: \(reason)", systemImage: "wifi.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                if next.position > 0 {
                    Text("From \(Duration.seconds(next.position).formattedAsTime)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                SessionQualityNote()
            }
        }
    }

    @ViewBuilder
    private func buttons(
        _ next: CollectionSummary.Next, in collection: LibraryIndex.Collection, summary: CollectionSummary
    ) -> some View {
        Button {
            // All watched: it says so, and starts over.
            app.play(next.film, in: collection, fromBeginning: next.kind == .again)
        } label: {
            Label(next.buttonTitle, systemImage: "play.fill")
                .lineLimit(1)
                .padding(.horizontal, 6)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .keyboardShortcut(.defaultAction)
        .disabled(!next.film.isPlayable)
        // Held, the sizes to play at until the app quits.
        .contextMenu {
            if next.film.isPlayable {
                PlayAtItems(file: PlayableFile(next.film)) { app.play(next.film, in: collection, fromBeginning: next.kind == .again) }
            }
        }

        if collection.movies.count > 1 {
            Button {
                app.shuffle(collection)
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(summary.playableCount == 0)
            .contextMenu {
                if summary.playableCount > 0 { PlayAtItems(file: nil) { app.shuffle(collection) } }
            }
        }
    }

    // MARK: What is in it

    private func films(_ collection: LibraryIndex.Collection, next: CollectionSummary.Next?) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            Divider()
            ForEach(Array(collection.movies.enumerated()), id: \.element.id) { offset, film in
                CollectionFilmRow(film: film, number: offset + 1, collection: collection, isNext: next?.kind != .again && film.id == next?.film.id)
                Divider()
            }
        }
    }

    private func shows(_ collection: LibraryIndex.Collection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !collection.movies.isEmpty {
                Text("Shows")
                    .font(.title3.weight(.semibold))
            }
            ItemGrid(items: collection.shows.map(CatalogItem.show))
        }
    }
}

/// One film in a collection's list, like an episode in a season's. Pressing
/// it plays it, and on through the collection; its menu opens its page.
private struct CollectionFilmRow: View {
    @Environment(AppModel.self) private var app
    let film: LibraryEntry
    let number: Int
    let collection: LibraryIndex.Collection
    let isNext: Bool

    var body: some View {
        let movie = film.movie
        let watch = app.watchEntry(for: movie)
        let reason = film.unavailableReason(serverName: app.serverName)
        let isPlayed = watch?.isPlayed == true

        PlayRow(
            heading: "\(number). \(movie.title)",
            facts: PlayRowFacts.line(
                year: movie.year, runtime: movie.runtime, watch: watch, servers: film.copies.map(\.copy.remoteID), app: app
            ),
            overview: movie.overview,
            reason: reason,
            isNext: isNext,
            isPlayed: isPlayed,
            progress: PlayRowFacts.progress(watch, runtime: movie.runtime),
            download: app.downloads.download(for: film),
            pictureWidth: 76,
            play: { app.play(film, in: collection) },
            setPlayed: { app.setPlayed($0, for: movie) }
        ) {
            PosterImage(title: movie.title, sources: app.posterSources(for: film))
        }
        .contextMenu {
            if reason == nil {
                Button("Play", systemImage: "play.fill") { app.play(film, in: collection) }
                Button("Play from the Beginning") { app.play(film, in: collection, fromBeginning: true) }
                Menu("Play At") {
                    PlayAtItems(file: PlayableFile(film)) { app.play(film, in: collection) }
                }
            }
            Button("Go to Film", systemImage: "film") { app.path.append(.title(film.id)) }
            Button(isPlayed ? "Mark as Unwatched" : "Mark as Watched", systemImage: isPlayed ? "circle" : "checkmark.circle") {
                app.setPlayed(!isPlayed, for: movie)
            }
            FavouriteMenuItem(movie: movie)
            AddToPlaylistMenu(ids: movie.playlistItemIDs)
            DownloadMenuItems(target: .film(film))
        }
    }
}

/// "Download All" for a collection's films, as a season's: a tap is 1080p,
/// held for the other sizes, with how many are downloaded.
private struct FilmsDownloadMenu: View {
    @Environment(AppModel.self) private var app
    let films: [LibraryEntry]
    /// The collection's name, for the question.
    let name: String
    @Binding var request: EpisodeDownloadRequest?

    /// The first film's copy, whose sound languages are offered for all.
    private var sampleCopy: DownloadCopy? {
        films.lazy.compactMap { $0.nearestCopy ?? $0.movie.copies.first }.first.map(DownloadCopy.init)
    }

    var body: some View {
        let state = app.downloads.state(of: films)
        Group {
            if state.isComplete {
                Menu { items(state) } label: { DownloadBatchLabel(state: state, noun: "All") }
            } else {
                Menu { items(state) } label: {
                    DownloadBatchLabel(state: state, noun: "All")
                } primaryAction: {
                    ask(at: .standard)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: sampleCopy?.id) { await app.downloads.loadSoundLanguages(of: sampleCopy) }
        .help("Download every film at 1080p; hold for other sizes")
    }

    @ViewBuilder
    private func items(_ state: EpisodeDownloadState) -> some View {
        if !state.isComplete {
            let languages = sampleCopy.flatMap { app.downloads.soundLanguages[$0.id] } ?? []
            Section("Download All") {
                DownloadBatchSizes(languages: languages) { ask(at: $0, sound: $1) }
            }
        }
        DownloadBatchRemoval(state: state)
    }

    private func ask(at quality: DownloadQuality, sound: DownloadSound = .myLanguages) {
        request = EpisodeDownloadRequest(
            batch: FilmBatch(films, at: quality, existing: app.downloads.all), sound: sound, name: name, noun: .film
        )
    }
}
