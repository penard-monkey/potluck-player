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

/// The first screen: rows to browse, from what to carry on with to the
/// largest genres. Every row with more than it shows has "See All"; the
/// full grids, with search, filters and order, are the Films and Shows
/// tabs.
struct HomeScreen: View {
    @Environment(AppModel.self) private var app

    /// Remotes that are not online, which explain greyed-out titles, and
    /// those reconnecting, whose titles still play.
    private var troubled: [Remote] {
        app.remotes.filter {
            switch app.health(of: $0.id) {
            case .offline, .needsSignIn, .reconnecting: true
            case .online, .unknown: false
            }
        }
    }

    var body: some View {
        Group {
            if let empty = LibraryEmptyState(app: app) {
                empty
            } else {
                rows
            }
        }
        .navigationTitle("Home")
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ServersButton() }
        }
    }

    private var rows: some View {
        let browse = app.browse
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if !troubled.isEmpty {
                    ServerTroubleBanner(remotes: troubled)
                        .padding(.horizontal)
                }
                if !app.continueWatching.isEmpty {
                    ContinueWatchingRow(items: app.continueWatching)
                }
                DownloadsRow()
                FavouritesRow()
                if !browse.recentlyAddedFilms.isEmpty {
                    BrowseRow(
                        title: "Recently Added Films",
                        seeAll: browse.recentlyAddedFilms.count > BrowseSnapshot.rowLength ? .recentlyAdded : nil
                    ) {
                        ForEach(browse.recentlyAddedFilms.prefix(BrowseSnapshot.rowLength)) { entry in
                            ItemLink(item: .movie(entry)).frame(width: RowMetrics.posterWidth)
                        }
                    }
                }
                if !browse.newEpisodes.isEmpty {
                    BrowseRow(
                        title: "New Episodes",
                        seeAll: browse.newEpisodes.count > BrowseSnapshot.rowLength ? .newEpisodes : nil
                    ) {
                        ForEach(browse.newEpisodes.prefix(BrowseSnapshot.rowLength)) { entry in
                            ItemLink(item: .show(entry), caption: entry.newestEpisodeLine)
                                .frame(width: RowMetrics.posterWidth)
                        }
                    }
                }
                ForEach(browse.genreRows) { row in
                    BrowseRow(title: row.genre.name, seeAll: .genre(row.genre.name)) {
                        ForEach(row.items) { item in
                            ItemLink(item: item).frame(width: RowMetrics.posterWidth)
                        }
                    }
                }
                if !browse.collections.isEmpty {
                    BrowseRow(title: "Collections", seeAll: .collections) {
                        ForEach(browse.collections.prefix(BrowseSnapshot.rowLength)) { collection in
                            CollectionLink(collection: collection).frame(width: RowMetrics.posterWidth)
                        }
                    }
                }
                if !browse.genresByCount.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        RowHeader(title: "Browse by Genre", seeAll: .genres)
                        GenreChips(genres: browse.genresByCount.map(\.name), wraps: true)
                    }
                    .padding(.horizontal)
                }
            }
            .padding(.vertical)
        }
    }
}

/// The favourite films and shows, most recently added first. Nothing is
/// shown when there are none.
struct FavouritesRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let films = app.favouriteFilms
        let shows = app.favouriteShows
        if !films.isEmpty || !shows.isEmpty {
            BrowseRow(title: "Favourites") {
                ForEach(films) { ItemLink(item: .movie($0)).frame(width: RowMetrics.posterWidth) }
                ForEach(shows) { ItemLink(item: .show($0)).frame(width: RowMetrics.posterWidth) }
            }
        }
    }
}

/// A row's title, with "See All" when there is more.
struct RowHeader: View {
    let title: String
    var seeAll: Route?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
            Spacer()
            if let seeAll {
                NavigationLink(value: seeAll) {
                    Text("See All")
                }
                .buttonStyle(.borderless)
                .font(.callout)
            }
        }
    }
}

enum RowMetrics {
    /// The width of a poster in a row.
    static let posterWidth: CGFloat = 124
}

/// A titled row that scrolls sideways.
struct BrowseRow<Content: View>: View {
    let title: String
    var seeAll: Route?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RowHeader(title: title, seeAll: seeAll)
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    content
                }
                .padding(.horizontal)
            }
        }
    }
}

/// Genres as buttons that open the genre's page: in one line that
/// scrolls, or wrapped over as many lines as they need.
struct GenreChips: View {
    let genres: [String]
    var wraps = false

    var body: some View {
        if wraps {
            FlowLayout(spacing: 8) { chips }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { chips }
            }
        }
    }

    private var chips: some View {
        ForEach(genres, id: \.self) { genre in
            NavigationLink(value: Route.genre(genre)) {
                Text(genre)
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.quaternary.opacity(0.7), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Lays its views out left to right, starting a new line when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let lines = arrange(subviews, width: proposal.width ?? .infinity)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for line in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }

    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var lines: [Line] = []
        var line = Line()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = line.indices.isEmpty ? size.width : line.width + spacing + size.width
            if needed > width, !line.indices.isEmpty {
                lines.append(line)
                line = Line()
            }
            line.width = line.indices.isEmpty ? size.width : line.width + spacing + size.width
            line.height = max(line.height, size.height)
            line.indices.append(index)
        }
        if !line.indices.isEmpty { lines.append(line) }
        return lines
    }
}

/// A collection's poster and name, opening its page.
struct CollectionLink: View {
    @Environment(AppModel.self) private var app
    let collection: LibraryIndex.Collection

    var body: some View {
        NavigationLink(value: Route.collection(collection.id)) {
            VStack(alignment: .leading, spacing: 6) {
                PosterImage(
                    title: collection.displayName,
                    systemImage: "square.stack",
                    sources: app.posterSources(for: collection)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(collection.displayName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Text(collection.countLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension LibraryIndex.Collection {
    /// `3 films`, `2 films and a show`.
    var countLine: String {
        var parts: [String] = []
        if !movies.isEmpty { parts.append(movies.count == 1 ? "1 film" : "\(movies.count) films") }
        if !shows.isEmpty { parts.append(shows.count == 1 ? "1 show" : "\(shows.count) shows") }
        return parts.joined(separator: ", ")
    }
}

extension ShowEntry {
    /// The newest episode and when it came: `S2 E5 · 3 days ago`.
    var newestEpisodeLine: String? {
        let newest = episodes
            .compactMap { entry in entry.episode.dateAdded.map { (entry.episode, $0) } }
            .max { $0.1 < $1.1 }
        guard let (episode, date) = newest else { return nil }
        return "\(episode.shortLabel) · \(date.formattedAsAgo)"
    }
}
