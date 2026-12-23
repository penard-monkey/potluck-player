// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Merging
import Search
import SwiftUI
import WatchHistory

/// A collection, as a show's page: what it is, the film to play next, and
/// its films in order, each played from here and on through the rest. The
/// shows a server put in it come after, as posters.
struct TVCollectionScreen: View {
    @Environment(AppModel.self) private var app
    let id: CollectionID

    var body: some View {
        if let collection = app.index?.collection(id), collection.movies.count + collection.shows.count > 0 {
            let summary = app.summary(of: collection)
            let isPlayable = summary.playableCount > 0 || collection.shows.contains(where: \.isPlayable)
            ScrollView {
                VStack(alignment: .leading, spacing: 44) {
                    HStack(alignment: .top, spacing: 60) {
                        PosterImage(
                            title: collection.displayName, systemImage: "square.stack", sources: app.posterSources(for: collection)
                        )
                        .saturation(isPlayable ? 1 : 0)
                        .opacity(isPlayable ? 1 : 0.5)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .frame(width: 280)
                        details(collection, summary: summary)
                        Spacer(minLength: 0)
                    }
                    if !collection.movies.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 24) {
                            ForEach(Array(collection.movies.enumerated()), id: \.element.id) { offset, film in
                                TVCollectionFilmRow(
                                    film: film, number: offset + 1, collection: collection,
                                    isNext: summary.next?.kind != .again && film.id == summary.next?.film.id
                                )
                            }
                        }
                        .focusSection()
                    }
                    if !collection.shows.isEmpty {
                        VStack(alignment: .leading, spacing: 24) {
                            if !collection.movies.isEmpty { Text("Shows").font(.headline) }
                            TVItemGrid(items: collection.shows.map(CatalogItem.show))
                        }
                        .focusSection()
                    }
                }
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView(
                "No longer in the library",
                systemImage: "square.stack",
                description: Text("Nothing in this collection is on your servers now.")
            )
        }
    }

    @ViewBuilder
    private func details(_ collection: LibraryIndex.Collection, summary: CollectionSummary) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text(collection.displayName)
                    .font(.title2.bold())
                    .lineLimit(2)
                Text(collection.factsLine(summary))
                    .foregroundStyle(.secondary)
            }

            if let next = summary.next {
                let reason = next.film.unavailableReason(serverName: app.serverName)
                if reason == nil {
                    // On a line of its own: a film's name can be long.
                    Button {
                        app.play(next.film, in: collection, fromBeginning: next.kind == .again)
                    } label: {
                        Label(next.buttonTitle, systemImage: "play.fill")
                            .lineLimit(1)
                    }
                    // Select held: the sizes to play at until the app quits.
                    .contextMenu {
                        PlayAtItems(file: PlayableFile(next.film)) { app.play(next.film, in: collection, fromBeginning: next.kind == .again) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                    if next.position > 0 {
                        Text("From \(Duration.seconds(next.position).formattedAsTime)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 30) {
                    if collection.movies.count > 1, summary.playableCount > 0 {
                        Button {
                            app.shuffle(collection)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .contextMenu { PlayAtItems(file: nil) { app.shuffle(collection) } }
                    }
                    Button {
                        app.setPlayed(!summary.isWatched, for: collection.movies)
                    } label: {
                        Label(
                            summary.isWatched ? "Mark All as Unwatched" : "Mark All as Watched",
                            systemImage: summary.isWatched ? "circle" : "checkmark.circle"
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
                SessionQualityNote()

                if let reason {
                    Label(
                        summary.playableCount == 0
                            ? "Nothing in this collection can be played now: no server holding it is online."
                            : "\(next.film.movie.title) cannot be played now: \(reason)",
                        systemImage: "wifi.slash"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }

            if let overview = collection.collection.overview {
                Text(overview)
                    .font(.callout)
                    .lineLimit(4)
            }
        }
        .frame(maxWidth: 1200, alignment: .leading)
    }
}

/// One film in a collection's list. Pressing it plays it, and on through
/// the collection; holding it gives the rest, its page among them. It takes
/// the focus whether or not it can be played now, so the list can be
/// scrolled through and the film still marked.
private struct TVCollectionFilmRow: View {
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

        Button {
            app.play(film, in: collection)
        } label: {
            HStack(spacing: 30) {
                PosterImage(title: movie.title, sources: app.posterSources(for: film))
                    .overlay(alignment: .bottom) {
                        if let progress = PlayRowFacts.progress(watch, runtime: movie.runtime) {
                            TVProgressBar(value: progress)
                        }
                    }
                    .frame(width: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .saturation(reason == nil ? 1 : 0)
                    .opacity(reason == nil ? 1 : 0.45)
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(number). \(movie.title)" + (isNext && reason == nil ? "  ·  Next" : ""))
                        .font(.headline)
                        .lineLimit(1)
                    Text(PlayRowFacts.line(
                        year: movie.year, runtime: movie.runtime, watch: watch, servers: film.copies.map(\.copy.remoteID), app: app
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let reason {
                        Label(reason, systemImage: "wifi.slash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let overview = movie.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                if isPlayed { TVWatchedMark() }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contextMenu {
            if reason == nil {
                Button("Play from the Beginning") { app.play(film, in: collection, fromBeginning: true) }
                Menu("Play At") {
                    PlayAtItems(file: PlayableFile(film)) { app.play(film, in: collection) }
                }
            }
            Button("Go to Film", systemImage: "film") { app.path.append(.title(film.id)) }
            Button(isPlayed ? "Mark as Unwatched" : "Mark as Watched") { app.setPlayed(!isPlayed, for: movie) }
            FavouriteMenuItem(movie: movie)
            AddToPlaylistMenu(ids: movie.playlistItemIDs)
        }
    }
}
