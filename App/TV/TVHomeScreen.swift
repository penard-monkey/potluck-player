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
import WatchHistory

/// The tabs along the top of the TV's screen.
enum TVTab: Hashable {
    case films, shows, search, servers
}

/// The first screen: films, shows, search and the servers, as tabs.
struct TVHomeScreen: View {
    @Environment(AppModel.self) private var app
    @State private var tab: TVTab = .films

    var body: some View {
        TabView(selection: $tab) {
            Tab("Films", systemImage: "film", value: TVTab.films) {
                TVLibraryScreen(section: .films)
            }
            Tab("Shows", systemImage: "tv", value: TVTab.shows) {
                TVLibraryScreen(section: .shows)
            }
            Tab("Search", systemImage: "magnifyingglass", value: TVTab.search) {
                TVSearchScreen()
            }
            Tab("Servers", systemImage: troubled ? "exclamationmark.triangle" : "server.rack", value: TVTab.servers) {
                TVServersScreen()
            }
        }
        .onChange(of: tab) { _, tab in
            if tab == .films { app.section = .films }
            if tab == .shows { app.section = .shows }
        }
        // Asked for from elsewhere: a launch request, or an empty library's
        // button.
        .onChange(of: app.section, initial: true) { _, section in
            if tab == .films || tab == .shows { tab = section == .films ? .films : .shows }
        }
        .onChange(of: app.showsServers, initial: true) { _, wanted in
            guard wanted else { return }
            tab = .servers
            app.showsServers = false
        }
    }

    private var troubled: Bool {
        app.remotes.contains {
            switch app.health(of: $0.id) {
            case .offline, .needsSignIn: true
            // Reconnecting is kept quiet: its titles still play.
            case .online, .unknown, .reconnecting: false
            }
        }
    }
}

/// The merged catalog as a grid of posters, films or shows, under the row
/// of things to carry on with. A title with no online copy is greyed out
/// with the reason.
struct TVLibraryScreen: View {
    @Environment(AppModel.self) private var app
    let section: LibrarySection

    private var isEmpty: Bool { app.entries.isEmpty && app.showEntries.isEmpty }

    private var sectionIsEmpty: Bool {
        section == .films ? app.entries.isEmpty : app.showEntries.isEmpty
    }

    /// Remotes that are not online, which explain greyed-out titles.
    private var troubled: [Remote] {
        app.remotes.filter {
            switch app.health(of: $0.id) {
            case .offline, .needsSignIn, .reconnecting: true
            case .online, .unknown: false
            }
        }
    }

    var body: some View {
        if app.remotes.isEmpty, isEmpty {
            ContentUnavailableView {
                Label("No servers yet", systemImage: "server.rack")
            } description: {
                Text("""
                Everyone brings their own films. Servers you add in Potluck Player on your iPhone, iPad or Mac \
                appear here by themselves, through iCloud Keychain. You can also add one here.
                """)
            } actions: {
                Button("Servers") { app.showsServers = true }
            }
        } else if isEmpty {
            ContentUnavailableView(
                app.hasLoadedLibrary ? "Nothing here yet" : "Loading…",
                systemImage: "film.stack",
                description: Text("Films and shows appear once one of your servers has answered.")
            )
        } else if sectionIsEmpty {
            ContentUnavailableView(
                section == .films ? "No films" : "No shows",
                systemImage: section == .films ? "film.stack" : "tv",
                description: Text("None of your servers has any.")
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 44) {
                    if !troubled.isEmpty {
                        TVServerTrouble(remotes: troubled)
                    }
                    if !app.continueWatching.isEmpty {
                        TVContinueWatchingRow(items: app.continueWatching)
                    }
                    TVFavouritesRow(section: section)
                    TVPosterGrid(films: section == .films ? app.entries : [], shows: section == .shows ? app.showEntries : [])
                }
            }
        }
    }
}

/// Posters in a grid: films, shows, or both.
struct TVPosterGrid: View {
    var films: [LibraryEntry] = []
    var shows: [ShowEntry] = []

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 240, maximum: 260), spacing: 48, alignment: .top)],
            spacing: 56
        ) {
            ForEach(films) { entry in
                TVFilmLink(entry: entry)
            }
            ForEach(shows) { entry in
                TVShowLink(entry: entry)
            }
        }
    }
}

/// A film's poster that opens its page, and holds a menu to make it a
/// favourite or mark it watched.
struct TVFilmLink: View {
    @Environment(AppModel.self) private var app
    let entry: LibraryEntry

    var body: some View {
        let isPlayed = app.watchEntry(for: entry.movie)?.isPlayed == true
        NavigationLink(value: Route.title(entry.id)) {
            TVPosterCard(entry: entry)
        }
        .buttonStyle(.card)
        .contextMenu {
            FavouriteMenuItem(movie: entry.movie)
            Button(isPlayed ? "Mark as Unwatched" : "Mark as Watched") {
                app.setPlayed(!isPlayed, for: entry.movie)
            }
        }
    }
}

/// A show's poster that opens its page, with the same menu.
struct TVShowLink: View {
    @Environment(AppModel.self) private var app
    let entry: ShowEntry

    var body: some View {
        let isWatched = app.isWatched(entry)
        NavigationLink(value: Route.show(entry.id)) {
            TVShowCard(entry: entry)
        }
        .buttonStyle(.card)
        .contextMenu {
            FavouriteMenuItem(show: entry.show)
            Button(isWatched ? "Mark Show as Unwatched" : "Mark Show as Watched") {
                app.setPlayed(!isWatched, for: entry.episodes)
            }
        }
    }
}

/// The favourite films or shows, most recently added first, in a row above
/// the grid. Nothing is shown when there are none.
private struct TVFavouritesRow: View {
    @Environment(AppModel.self) private var app
    let section: LibrarySection

    var body: some View {
        let films = section == .films ? app.favouriteFilms : []
        let shows = section == .shows ? app.favouriteShows : []
        if !films.isEmpty || !shows.isEmpty {
            VStack(alignment: .leading, spacing: 20) {
                Text("Favourites")
                    .font(.headline)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 48) {
                        ForEach(films) { entry in
                            TVFilmLink(entry: entry).frame(width: 250)
                        }
                        ForEach(shows) { entry in
                            TVShowLink(entry: entry).frame(width: 250)
                        }
                    }
                }
                .scrollClipDisabled()
            }
            // A row narrower than the screen is missed when moving down from
            // the far right without this.
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
        }
    }
}

/// Says which servers are away or reconnecting, above the grid.
private struct TVServerTrouble: View {
    @Environment(AppModel.self) private var app
    let remotes: [Remote]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(remotes) { remote in
                let health = app.health(of: remote.id)
                HStack(spacing: 14) {
                    Circle().fill(health.color).frame(width: 14, height: 14)
                    Text("\(app.serverName(remote.id)): \(health.summary)")
                        .font(.callout)
                }
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// One film in the grid.
struct TVPosterCard: View {
    @Environment(AppModel.self) private var app
    let entry: LibraryEntry

    var body: some View {
        let reason = entry.unavailableReason(serverName: app.serverName)
        let watch = app.watchEntry(for: entry.movie)

        TVCardLayout(
            title: entry.movie.title,
            line: entry.movie.year.map { String($0) },
            reason: reason
        ) {
            PosterImage(title: entry.movie.title, sources: app.posterSources(for: entry))
                .overlay(alignment: .topTrailing) {
                    if watch?.isPlayed == true { TVWatchedMark() }
                }
                .overlay(alignment: .topLeading) {
                    if app.isFavourite(entry.movie) { FavouriteMark() }
                }
                .overlay(alignment: .bottom) {
                    if let watch, !watch.isPlayed, watch.position > 0, let length = watch.duration ?? entry.movie.runtime,
                       length > 0
                    {
                        TVProgressBar(value: min(1, watch.position / length))
                    }
                }
        }
    }
}

/// One show in the grid.
struct TVShowCard: View {
    @Environment(AppModel.self) private var app
    let entry: ShowEntry

    var body: some View {
        TVCardLayout(
            title: entry.show.title,
            line: entry.availabilitySummary,
            reason: entry.unavailableReason(health: { app.health(of: $0) }, serverName: app.serverName)
        ) {
            PosterImage(title: entry.show.title, systemImage: "tv", sources: app.posterSources(for: entry))
                .overlay(alignment: .topTrailing) {
                    if app.isWatched(entry) { TVWatchedMark() }
                }
                .overlay(alignment: .topLeading) {
                    if app.isFavourite(entry.show) { FavouriteMark() }
                }
        }
    }
}

/// A poster with its name under it, greyed with the reason when it cannot
/// be played.
private struct TVCardLayout<Poster: View>: View {
    let title: String
    let line: String?
    let reason: String?
    @ViewBuilder var poster: Poster

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            poster
                .saturation(reason == nil ? 1 : 0)
                .opacity(reason == nil ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .lineLimit(reason == nil ? 2 : 1)
                    .foregroundStyle(reason == nil ? .primary : .secondary)
                if let reason {
                    Label(reason, systemImage: "wifi.slash")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else if let line {
                    Text(line)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        }
        .accessibilityElement(children: .combine)
    }
}

struct TVWatchedMark: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .green)
            .font(.title3)
            .padding(10)
    }
}

/// How far through something is, along the bottom of its picture.
struct TVProgressBar: View {
    let value: Double
    /// False where it is not drawn over a picture.
    var isOverPicture = true

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Color.white.opacity(0.3)
                Color.white.frame(width: geometry.size.width * value)
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
        .padding(isOverPicture ? 10 : 0)
        .background(.black.opacity(isOverPicture ? 0.45 : 0))
    }
}

/// What to carry on with, in a row above the grid: the next episode of each
/// show the person has started, and films stopped partway through.
private struct TVContinueWatchingRow: View {
    @Environment(AppModel.self) private var app
    let items: [ContinueItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Continue Watching")
                .font(.headline)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(items) { item in
                        Button {
                            open(item)
                        } label: {
                            TVContinueCard(item: item)
                        }
                        .buttonStyle(.card)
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
            .scrollClipDisabled()
        }
        .focusSection()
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

private struct TVContinueCard: View {
    @Environment(AppModel.self) private var app
    let item: ContinueItem

    var body: some View {
        let reason = reason
        HStack(alignment: .top, spacing: 20) {
            poster
                .frame(width: 120)
                .saturation(reason == nil ? 1 : 0)
                .opacity(reason == nil ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                    .foregroundStyle(reason == nil ? .primary : .secondary)
                Text(line)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                if let reason {
                    Label(reason, systemImage: "wifi.slash")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else if let place {
                    TVProgressBar(value: min(1, place.position / place.length), isOverPicture: false)
                    Text("\(max(0, place.length - place.position).formattedAsLength) left")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Next", systemImage: "play.fill")
                        .font(.caption2.weight(.semibold))
                }
            }
            .padding(.vertical, 14)
            .padding(.trailing, 16)
            Spacer(minLength: 0)
        }
        .frame(width: 520, height: 180, alignment: .topLeading)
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
}

/// Films and shows by name, original title, people, genres, studios,
/// collections, tags and overview. Typing with a remote is slow, so it
/// finds as each letter is entered.
struct TVSearchScreen: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""

    private var words: String { search.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        let films = words.isEmpty ? [] : app.films(matching: words)
        let shows = words.isEmpty ? [] : app.shows(matching: words)
        ScrollView {
            if words.isEmpty {
                Text("Search films and shows by title, person or genre.")
                    .foregroundStyle(.secondary)
                    .padding(.top, 60)
            } else if films.isEmpty, shows.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                TVPosterGrid(films: films, shows: shows)
            }
        }
        .searchable(text: $search, prompt: "Films and shows")
    }
}
