// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import HealthChecks
import Merging
import Remotes
import Search
import SwiftUI
import WatchHistory

/// The merged catalog as a grid of posters, films or shows. A title with no
/// online copy is greyed out with the reason, and becomes playable again by
/// itself when a server holding it comes back.
struct LibraryScreen: View {
    @Environment(AppModel.self) private var app

    private var words: String { app.searchText.trimmingCharacters(in: .whitespaces) }

    /// Found by title, original title, people, genres, studios,
    /// collections, tags and overview, in the section's order.
    private var films: [LibraryEntry] { app.films(matching: words) }

    private var shows: [ShowEntry] { app.shows(matching: words) }

    private var isEmpty: Bool { app.entries.isEmpty && app.showEntries.isEmpty }

    private var sectionIsEmpty: Bool {
        app.section == .films ? app.entries.isEmpty : app.showEntries.isEmpty
    }

    private var nothingFound: Bool {
        app.section == .films ? films.isEmpty : shows.isEmpty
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
        @Bindable var app = app
        Group {
            if app.remotes.isEmpty, isEmpty {
                ContentUnavailableView {
                    Label("No servers yet", systemImage: "server.rack")
                } description: {
                    Text("Everyone brings their own films. Add a Jellyfin server to see what is on it.")
                } actions: {
                    Button("Add a Server") { app.showsServers = true }
                        .buttonStyle(.borderedProminent)
                }
            } else if isEmpty {
                ContentUnavailableView(
                    app.hasLoadedLibrary ? "Nothing here yet" : "Loading…",
                    systemImage: "film.stack",
                    description: Text("Films and shows appear once one of your servers has answered.")
                )
            } else if sectionIsEmpty {
                ContentUnavailableView(
                    app.section == .films ? "No films" : "No shows",
                    systemImage: app.section == .films ? "film.stack" : "tv",
                    description: Text("None of your servers has any.")
                )
            } else if nothingFound {
                ContentUnavailableView.search(text: app.searchText)
            } else {
                grid
            }
        }
        .navigationTitle(app.section.rawValue)
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .searchable(text: $app.searchText, prompt: "Titles, people, genres")
        .toolbar {
            if !isEmpty {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $app.section) {
                        ForEach(LibrarySection.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
            if !sectionIsEmpty {
                ToolbarItem(placement: .primaryAction) {
                    SortMenu(sort: sortBinding)
                }
            }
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

    /// The section's order, kept in the app model.
    private var sortBinding: Binding<LibrarySort> {
        let section = app.section
        return Binding { app.sort(for: section) } set: { app.sorts[section] = $0 }
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !troubled.isEmpty {
                    ServerTroubleBanner(remotes: troubled)
                }
                if words.isEmpty, !app.continueWatching.isEmpty {
                    ContinueWatchingRow(items: app.continueWatching)
                }
                if words.isEmpty {
                    FavouritesRow(section: app.section)
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 128, maximum: 190), spacing: 16, alignment: .top)],
                    spacing: 22
                ) {
                    switch app.section {
                    case .films:
                        ForEach(films) { entry in
                            NavigationLink(value: Route.title(entry.id)) {
                                PosterCard(entry: entry)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { FavouriteMenuItem(movie: entry.movie) }
                        }
                    case .shows:
                        ForEach(shows) { entry in
                            NavigationLink(value: Route.show(entry.id)) {
                                ShowCard(entry: entry)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { FavouriteMenuItem(show: entry.show) }
                        }
                    }
                }
            }
            .padding()
        }
    }
}

/// Says which servers are away, above the grid. Opens the servers screen.
/// The grid's order: a field, and which way.
private struct SortMenu: View {
    @Binding var sort: LibrarySort

    var body: some View {
        Menu {
            Picker("Sort By", selection: field) {
                ForEach(LibrarySort.Field.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            if sort.field != .random {
                let labels = sort.field.directionLabels
                Picker("Order", selection: $sort.ascending) {
                    Text(labels.ascending).tag(true)
                    Text(labels.descending).tag(false)
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .help("Sort by \(sort.field.label)")
    }

    /// Choosing a field starts it in its usual direction: names from A,
    /// dates from the newest, scores from the highest.
    private var field: Binding<LibrarySort.Field> {
        Binding { sort.field } set: { sort = LibrarySort($0) }
    }
}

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
            PosterImage(title: entry.movie.title, sources: app.posterSources(for: entry))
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
                .overlay(alignment: .topLeading) {
                    if app.isFavourite(entry.movie) { FavouriteMark() }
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

/// One show in the grid.
struct ShowCard: View {
    @Environment(AppModel.self) private var app
    let entry: ShowEntry

    var body: some View {
        let reason = entry.unavailableReason(health: { app.health(of: $0) }, serverName: app.serverName)

        VStack(alignment: .leading, spacing: 6) {
            PosterImage(title: entry.show.title, systemImage: "tv", sources: app.posterSources(for: entry))
                .saturation(reason == nil ? 1 : 0)
                .opacity(reason == nil ? 1 : 0.45)
                .overlay(alignment: .topTrailing) {
                    if app.isWatched(entry) {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .green)
                            .font(.title3)
                            .padding(6)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if app.isFavourite(entry.show) { FavouriteMark() }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))

            Text(entry.show.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .foregroundStyle(reason == nil ? .primary : .secondary)

            if let reason {
                Label(reason, systemImage: "wifi.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            } else {
                Text(entry.availabilitySummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// What to carry on with, in a row above the grid: the next episode of each
/// show the person has started, and films stopped partway through.
private struct ContinueWatchingRow: View {
    @Environment(AppModel.self) private var app
    let items: [ContinueItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Continue Watching")
                .font(.title3.weight(.semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        Button {
                            open(item)
                        } label: {
                            ContinueCard(item: item)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            switch item {
                            case let .film(entry, _):
                                Button("Go to Film") { app.path = [.title(entry.id)] }
                                FavouriteMenuItem(movie: entry.movie)
                            case let .episode(_, show):
                                Button("Go to Show") { app.path = [.show(show.id)] }
                                FavouriteMenuItem(show: show.show)
                            }
                        }
                    }
                }
            }
            Divider().padding(.top, 6)
        }
    }

    /// Plays it when it can be played, and opens its page when it cannot.
    private func open(_ item: ContinueItem) {
        switch item {
        case let .film(entry, _):
            if entry.isPlayable { app.play(entry) } else { app.path = [.title(entry.id)] }
        case let .episode(next, show):
            if next.episode.isPlayable { app.play(next.episode, of: show) } else { app.path = [.show(show.id)] }
        }
    }
}

private struct ContinueCard: View {
    @Environment(AppModel.self) private var app
    let item: ContinueItem

    var body: some View {
        let reason = reason
        HStack(alignment: .top, spacing: 10) {
            poster
                .frame(width: 64)
                .saturation(reason == nil ? 1 : 0)
                .opacity(reason == nil ? 1 : 0.45)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .foregroundStyle(reason == nil ? .primary : .secondary)
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let reason {
                    Label(reason, systemImage: "wifi.slash")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else if let progress {
                    ProgressView(value: progress)
                        .padding(.top, 2)
                    Text(left)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Next", systemImage: "play.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(width: 250, height: 112, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var poster: some View {
        switch item {
        case let .film(entry, _):
            PosterImage(title: entry.movie.title, sources: app.posterSources(for: entry))
        case let .episode(_, show):
            PosterImage(title: show.show.title, systemImage: "tv", sources: app.posterSources(for: show))
        }
    }

    private var title: String {
        switch item {
        case let .film(entry, _): entry.movie.title
        case let .episode(_, show): show.show.title
        }
    }

    private var line: String {
        switch item {
        case let .film(entry, _): entry.movie.year.map { String($0) } ?? "Film"
        case let .episode(next, _): next.episode.episode.label
        }
    }

    private var reason: String? {
        switch item {
        case let .film(entry, _): entry.unavailableReason(serverName: app.serverName)
        case let .episode(next, _): next.episode.unavailableReason(serverName: app.serverName)
        }
    }

    /// Position and length, for something stopped partway through.
    private var place: (position: TimeInterval, length: TimeInterval)? {
        switch item {
        case let .film(entry, watch):
            guard let length = watch.duration ?? entry.movie.runtime, length > 0 else { return nil }
            return (watch.position, length)
        case let .episode(next, _):
            guard next.position > 0,
                  let length = app.watchEntry(for: next.episode.episode)?.duration ?? next.episode.episode.runtime,
                  length > 0
            else { return nil }
            return (next.position, length)
        }
    }

    private var progress: Double? {
        place.map { min(1, $0.position / $0.length) }
    }

    private var left: String {
        place.map { "\(max(0, $0.length - $0.position).formattedAsLength) left" } ?? ""
    }
}

/// The favourite films or shows, most recently added first, in a row above
/// the grid. Nothing is shown when there are none.
private struct FavouritesRow: View {
    @Environment(AppModel.self) private var app
    let section: LibrarySection

    var body: some View {
        let films = section == .films ? app.favouriteFilms : []
        let shows = section == .shows ? app.favouriteShows : []
        if !films.isEmpty || !shows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Favourites")
                    .font(.title3.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(films) { entry in
                            NavigationLink(value: Route.title(entry.id)) {
                                PosterCard(entry: entry).frame(width: 120)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { FavouriteMenuItem(movie: entry.movie) }
                        }
                        ForEach(shows) { entry in
                            NavigationLink(value: Route.show(entry.id)) {
                                ShowCard(entry: entry).frame(width: 120)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { FavouriteMenuItem(show: entry.show) }
                        }
                    }
                }
                Divider().padding(.top, 6)
            }
        }
    }
}
