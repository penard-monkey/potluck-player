// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Merging
import Search
import SwiftUI

/// A genre's films and shows, in the order of the Sort menu.
struct GenreScreen: View {
    @Environment(AppModel.self) private var app
    let name: String
    @State private var kinds: LibraryFilters.Kinds = .both

    var body: some View {
        @Bindable var app = app
        let all = app.run(LibraryQuery(filters: LibraryFilters(genres: [name]), sort: app.pageSort))
        let films = all.count { $0.movie != nil }
        let shows = all.count - films
        let items = switch kinds {
        case .both: all
        case .films: all.filter { $0.movie != nil }
        case .shows: all.filter { $0.show != nil }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if films > 0, shows > 0 {
                    Picker("Show", selection: $kinds) {
                        Text("All (\(all.count))").tag(LibraryFilters.Kinds.both)
                        Text("Films (\(films))").tag(LibraryFilters.Kinds.films)
                        Text("Shows (\(shows))").tag(LibraryFilters.Kinds.shows)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if items.isEmpty {
                    ContentUnavailableView(
                        "Nothing in \(name)",
                        systemImage: "film.stack",
                        description: Text("No film or show on your servers has this genre now.")
                    )
                } else {
                    ItemGrid(items: items)
                }
            }
            .padding()
        }
        .navigationTitle(name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { SortMenu(sort: $app.pageSort) }
        }
    }
}

/// Every genre, by name, with how many films and shows have it.
struct GenresScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let genres = app.browse.genresByCount.sorted { $0.id < $1.id }
        Group {
            if genres.isEmpty {
                ContentUnavailableView(
                    "No genres",
                    systemImage: "theatermasks",
                    description: Text("Your servers give no genres for their films and shows.")
                )
            } else {
                List(genres) { genre in
                    NavigationLink(value: Route.genre(genre.name)) {
                        LabeledContent(genre.name, value: genre.countLine)
                    }
                }
            }
        }
        .navigationTitle("Genres")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ServersButton() }
        }
    }
}

/// Every collection with something in it, by name.
struct CollectionsScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let collections = app.browse.collections
        Group {
            if collections.isEmpty {
                ContentUnavailableView(
                    "No collections",
                    systemImage: "square.stack",
                    description: Text("Collections appear when a server groups films, or films share one on TMDB.")
                )
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 128, maximum: 190), spacing: 16, alignment: .top)],
                        spacing: 22
                    ) {
                        ForEach(collections) { CollectionLink(collection: $0) }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("Collections")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ServersButton() }
        }
    }
}

/// A collection's films and shows, in the collection's order: films by
/// release date, then shows.
struct CollectionScreen: View {
    @Environment(AppModel.self) private var app
    let id: CollectionID

    var body: some View {
        if let collection = app.index?.collection(id), collection.movies.count + collection.shows.count > 0 {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(collection.countLine)
                        .foregroundStyle(.secondary)
                    ItemGrid(items: collection.movies.map(CatalogItem.movie) + collection.shows.map(CatalogItem.show))
                }
                .padding()
            }
            .navigationTitle(collection.displayName)
        } else {
            ContentUnavailableView(
                "No longer in the library",
                systemImage: "square.stack",
                description: Text("Nothing in this collection is on your servers now.")
            )
        }
    }
}

/// Every film or show, in a grid: the home screen's "See All".
struct TitleListScreen: View {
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
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 128, maximum: 190), spacing: 16, alignment: .top)],
                spacing: 22
            ) {
                ForEach(items) { item in
                    ItemLink(item: item, caption: item.show?.newestEpisodeLine)
                }
            }
            .padding()
        }
        .navigationTitle(title)
    }
}

/// A person: their picture, and the films and shows on the servers that
/// credit them, by the part they had, newest first.
struct PersonScreen: View {
    @Environment(AppModel.self) private var app
    let name: String

    var body: some View {
        if let index = app.index {
            let credits = PersonCredits(name: name, in: index)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .center, spacing: 18) {
                        PersonPicture(name: name, sources: app.personImageSources(index.copies(of: name)))
                            .frame(width: 120, height: 120)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name)
                                .font(.largeTitle.bold())
                            Text(credits.summary)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if credits.groups.isEmpty {
                        ContentUnavailableView(
                            "Nothing on your servers",
                            systemImage: "person",
                            description: Text("No film or show on your servers credits \(name) now.")
                        )
                    }
                    ForEach(credits.groups, id: \.kind) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(group.kind.heading)
                                .font(.title3.weight(.semibold))
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 128, maximum: 190), spacing: 16, alignment: .top)],
                                spacing: 22
                            ) {
                                ForEach(group.items, id: \.item.id) { credit in
                                    ItemLink(item: credit.item, caption: credit.caption)
                                }
                            }
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(name)
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        } else {
            ProgressView()
        }
    }
}
