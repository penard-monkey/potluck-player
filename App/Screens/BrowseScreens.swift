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

extension LibraryIndex.Genre {
    /// `12 films, 3 shows`.
    var countLine: String {
        var parts: [String] = []
        if movieCount > 0 { parts.append(movieCount == 1 ? "1 film" : "\(movieCount) films") }
        if showCount > 0 { parts.append(showCount == 1 ? "1 show" : "\(showCount) shows") }
        return parts.joined(separator: ", ")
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

/// What a person is credited in, by kind of part.
struct PersonCredits {
    struct Credit {
        let item: CatalogItem
        /// The character, or the year with the job.
        let caption: String?
    }

    struct Group {
        let kind: PersonKind
        let items: [Credit]
    }

    let groups: [Group]

    init(name: String, in index: LibraryIndex) {
        let target = MatchName(name)
        var kinds: Set<PersonKind> = []
        for metadata in index.movies.map(\.movie.metadata) + index.shows.map(\.show.metadata) {
            for person in metadata.people where MatchName(person.name) == target {
                kinds.insert(person.kind)
            }
        }
        let known: [PersonKind] = [.actor, .guestStar, .director, .writer, .producer, .composer]
        let ordered = known.filter(kinds.contains) + kinds.subtracting(known).sorted()
        groups = ordered.map { kind in
            let movies = index.movies(with: name, as: kind).map { entry in
                (item: CatalogItem.movie(entry), date: entry.movie.releaseDay, metadata: entry.movie.metadata,
                 year: entry.movie.year)
            }
            let shows = index.shows(with: name, as: kind).map { entry in
                (item: CatalogItem.show(entry), date: entry.show.metadata.releaseDate ?? entry.show.year.map { Date.firstDay(of: $0) },
                 metadata: entry.show.metadata, year: entry.show.year)
            }
            let items = (movies + shows)
                .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
                .map { credit in
                    let role = credit.metadata.people
                        .first { MatchName($0.name) == target && $0.kind == kind }?.role
                        .flatMap { $0.isEmpty ? nil : $0 }
                    let year = credit.year.map { String($0) }
                    let caption = [year, role].compactMap(\.self).joined(separator: " · ")
                    return Credit(item: credit.item, caption: caption.isEmpty ? nil : caption)
                }
            return Group(kind: kind, items: items)
        }
        .filter { !$0.items.isEmpty }
    }

    /// `Actor in 4 films and 2 shows`.
    var summary: String {
        let titles = Set(groups.flatMap { $0.items.map(\.item.id) })
        let films = titles.count { if case .movie = $0 { true } else { false } }
        let shows = titles.count - films
        var parts: [String] = []
        if films > 0 { parts.append(films == 1 ? "1 film" : "\(films) films") }
        if shows > 0 { parts.append(shows == 1 ? "1 show" : "\(shows) shows") }
        let roles = groups.map(\.kind.singular).joined(separator: ", ")
        guard !parts.isEmpty else { return "" }
        return "\(roles) · \(parts.joined(separator: " and ")) on your servers"
    }
}

extension PersonKind {
    /// A person page's heading for the part.
    var heading: String {
        switch self {
        case .actor: "Acting"
        case .guestStar: "Guest Appearances"
        case .director: "Directing"
        case .writer: "Writing"
        case .producer: "Producing"
        case .composer: "Music"
        default: rawValue
        }
    }

    /// `Director`, `Actor`.
    var singular: String {
        switch self {
        case .guestStar: "Guest Star"
        default: rawValue
        }
    }
}

extension MergedMovie {
    /// The release date, else the 1st of January of its year.
    var releaseDay: Date? {
        metadata.releaseDate ?? year.map { Date.firstDay(of: $0) }
    }
}

extension Date {
    /// The 1st of January of a year, in UTC.
    static func firstDay(of year: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? .distantPast
    }
}

/// A person's picture, round, or their initials when no server has one.
struct PersonPicture: View {
    @Environment(AppModel.self) private var app
    let name: String
    let sources: [PosterLoader.Source]
    @State private var image: PlatformImage?

    var body: some View {
        Circle()
            .fill(.gray.opacity(0.2))
            .overlay {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Text(initials)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(Circle())
            .task(id: sources) {
                if let loaded = await app.posters.poster(from: sources) { image = loaded }
            }
            .accessibilityHidden(true)
    }

    private var initials: String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }
}
