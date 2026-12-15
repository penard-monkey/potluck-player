// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Merging
import Search
import SwiftUI

/// The filters and order of a grid, in a panel beside it (a sheet on the
/// iPhone). Every change applies at once and is kept for the grid between
/// launches.
struct FilterForm: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let scope: BrowseScope
    /// In a sheet of its own (the iPhone) rather than beside the grid.
    var isSheet = false

    private var filters: Binding<LibraryFilters> {
        let scope = scope
        return Binding { app.filters(for: scope) } set: { app.browseFilters[scope] = $0 }
    }

    private var sort: Binding<LibrarySort> {
        let scope = scope
        return Binding { app.sort(for: scope) } set: { app.setSort($0, for: scope) }
    }

    var body: some View {
        #if os(iOS)
        if isSheet {
            // A sheet on the iPhone, with a bar of its own.
            NavigationStack {
                form
                    .navigationTitle("Filters")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { resetButton }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }
                        }
                    }
            }
        } else {
            panel
        }
        #else
        panel
        #endif
    }

    /// Beside the grid: a toolbar of its own would join the window's.
    private var panel: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Filters").font(.headline)
                Spacer()
                resetButton
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            form
        }
    }

    private var resetButton: some View {
        Button("Reset") { app.browseFilters[scope] = nil }
            .disabled(filters.wrappedValue.count(countingKinds: true) == 0)
    }

    private var form: some View {
        Form {
            if scope == .search {
                Section {
                    Picker("Show", selection: filters.kinds) {
                        Text("Films and Shows").tag(LibraryFilters.Kinds.both)
                        Text("Films").tag(LibraryFilters.Kinds.films)
                        Text("Shows").tag(LibraryFilters.Kinds.shows)
                    }
                }
            }
            sortSection
            showOnlySection
            watchedSection
            genresSection
            releasedSection
            scoresSection
            ratingsSection
            runtimeSection
            studioSection
        }
        .formStyle(.grouped)
    }

    // MARK: Sections

    private var sortSection: some View {
        Section("Sort") {
            Picker("Sort By", selection: Binding { sort.wrappedValue.field } set: { sort.wrappedValue = LibrarySort($0) }) {
                ForEach(LibrarySort.Field.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if sort.wrappedValue.field != .random {
                let labels = sort.wrappedValue.field.directionLabels
                Picker("Order", selection: sort.ascending) {
                    Text(labels.ascending).tag(true)
                    Text(labels.descending).tag(false)
                }
            }
        }
    }

    private var showOnlySection: some View {
        Section("Only") {
            Toggle("Favourites", isOn: filters.favouritesOnly)
            Toggle("Online Now", isOn: Binding {
                filters.wrappedValue.availability == .onlineNow
            } set: {
                filters.wrappedValue.availability = $0 ? .onlineNow : .everything
            })
            Toggle("4K", isOn: filters.only4K)
            Toggle("HDR or Dolby Vision", isOn: filters.onlyHDR)
        }
    }

    private var watchedSection: some View {
        Section {
            ForEach(LibraryFilters.WatchState.allCases, id: \.self) { state in
                Toggle(state.label, isOn: Binding {
                    filters.wrappedValue.watchStates.contains(state)
                } set: { on in
                    if on {
                        filters.wrappedValue.watchStates.insert(state)
                    } else {
                        filters.wrappedValue.watchStates.remove(state)
                    }
                })
            }
        } header: {
            Text("Watched")
        } footer: {
            Text("None ticked shows everything.")
        }
    }

    private var genresSection: some View {
        Section {
            ForEach(app.browse.genresByCount.sorted { $0.id < $1.id }) { genre in
                GenreFilterRow(genre: genre.name, filters: filters)
            }
        } header: {
            Text("Genres")
        } footer: {
            #if os(tvOS)
            Text("Select a genre once to include it and again to leave it out. Titles with any included genre are kept.")
            #else
            Text("Tap a genre once to include it and again to leave it out. Titles with any included genre are kept.")
            #endif
        }
    }

    private var releasedSection: some View {
        Section("Released") {
            let years = app.browse.years.map { Array($0.reversed()) } ?? []
            Picker("From", selection: yearBinding(\.lower)) {
                Text("Any").tag(Int?.none)
                ForEach(years, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
            }
            Picker("To", selection: yearBinding(\.upper)) {
                Text("Any").tag(Int?.none)
                ForEach(years, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
            }
        }
    }

    private func yearBinding(_ limit: WritableKeyPath<Bounds<Int>, Int?>) -> Binding<Int?> {
        Binding {
            filters.wrappedValue.years?[keyPath: limit]
        } set: { year in
            var bounds = filters.wrappedValue.years ?? Bounds()
            bounds[keyPath: limit] = year
            filters.wrappedValue.years = bounds.isOpen ? nil : bounds
        }
    }

    private var scoresSection: some View {
        Section("Scores") {
            Picker("Audience", selection: filters.minCommunityRating) {
                Text("Any").tag(Double?.none)
                ForEach([5.0, 6, 7, 7.5, 8, 9], id: \.self) { Text("\($0.formatted()) or more").tag(Double?.some($0)) }
            }
            Picker("Critics", selection: filters.minCriticRating) {
                Text("Any").tag(Double?.none)
                ForEach([50.0, 60, 70, 80, 90], id: \.self) { Text("\(Int($0))% or more").tag(Double?.some($0)) }
            }
        }
    }

    @ViewBuilder
    private var ratingsSection: some View {
        let ratings = app.browse.ageRatings
        if !ratings.isEmpty {
            Section {
                #if os(tvOS)
                // The Apple TV has no disclosure groups: the ratings are a
                // page of their own.
                NavigationLink {
                    Form { ratingToggles(ratings) }
                        .navigationTitle("Age Rating")
                } label: {
                    LabeledContent("Age Rating", value: ratingsLabel)
                }
                #else
                DisclosureGroup(ratingsLabel) {
                    ratingToggles(ratings)
                }
                #endif
            } header: {
                Text("Age Rating")
            }
        }
    }

    private func ratingToggles(_ ratings: [String]) -> some View {
        ForEach(ratings, id: \.self) { rating in
            Toggle(rating, isOn: Binding {
                filters.wrappedValue.ageRatings.contains(rating)
            } set: { on in
                filters.wrappedValue.ageRatings.removeAll { $0 == rating }
                if on { filters.wrappedValue.ageRatings.append(rating) }
            })
        }
    }

    private var ratingsLabel: String {
        let chosen = filters.wrappedValue.ageRatings
        return chosen.isEmpty ? "Any" : chosen.joined(separator: ", ")
    }

    private var runtimeSection: some View {
        Section {
            Picker("Length", selection: Binding {
                RuntimeChoice(filters.wrappedValue.runtime)
            } set: {
                filters.wrappedValue.runtime = $0.bounds
            }) {
                ForEach(RuntimeChoice.allCases, id: \.self) { Text($0.label).tag($0) }
            }
        } header: {
            Text("Runtime")
        } footer: {
            Text("A show counts by the length of its episodes.")
        }
    }

    @ViewBuilder
    private var studioSection: some View {
        let studios = app.browse.studios
        if !studios.isEmpty {
            Section("Studio") {
                Picker("Studio", selection: filters.studio) {
                    Text("Any").tag(String?.none)
                    ForEach(studios, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
        }
    }
}

/// A genre in the filters: not used, included, or left out.
private struct GenreFilterRow: View {
    let genre: String
    @Binding var filters: LibraryFilters

    private var isIncluded: Bool { filters.genres.contains { MatchName($0) == MatchName(genre) } }
    private var isExcluded: Bool { filters.excludedGenres.contains { MatchName($0) == MatchName(genre) } }

    var body: some View {
        Button {
            cycle()
        } label: {
            HStack {
                Text(genre)
                    .foregroundStyle(.primary)
                Spacer()
                if isIncluded {
                    Label("Included", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if isExcluded {
                    Label("Left Out", systemImage: "minus.circle.fill")
                        .foregroundStyle(.red)
                }
            }
            .labelStyle(.iconOnly)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isIncluded ? "Included" : isExcluded ? "Left out" : "Not used")
    }

    /// Not used → included → left out → not used.
    private func cycle() {
        let name = MatchName(genre)
        if isIncluded {
            filters.genres.removeAll { MatchName($0) == name }
            filters.excludedGenres.append(genre)
        } else if isExcluded {
            filters.excludedGenres.removeAll { MatchName($0) == name }
        } else {
            filters.genres.append(genre)
        }
    }
}

/// The runtimes the filters offer.
enum RuntimeChoice: CaseIterable, Hashable {
    case any, under30, under60, from60to90, from90to120, from120to150, over150

    init(_ bounds: Bounds<TimeInterval>?) {
        self = Self.allCases.first { $0.bounds == bounds } ?? .any
    }

    var bounds: Bounds<TimeInterval>? {
        let minute: TimeInterval = 60
        return switch self {
        case .any: nil
        case .under30: Bounds(nil, 30 * minute)
        case .under60: Bounds(nil, 60 * minute)
        case .from60to90: Bounds(60 * minute, 90 * minute)
        case .from90to120: Bounds(90 * minute, 120 * minute)
        case .from120to150: Bounds(120 * minute, 150 * minute)
        case .over150: Bounds(150 * minute, nil)
        }
    }

    var label: String {
        switch self {
        case .any: "Any"
        case .under30: "Under 30 minutes"
        case .under60: "Under an hour"
        case .from60to90: "1 to 1½ hours"
        case .from90to120: "1½ to 2 hours"
        case .from120to150: "2 to 2½ hours"
        case .over150: "Over 2½ hours"
        }
    }
}

extension LibraryFilters.WatchState {
    var label: String {
        switch self {
        case .unwatched: "Unwatched"
        case .inProgress: "In Progress"
        case .watched: "Watched"
        }
    }
}
