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

/// The merged catalog as a grid of posters: every film, every show, or
/// both found by words, each with its own filters and order kept between
/// launches. A title with no online copy is greyed out with the reason, and
/// becomes playable again by itself when a server holding it comes back.
struct LibraryScreen: View {
    @Environment(AppModel.self) private var app
    let scope: BrowseScope
    @State private var localText = ""
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isCompact: Bool { sizeClass == .compact }
    #else
    private let isCompact = false
    #endif

    /// The search screen's words are the app's, so a launch request can
    /// type them; the grids keep their own.
    private var text: Binding<String> {
        @Bindable var app = app
        return scope == .search ? $app.searchText : $localText
    }

    private var words: String { text.wrappedValue.trimmingCharacters(in: .whitespaces) }

    private var filters: LibraryFilters { app.filters(for: scope) }

    private var filterCount: Int { filters.count(countingKinds: scope == .search) }

    /// Found by title, original title, people, genres, studios,
    /// collections, tags and overview, in the grid's order.
    private var items: [CatalogItem] { app.items(in: scope, text: words) }

    private var title: String {
        switch scope {
        case .films: "Films"
        case .shows: "Shows"
        case .search: "Search"
        }
    }

    private var scopeIsEmpty: Bool {
        switch scope {
        case .films: app.entries.isEmpty
        case .shows: app.showEntries.isEmpty
        case .search: app.entries.isEmpty && app.showEntries.isEmpty
        }
    }

    /// On the iPad the Search tab's field is always there, under the title:
    /// left to itself, iPadOS folds it into a button when the iPad is
    /// upright. On the iPhone it already opens with its field.
    private var searchPlacement: SearchFieldPlacement {
        #if os(iOS)
        if scope == .search, UIDevice.current.userInterfaceIdiom == .pad { return .navigationBarDrawer(displayMode: .always) }
        #endif
        return .automatic
    }

    /// The search screen waits for words or a filter before listing.
    private var waitsForQuery: Bool { scope == .search && words.isEmpty && filterCount == 0 }

    var body: some View {
        Group {
            if let empty = LibraryEmptyState(app: app) {
                empty
            } else if scopeIsEmpty {
                ContentUnavailableView(
                    scope == .films ? "No films" : "No shows",
                    systemImage: scope == .films ? "film.stack" : "tv",
                    description: Text("None of your servers has any.")
                )
            } else if waitsForQuery {
                SearchSuggestions()
            } else {
                let items = items
                let collections = scope == .search ? app.collections(foundBy: words) : []
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if filterCount > 0 {
                            ActiveFiltersBar(count: filterCount, found: items.count) {
                                app.browseFilters[scope] = nil
                            } edit: {
                                showsFilters.wrappedValue = true
                            }
                        }
                        if !collections.isEmpty { FoundCollections(collections: collections) }
                        if items.isEmpty {
                            // A collection may be all there is.
                            if collections.isEmpty { nothingFound }
                        } else {
                            ItemGrid(items: items)
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle(title)
        #if !os(macOS)
        .navigationBarTitleDisplayMode(scope == .search ? .large : .inline)
        #endif
        .searchable(
            text: text, placement: searchPlacement,
            prompt: scope == .search ? "Titles, people, genres, studios" : "Titles, people, genres"
        )
        .toolbar {
            if !scopeIsEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showsFilters.wrappedValue.toggle()
                    } label: {
                        Label(
                            filterCount > 0 ? "Filters (\(filterCount))" : "Filters",
                            systemImage: filterCount > 0
                                ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
                        )
                    }
                    .help("Filters")
                }
                ToolbarItem(placement: .primaryAction) {
                    SortMenu(sort: sortBinding)
                }
            }
            ToolbarItem(placement: .primaryAction) { ServersButton() }
        }
        // Beside the grid where there is room, a sheet on the iPhone.
        .inspector(isPresented: isCompact ? .constant(false) : showsFilters) {
            FilterForm(scope: scope)
                .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
        }
        .sheet(isPresented: isCompact ? showsFilters : .constant(false)) {
            FilterForm(scope: scope, isSheet: true)
                .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder
    private var nothingFound: some View {
        if words.isEmpty {
            ContentUnavailableView {
                Label("Nothing matches the filters", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("Loosen a filter, or reset them all.")
            } actions: {
                Button("Reset Filters") { app.browseFilters[scope] = nil }
            }
        } else {
            ContentUnavailableView.search(text: words)
        }
    }

    private var showsFilters: Binding<Bool> {
        let scope = scope
        return Binding { app.filterPanels.contains(scope) } set: { shown in
            if shown { app.filterPanels.insert(scope) } else { app.filterPanels.remove(scope) }
        }
    }

    /// The grid's order, kept in the app model.
    private var sortBinding: Binding<LibrarySort> {
        let scope = scope
        return Binding { app.sort(for: scope) } set: { app.setSort($0, for: scope) }
    }
}

/// What the screens show before there is anything to browse: no servers
/// yet, or nothing loaded yet. Nil once there is a catalog.
struct LibraryEmptyState: View {
    @Environment(AppModel.self) private var environmentApp
    private let noServers: Bool
    private let loaded: Bool

    init?(app: AppModel) {
        guard app.entries.isEmpty, app.showEntries.isEmpty else { return nil }
        noServers = app.remotes.isEmpty
        loaded = app.hasLoadedLibrary
    }

    var body: some View {
        if noServers {
            ContentUnavailableView {
                Label("No servers yet", systemImage: "server.rack")
            } description: {
                Text("Everyone brings their own films. Add a Jellyfin server to see what is on it.")
            } actions: {
                Button("Add a Server") { environmentApp.showsServers = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView(
                loaded ? "Nothing here yet" : "Loading…",
                systemImage: "film.stack",
                description: Text("Films and shows appear once one of your servers has answered.")
            )
        }
    }
}

/// The collections a search finds by name, above its films and shows.
private struct FoundCollections: View {
    let collections: [LibraryIndex.Collection]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Collections")
                .font(.title3.weight(.semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(collections) { CollectionLink(collection: $0).frame(width: RowMetrics.posterWidth) }
                }
            }
            Text("Films and Shows")
                .font(.title3.weight(.semibold))
                .padding(.top, 8)
        }
    }
}

/// How many filters are set and how many titles they leave, with a way to
/// change them or take them all off.
private struct ActiveFiltersBar: View {
    let count: Int
    let found: Int
    let reset: () -> Void
    let edit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: edit) {
                Label(
                    "\(count == 1 ? "1 filter" : "\(count) filters") · \(found == 1 ? "1 title" : "\(found) titles")",
                    systemImage: "line.3.horizontal.decrease.circle.fill"
                )
            }
            .buttonStyle(.borderless)
            Spacer()
            Button("Reset", action: reset)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .font(.callout)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// The search screen before anything is typed: genres to browse.
private struct SearchSuggestions: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Find films and shows by title, person, genre or studio, or set filters.")
                    .foregroundStyle(.secondary)
                Text("Genres")
                    .font(.title3.weight(.semibold))
                    .padding(.top, 8)
                GenreChips(genres: app.browse.genresByCount.map(\.name), wraps: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
    }
}

/// The servers screen, from a screen's toolbar. A warning sign while a
/// server is away.
struct ServersButton: View {
    @Environment(AppModel.self) private var app

    private var troubled: Bool {
        app.remotes.contains {
            switch app.health(of: $0.id) {
            case .offline, .needsSignIn: true
            // Reconnecting is kept quiet: its titles still play.
            case .online, .unknown, .reconnecting: false
            }
        }
    }

    var body: some View {
        Button {
            app.showsServers = true
        } label: {
            Label("Servers", systemImage: troubled ? "exclamationmark.triangle" : "server.rack")
        }
        .help("Servers")
    }
}

/// Films and shows as a grid of posters.
struct ItemGrid: View {
    let items: [CatalogItem]

    var body: some View {
        PosterGrid {
            ForEach(items) { ItemLink(item: $0) }
        }
    }
}

/// Posters in as many columns as fit.
struct PosterGrid<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 128, maximum: 190), spacing: 16, alignment: .top)],
            spacing: 22
        ) {
            content
        }
    }
}

/// A film's or show's poster, opening its page, with its menu.
struct ItemLink: View {
    let item: CatalogItem
    /// Shown under the title in place of the year, such as a character.
    var caption: String?

    var body: some View {
        NavigationLink(value: item.route) {
            switch item {
            case let .movie(entry): PosterCard(entry: entry, caption: caption)
            case let .show(entry): ShowCard(entry: entry, caption: caption)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            PlayAtPosterMenu(item: item)
            switch item {
            case let .movie(entry):
                FavouriteMenuItem(movie: entry.movie)
                AddToPlaylistMenu(ids: entry.movie.playlistItemIDs)
                DownloadMenuItems(target: .film(entry))
            case let .show(entry):
                FavouriteMenuItem(show: entry.show)
                AddToPlaylistMenu(ids: entry.show.playlistItemIDs)
            }
        }
    }
}

/// The grid's order: a field, and which way.
struct SortMenu: View {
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

/// Says which servers are away or reconnecting, above the home screen.
/// Opens the servers screen.
struct ServerTroubleBanner: View {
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
                        Text("\(app.serverName(remote.id)): \(health.summary)")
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
    var caption: String?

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
                    if let watch, watch.position > 0, let length = watch.duration ?? entry.movie.runtime,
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
            } else if let line = caption ?? entry.movie.year.map({ String($0) }) {
                Text(line)
                    .lineLimit(2)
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
    var caption: String?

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
                Text(caption ?? entry.availabilitySummary)
                    .lineLimit(2)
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
struct ContinueWatchingRow: View {
    @Environment(AppModel.self) private var app
    let items: [ContinueItem]

    var body: some View {
        BrowseRow(title: "Continue Watching") {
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
                        if entry.isPlayable {
                            Menu("Play At") { PlayAtItems(file: PlayableFile(entry)) { app.play(entry) } }
                        }
                        Button("Go to Film") { app.path = [.title(entry.id)] }
                        FavouriteMenuItem(movie: entry.movie)
                        AddToPlaylistMenu(ids: entry.movie.playlistItemIDs)
                        DownloadMenuItems(target: .film(entry))
                    case let .episode(next, show):
                        if next.episode.isPlayable {
                            Menu("Play At") {
                                PlayAtItems(file: PlayableFile(next.episode)) { app.play(next.episode, of: show) }
                            }
                        }
                        Button("Go to Show") { app.path = [.show(show.id)] }
                        FavouriteMenuItem(show: show.show)
                        AddToPlaylistMenu(ids: show.show.playlistItemIDs)
                        DownloadMenuItems(target: .episode(next.episode, of: show))
                    }
                }
            }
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
