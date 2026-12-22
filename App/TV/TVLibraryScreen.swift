// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Merging
import Remotes
import Search
import SwiftUI

/// Every film or every show in a grid, in the order and with the filters
/// the person chose, kept between launches (the same as the other
/// platforms' grids). A title with no online copy is greyed out with the
/// reason.
struct TVLibraryScreen: View {
    @Environment(AppModel.self) private var app
    let scope: BrowseScope

    private var scopeIsEmpty: Bool {
        scope == .films ? app.entries.isEmpty : app.showEntries.isEmpty
    }

    var body: some View {
        if let empty = TVLibraryEmptyState(app: app) {
            empty
        } else if scopeIsEmpty {
            ContentUnavailableView(
                scope == .films ? "No films" : "No shows",
                systemImage: scope == .films ? "film.stack" : "tv",
                description: Text("None of your servers has any.")
            )
        } else {
            let items = app.items(in: scope, text: "")
            ScrollView {
                VStack(alignment: .leading, spacing: 50) {
                    TVGridControls(scope: scope, found: items.count)
                    if items.isEmpty {
                        TVNoMatches(scope: scope)
                    } else {
                        TVItemGrid(items: items)
                    }
                }
                .padding(.bottom, 40)
            }
            .tvFilterSheet(scope)
        }
    }
}

/// Films and shows by name, original title, people, genres, studios,
/// collections, tags and overview, with filters of their own. Typing with
/// a remote is slow, so it finds as each letter is entered.
struct TVSearchScreen: View {
    @Environment(AppModel.self) private var app

    private var words: String { app.searchText.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        @Bindable var app = app
        let hasFilters = app.filters(for: .search).count(countingKinds: true) > 0
        let items = words.isEmpty && !hasFilters ? [] : app.items(in: .search, text: words)
        let collections = app.collections(foundBy: words)
        ScrollView {
            VStack(alignment: .leading, spacing: 50) {
                TVGridControls(scope: .search, found: words.isEmpty && !hasFilters ? nil : items.count)
                if words.isEmpty, !hasFilters {
                    VStack(alignment: .leading, spacing: 24) {
                        Text("Find films and shows by title, person, genre or studio, or set filters.")
                            .foregroundStyle(.secondary)
                        TVGenreButtons(genres: app.browse.genresByCount.map(\.name))
                    }
                } else if items.isEmpty, collections.isEmpty {
                    if words.isEmpty {
                        TVNoMatches(scope: .search)
                    } else {
                        ContentUnavailableView.search(text: words)
                    }
                } else {
                    if !collections.isEmpty {
                        TVRow(title: "Collections") {
                            ForEach(collections) { TVCollectionLink(collection: $0).frame(width: TVMetrics.posterWidth) }
                        }
                    }
                    TVItemGrid(items: items)
                }
            }
            .padding(.bottom, 40)
        }
        .searchable(text: $app.searchText, prompt: "Films and shows")
        .tvFilterSheet(.search)
    }
}

/// Above a grid: its order, its filters, and how many titles they leave.
struct TVGridControls: View {
    @Environment(AppModel.self) private var app
    let scope: BrowseScope
    /// How many titles the grid shows; nil when it shows none yet.
    let found: Int?

    var body: some View {
        let count = app.filters(for: scope).count(countingKinds: scope == .search)
        HStack(spacing: 40) {
            TVSortMenu(sort: Binding { app.sort(for: scope) } set: { app.setSort($0, for: scope) })
            Button {
                app.filterPanels.insert(scope)
            } label: {
                Label(
                    count == 0 ? "Filters" : count == 1 ? "1 Filter" : "\(count) Filters",
                    systemImage: count == 0
                        ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
                )
            }
            if count > 0 {
                Button("Clear Filters") { app.browseFilters[scope] = nil }
            }
            if let found {
                Text(found == 1 ? "1 title" : "\(found) titles")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        // The buttons are narrower than the screen: without this, moving
        // up from the right of the grid misses them.
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }
}

/// A grid whose filters leave nothing.
private struct TVNoMatches: View {
    @Environment(AppModel.self) private var app
    let scope: BrowseScope

    var body: some View {
        ContentUnavailableView {
            Label("Nothing matches", systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            Text("No title on your servers matches these filters.")
        } actions: {
            Button("Clear Filters") { app.browseFilters[scope] = nil }
        }
    }
}

/// A grid's order: a field, and which way.
struct TVSortMenu: View {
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
            Label("Sort: \(label)", systemImage: "arrow.up.arrow.down")
        }
    }

    private var label: String {
        guard sort.field != .random else { return sort.field.label }
        let labels = sort.field.directionLabels
        return "\(sort.field.label), \(sort.ascending ? labels.ascending : labels.descending)"
    }

    /// Choosing a field starts it in its usual direction: names from A,
    /// dates from the newest, scores from the highest.
    private var field: Binding<LibrarySort.Field> {
        Binding { sort.field } set: { sort = LibrarySort($0) }
    }
}

extension View {
    /// The grid's filters, over it: the other platforms' form, which the
    /// remote moves through a row at a time.
    func tvFilterSheet(_ scope: BrowseScope) -> some View {
        modifier(TVFilterSheet(scope: scope))
    }
}

private struct TVFilterSheet: ViewModifier {
    @Environment(AppModel.self) private var app
    let scope: BrowseScope

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding {
            app.filterPanels.contains(scope)
        } set: { shown in
            if !shown { app.filterPanels.remove(scope) }
        }) {
            NavigationStack {
                FilterForm(scope: scope)
            }
            .environment(app)
        }
    }
}
