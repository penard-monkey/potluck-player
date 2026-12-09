// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import HealthChecks
import Merging
import Remotes
import SwiftUI

/// The merged catalog as a grid of posters. A title with no online copy is
/// greyed out with the reason, and becomes playable again by itself when a
/// server holding it comes back.
struct LibraryScreen: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""

    private var shown: [LibraryEntry] {
        let words = search.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return app.entries }
        return app.entries.filter { $0.movie.title.localizedCaseInsensitiveContains(words) }
    }

    /// Remotes that are not online, which explain greyed-out titles.
    private var troubled: [Remote] {
        app.remotes.filter {
            switch app.health(of: $0.id) {
            case .offline, .needsSignIn: true
            case .online, .unknown: false
            }
        }
    }

    var body: some View {
        Group {
            if app.remotes.isEmpty, app.entries.isEmpty {
                ContentUnavailableView {
                    Label("No servers yet", systemImage: "server.rack")
                } description: {
                    Text("Everyone brings their own films. Add a Jellyfin server to see what is on it.")
                } actions: {
                    Button("Add a Server") { app.showsServers = true }
                        .buttonStyle(.borderedProminent)
                }
            } else if app.entries.isEmpty {
                ContentUnavailableView(
                    app.hasLoadedLibrary ? "Nothing here yet" : "Loading…",
                    systemImage: "film.stack",
                    description: Text("Films appear once one of your servers has answered.")
                )
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                grid
            }
        }
        .navigationTitle("Movies")
        .searchable(text: $search, prompt: "Search")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.showsServers = true
                } label: {
                    Label("Servers", systemImage: troubled.isEmpty ? "server.rack" : "exclamationmark.triangle")
                }
                .help("Servers")
            }
        }
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !troubled.isEmpty {
                    ServerTroubleBanner(remotes: troubled)
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 128, maximum: 190), spacing: 16, alignment: .top)],
                    spacing: 22
                ) {
                    ForEach(shown) { entry in
                        NavigationLink(value: Route.title(entry.id)) {
                            PosterCard(entry: entry)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding()
        }
    }
}

/// Says which servers are away, above the grid. Opens the servers screen.
private struct ServerTroubleBanner: View {
    @Environment(AppModel.self) private var app
    let remotes: [Remote]

    var body: some View {
        Button {
            app.showsServers = true
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(remotes) { remote in
                    let health = app.health(of: remote.id)
                    HStack(spacing: 8) {
                        Circle().fill(health.color).frame(width: 8, height: 8)
                        Text("\(remote.serverName): \(health.summary)")
                            .font(.callout)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

/// One title in the grid.
struct PosterCard: View {
    @Environment(AppModel.self) private var app
    let entry: LibraryEntry

    var body: some View {
        let reason = entry.unavailableReason(serverName: app.serverName)
        let watch = app.watchEntry(for: entry.movie)

        VStack(alignment: .leading, spacing: 6) {
            PosterImage(entry: entry)
                .saturation(reason == nil ? 1 : 0)
                .opacity(reason == nil ? 1 : 0.45)
                .overlay(alignment: .topTrailing) {
                    if watch?.isPlayed == true {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .green)
                            .font(.title3)
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let watch, !watch.isPlayed, watch.position > 0, let length = watch.duration ?? entry.movie.runtime,
                       length > 0
                    {
                        ProgressView(value: min(1, watch.position / length))
                            .tint(.white)
                            .padding(8)
                            .background(.black.opacity(0.45))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))

            Text(entry.movie.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .foregroundStyle(reason == nil ? .primary : .secondary)

            if let reason {
                Label(reason, systemImage: "wifi.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            } else if let year = entry.movie.year {
                Text(String(year))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A title's poster, from whichever server holding it can give one.
struct PosterImage: View {
    @Environment(AppModel.self) private var app
    let entry: LibraryEntry
    @State private var image: PlatformImage?

    private var sources: [PosterLoader.Source] {
        entry.copies.compactMap { status in
            guard let remote = app.remote(status.copy.remoteID),
                  let url = status.copy.posterURL(on: remote, maxHeight: 540)
            else { return nil }
            return PosterLoader.Source(url: url, isOnline: status.health.isOnline)
        }
    }

    var body: some View {
        Color.gray.opacity(0.18)
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "film")
                            .font(.title)
                        Text(entry.movie.title)
                            .font(.caption)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                    }
                    .foregroundStyle(.secondary)
                    .padding(8)
                }
            }
            .clipped()
            // Tried again when a server comes back, for a poster not yet saved.
            .task(id: sources) {
                if let loaded = await app.posters.poster(from: sources) { image = loaded }
            }
    }
}
