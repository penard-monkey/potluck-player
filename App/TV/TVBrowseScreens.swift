// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Merging
import Remotes
import Search
import SwiftUI

// The TV's browsing: the home tab's rows, and the pages of a genre, a
// person and a collection, with the lists of genres and collections. The
// same rows and pages as the other platforms' (HomeScreen,
// BrowseScreens), laid out for the focus.

enum TVMetrics {
    /// The width of a poster in a row.
    static let posterWidth: CGFloat = 250
}

/// The home tab: rows to browse, from what to carry on with to the largest
/// genres. A row with more than it shows ends with "See All".
struct TVBrowseHome: View {
    @Environment(AppModel.self) private var app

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
        if let empty = TVLibraryEmptyState(app: app) {
            empty
        } else {
            rows
        }
    }

    private var rows: some View {
        let browse = app.browse
        let length = BrowseSnapshot.rowLength
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 60) {
                if !troubled.isEmpty {
                    TVServerTrouble(remotes: troubled)
                }
                if !app.continueWatching.isEmpty {
                    TVContinueWatchingRow(items: app.continueWatching)
                }
                TVFavouritesRow()
                TVPlaylistsRow()
                if !browse.recentlyAddedFilms.isEmpty {
                    TVRow(
                        title: "Recently Added Films",
                        seeAll: browse.recentlyAddedFilms.count > length ? .recentlyAdded : nil
                    ) {
                        ForEach(browse.recentlyAddedFilms.prefix(length)) { entry in
                            TVFilmLink(entry: entry).frame(width: TVMetrics.posterWidth)
                        }
                    }
                }
                if !browse.newEpisodes.isEmpty {
                    TVRow(
                        title: "New Episodes",
                        seeAll: browse.newEpisodes.count > length ? .newEpisodes : nil
                    ) {
                        ForEach(browse.newEpisodes.prefix(length)) { entry in
                            TVShowLink(entry: entry, caption: entry.newestEpisodeLine)
                                .frame(width: TVMetrics.posterWidth)
                        }
                    }
                }
                ForEach(browse.genreRows) { row in
                    TVRow(title: row.genre.name, seeAll: .genre(row.genre.name)) {
                        ForEach(row.items) { item in
                            TVItemLink(item: item).frame(width: TVMetrics.posterWidth)
                        }
                    }
                }
                if !browse.collections.isEmpty {
                    TVRow(title: "Collections", seeAll: .collections) {
                        ForEach(browse.collections.prefix(length)) { collection in
                            TVCollectionLink(collection: collection).frame(width: TVMetrics.posterWidth)
                        }
                    }
                }
                if !browse.genresByCount.isEmpty {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Browse by Genre")
                            .font(.headline)
                        TVGenreButtons(genres: browse.genresByCount.map(\.name), allGenres: true)
                    }
                }
            }
            .padding(.bottom, 40)
        }
    }
}

/// A titled row that scrolls sideways, ending with "See All" when there is
/// more.
struct TVRow<Content: View>: View {
    let title: String
    var seeAll: Route?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .font(.headline)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 48) {
                    content
                    if let seeAll {
                        TVSeeAllCard(route: seeAll)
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

/// The last card of a row: everything in it, on a page of its own.
private struct TVSeeAllCard: View {
    let route: Route

    var body: some View {
        NavigationLink(value: route) {
            VStack(spacing: 14) {
                Image(systemName: "square.grid.3x3.fill")
                    .font(.title)
                Text("See All")
                    .font(.callout.weight(.semibold))
            }
            .foregroundStyle(.secondary)
            // As tall as a poster with its name under it.
            .frame(width: TVMetrics.posterWidth, height: TVMetrics.posterWidth * 3 / 2 + 118)
            .background(.gray.opacity(0.18))
        }
        .buttonStyle(.card)
    }
}

/// Genres as buttons that open the genre's page, wrapped over as many
/// lines as they need. With `allGenres`, the list of every genre first.
struct TVGenreButtons: View {
    let genres: [String]
    var allGenres = false

    var body: some View {
        FlowLayout(spacing: 24) {
            if allGenres {
                NavigationLink(value: Route.genres) {
                    Label("All Genres", systemImage: "list.bullet")
                }
            }
            ForEach(genres, id: \.self) { genre in
                NavigationLink(value: Route.genre(genre)) {
                    Text(genre)
                }
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }
}

/// A collection's poster and name, opening its page.
struct TVCollectionLink: View {
    @Environment(AppModel.self) private var app
    let collection: LibraryIndex.Collection

    var body: some View {
        NavigationLink(value: Route.collection(collection.id)) {
            TVCardLayout(title: collection.displayName, line: collection.countLine, reason: nil) {
                PosterImage(
                    title: collection.displayName,
                    systemImage: "square.stack",
                    sources: app.posterSources(for: collection)
                )
            }
        }
        .buttonStyle(.card)
    }
}

/// A person's picture and name, opening their page.
struct TVPersonLink: View {
    @Environment(AppModel.self) private var app
    let person: MergedPerson

    var body: some View {
        NavigationLink(value: Route.person(person.name)) {
            VStack(spacing: 10) {
                PersonPicture(name: person.name, sources: app.personImageSources(person.copies, maxHeight: 360))
                    .frame(width: 170, height: 170)
                Text(person.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                Text(person.role ?? " ")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .multilineTextAlignment(.center)
            .padding(.vertical, 20)
            .padding(.horizontal, 12)
            .frame(width: 230)
        }
        .buttonStyle(.card)
    }
}

/// A page's title, at its top.
struct TVPageHeader: View {
    let title: String
    var line: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title2.bold())
                .lineLimit(2)
            if let line, !line.isEmpty {
                Text(line)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Pages

/// A genre's films and shows, in the order of its Sort menu.
struct TVGenreScreen: View {
    @Environment(AppModel.self) private var app
    let name: String
    @State private var kinds: LibraryFilters.Kinds = .both

    var body: some View {
        @Bindable var app = app
        let genre = app.index?.genres.first { MatchName($0.name) == MatchName(name) }
        let films = genre?.movieCount ?? 0
        let shows = genre?.showCount ?? 0
        let items = app.run(LibraryQuery(filters: LibraryFilters(kinds: kinds, genres: [name]), sort: app.pageSort))
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                TVPageHeader(title: name, line: genre?.countLine)
                HStack(spacing: 40) {
                    if films > 0, shows > 0 {
                        Picker("Show", selection: $kinds) {
                            Text("All").tag(LibraryFilters.Kinds.both)
                            Text("Films").tag(LibraryFilters.Kinds.films)
                            Text("Shows").tag(LibraryFilters.Kinds.shows)
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    TVSortMenu(sort: $app.pageSort)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
                if items.isEmpty {
                    ContentUnavailableView(
                        "Nothing in \(name)",
                        systemImage: "film.stack",
                        description: Text("No film or show on your servers has this genre now.")
                    )
                } else {
                    TVItemGrid(items: items)
                }
            }
        }
    }
}

/// Every genre, by name, with how many films and shows have it.
struct TVGenresScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let genres = app.browse.genresByCount.sorted { $0.id < $1.id }
        if genres.isEmpty {
            ContentUnavailableView(
                "No genres",
                systemImage: "theatermasks",
                description: Text("Your servers give no genres for their films and shows.")
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    TVPageHeader(title: "Genres")
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 380, maximum: 440), spacing: 40, alignment: .top)],
                        spacing: 40
                    ) {
                        ForEach(genres) { genre in
                            NavigationLink(value: Route.genre(genre.name)) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(genre.name)
                                        .font(.callout.weight(.semibold))
                                        .lineLimit(1)
                                    Text(genre.countLine)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(24)
                            }
                            .buttonStyle(.card)
                        }
                    }
                }
            }
        }
    }
}

/// Every collection with something in it, by name.
struct TVCollectionsScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let collections = app.browse.collections
        if collections.isEmpty {
            ContentUnavailableView(
                "No collections",
                systemImage: "square.stack",
                description: Text("Collections appear when a server groups films, or films share one on TMDB.")
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    TVPageHeader(title: "Collections")
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 240, maximum: 260), spacing: 48, alignment: .top)],
                        spacing: 56
                    ) {
                        ForEach(collections) { TVCollectionLink(collection: $0) }
                    }
                }
            }
        }
    }
}

/// A collection's films and shows, in the collection's order: films by
/// release date, then shows.
struct TVCollectionScreen: View {
    @Environment(AppModel.self) private var app
    let id: CollectionID

    var body: some View {
        if let collection = app.index?.collection(id), collection.movies.count + collection.shows.count > 0 {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    TVPageHeader(title: collection.displayName, line: collection.countLine)
                    TVItemGrid(items: collection.movies.map(CatalogItem.movie) + collection.shows.map(CatalogItem.show))
                }
            }
        } else {
            ContentUnavailableView(
                "No longer in the library",
                systemImage: "square.stack",
                description: Text("Nothing in this collection is on your servers now.")
            )
        }
    }
}

/// Every recently added film, or every show by its newest episode: the
/// home rows' "See All".
struct TVTitleListScreen: View {
    @Environment(AppModel.self) private var app
    let route: Route

    var body: some View {
        let (title, items): (String, [CatalogItem]) = switch route {
        case .newEpisodes:
            ("New Episodes", app.browse.newEpisodes.map(CatalogItem.show))
        default:
            ("Recently Added Films", app.browse.recentlyAddedFilms.map(CatalogItem.movie))
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                TVPageHeader(title: title)
                TVItemGrid(items: items) { $0.show?.newestEpisodeLine }
            }
        }
    }
}

/// A person: their picture, and the films and shows on the servers that
/// credit them, by the part they had, newest first.
struct TVPersonScreen: View {
    @Environment(AppModel.self) private var app
    let name: String

    var body: some View {
        if let index = app.index {
            let credits = PersonCredits(name: name, in: index)
            ScrollView {
                VStack(alignment: .leading, spacing: 50) {
                    HStack(spacing: 40) {
                        PersonPicture(name: name, sources: app.personImageSources(index.copies(of: name)))
                            .frame(width: 220, height: 220)
                        TVPageHeader(title: name, line: credits.summary)
                    }
                    if credits.groups.isEmpty {
                        ContentUnavailableView(
                            "Nothing on your servers",
                            systemImage: "person",
                            description: Text("No film or show on your servers credits \(name) now.")
                        )
                    }
                    ForEach(credits.groups, id: \.kind) { group in
                        let captions = Dictionary(
                            group.items.map { ($0.item.id, $0.caption) },
                            uniquingKeysWith: { first, _ in first }
                        )
                        VStack(alignment: .leading, spacing: 24) {
                            Text(group.kind.heading)
                                .font(.headline)
                            TVItemGrid(items: group.items.map(\.item)) { captions[$0.id] ?? nil }
                        }
                        .focusSection()
                    }
                }
            }
        } else {
            ProgressView()
        }
    }
}

/// What a page that cannot be shown on the TV says: downloads.
struct TVUnavailableRoute: View {
    var body: some View {
        ContentUnavailableView(
            "Not on Apple TV",
            systemImage: "arrow.down.circle",
            description: Text("Downloads are kept on an iPhone, iPad or Mac.")
        )
    }
}

// MARK: A title's page, further down

/// Under a film's or a show's details: its genres, directors and writers,
/// collections, cast and titles like it. Each opens its page.
struct TVTitleExtras: View {
    @Environment(AppModel.self) private var app
    let id: CatalogItem.ID
    let metadata: MergedMetadata
    let collections: [LibraryIndex.Collection]

    var body: some View {
        let directors = metadata.people(.director)
        let writers = Array(metadata.people(.writer).prefix(4))
        let cast = Array((metadata.people(.actor) + metadata.people(.guestStar)).prefix(30))
        let related = app.index?.related(to: id) ?? []

        VStack(alignment: .leading, spacing: 60) {
            if !metadata.genres.isEmpty || !directors.isEmpty || !writers.isEmpty || !collections.isEmpty {
                FlowLayout(spacing: 24) {
                    ForEach(collections) { collection in
                        NavigationLink(value: Route.collection(collection.id)) {
                            Label("Part of \(collection.displayName)", systemImage: "square.stack")
                        }
                    }
                    ForEach(metadata.genres, id: \.self) { genre in
                        NavigationLink(value: Route.genre(genre)) { Text(genre) }
                    }
                    ForEach(directors) { person in
                        NavigationLink(value: Route.person(person.name)) {
                            Label("Directed by \(person.name)", systemImage: "megaphone")
                        }
                    }
                    ForEach(writers) { person in
                        NavigationLink(value: Route.person(person.name)) {
                            Label("Written by \(person.name)", systemImage: "pencil")
                        }
                    }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
            }
            if !cast.isEmpty {
                TVRow(title: "Cast") {
                    ForEach(cast) { TVPersonLink(person: $0) }
                }
            }
            if !related.isEmpty {
                TVRow(title: "More Like This") {
                    ForEach(related) { item in
                        TVItemLink(item: item).frame(width: TVMetrics.posterWidth)
                    }
                }
            }
        }
    }
}
