// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import HealthChecks
import Merging
import SwiftUI
import WatchHistory

/// One film: what it is, where its copies are, and the button to play it.
struct TVTitleScreen: View {
    @Environment(AppModel.self) private var app
    let id: MovieID

    /// Looked up each time, so the screen follows servers going and coming.
    private var entry: LibraryEntry? {
        app.entries.first { $0.movie.allIDs.contains(id) }
    }

    var body: some View {
        if let entry {
            ScrollView {
                VStack(alignment: .leading, spacing: 60) {
                    HStack(alignment: .top, spacing: 70) {
                        PosterImage(title: entry.movie.title, sources: app.posterSources(for: entry))
                            .saturation(entry.isPlayable ? 1 : 0)
                            .opacity(entry.isPlayable ? 1 : 0.5)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .frame(width: 420)
                        details(entry)
                        Spacer(minLength: 0)
                    }
                    TVTitleExtras(
                        id: .movie(entry.id),
                        metadata: entry.movie.metadata,
                        collections: app.collections(containing: entry.movie)
                    )
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.top, 20)
                .padding(.bottom, 40)
            }
        } else {
            ContentUnavailableView(
                "No longer in the library",
                systemImage: "film",
                description: Text("The server that held this was removed, or the film was taken off it.")
            )
        }
    }

    @ViewBuilder
    private func details(_ entry: LibraryEntry) -> some View {
        let movie = entry.movie
        let watch = app.watchEntry(for: movie)
        let resume = app.resumePosition(for: movie)

        VStack(alignment: .leading, spacing: 30) {
            VStack(alignment: .leading, spacing: 8) {
                Text(movie.title)
                    .font(.title2.bold())
                    .lineLimit(2)
                Text(facts(movie, watch: watch))
                    .foregroundStyle(.secondary)
            }

            if let reason = entry.unavailableReason(serverName: app.serverName) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(reason, systemImage: "wifi.slash")
                    Text("It will be playable again when a server holding it comes back.")
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 30) {
                if entry.isPlayable {
                    Button {
                        app.play(entry)
                    } label: {
                        Label(
                            resume > 0 ? "Resume from \(Duration.seconds(resume).formattedAsTime)" : "Play",
                            systemImage: "play.fill"
                        )
                    }
                    // Select held: the sizes to play at until the app quits.
                    .contextMenu { PlayAtItems(file: PlayableFile(entry)) { app.play(entry) } }
                    if resume > 0 {
                        Button("From the Beginning") { app.play(entry, fromBeginning: true) }
                    }
                }
                Button {
                    app.setPlayed(watch?.isPlayed != true, for: movie)
                } label: {
                    Label(
                        watch?.isPlayed == true ? "Mark as Unwatched" : "Mark as Watched",
                        systemImage: watch?.isPlayed == true ? "circle" : "checkmark.circle"
                    )
                }
                FavouriteButton(isFavourite: app.isFavourite(movie)) { app.setFavourite($0, for: movie) }
                    .labelStyle(.iconOnly)
            }
            .fixedSize()
            .focusSection()
            SessionQualityNote()

            if let overview = movie.overview, !overview.isEmpty {
                Text(overview)
                    .font(.callout)
                    .lineLimit(7)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text(entry.copies.count == 1 ? "On one server" : "On \(entry.copies.count) servers")
                    .font(.headline)
                ForEach(entry.copies, id: \.copy.id) { status in
                    TVCopyRow(status: status, isNearest: status.copy.id == entry.nearestCopy?.id && entry.copies.count > 1)
                }
            }
        }
        .frame(maxWidth: 1000, alignment: .leading)
    }

    private func facts(_ movie: MergedMovie, watch: WatchEntry?) -> String {
        var facts: [String] = []
        if let year = movie.year { facts.append(String(year)) }
        if let runtime = movie.runtime { facts.append(runtime.formattedAsLength) }
        facts += movie.metadata.factsForTV
        if watch?.isPlayed == true { facts.append("Watched") }
        return facts.joined(separator: " · ")
    }
}

/// One copy of a film: its server, that server's state, and the file.
private struct TVCopyRow: View {
    @Environment(AppModel.self) private var app
    let status: LibraryEntry.CopyStatus
    let isNearest: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Circle().fill(status.health.color).frame(width: 14, height: 14)
            Text(app.serverName(status.copy.remoteID) + (isNearest ? " (nearest)" : ""))
                .font(.callout)
            Text(([status.health.summary] + fileFacts).joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var fileFacts: [String] {
        guard let source = status.copy.sources.first else { return [] }
        var facts: [String] = []
        if let container = source.container { facts.append(container.uppercased()) }
        if let size = source.sizeInBytes { facts.append(size.formatted(.byteCount(style: .file))) }
        return facts
    }
}

extension MergedMetadata {
    /// The age rating and the scores, for a title's line of facts.
    var factsForTV: [String] {
        var facts: [String] = []
        if let rating = officialRating { facts.append(rating) }
        if let score = communityRating { facts.append("★ \(score.formatted(.number.precision(.fractionLength(1))))") }
        if let critics = criticRating { facts.append("Critics \(Int(critics.rounded()))%") }
        return facts
    }
}
