// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Merging
import Search
import SwiftUI

// What a film's and a show's pages show of the catalog's metadata, and the
// ways on from them: genres, people, the collection, more like this.

/// The line under a title: year, length, age rating, scores, picture.
struct TitleFactsLine: View {
    let facts: [String]
    let metadata: MergedMetadata
    let video: VideoSummary?

    var body: some View {
        FlowLayout(spacing: 10) {
            if !facts.isEmpty {
                Text(facts.joined(separator: " · "))
                    .foregroundStyle(.secondary)
            }
            if let rating = metadata.officialRating {
                SmallBadge(text: rating)
            }
            if let score = metadata.communityRating {
                Label(score.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill")
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
                    .help("Audience score, out of 10")
            }
            if let critics = metadata.criticRating {
                Text("Critics \(Int(critics.rounded()))%")
                    .foregroundStyle(.secondary)
            }
            if let video, video.has4K { SmallBadge(text: "4K") }
            if let video, video.hasHDR { SmallBadge(text: "HDR") }
        }
    }
}

/// A word in a thin box: an age rating, 4K, HDR.
struct SmallBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.6), lineWidth: 1))
    }
}

/// Genres, release date, directors, studios and original title, under the
/// overview.
struct TitleDetails: View {
    let title: String
    let metadata: MergedMetadata
    let isShow: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !metadata.genres.isEmpty {
                GenreChips(genres: metadata.genres, wraps: true)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                if let date = metadata.releaseDate {
                    row(isShow ? "First Aired" : "Released") {
                        Text(date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt)))
                    }
                }
                let directors = metadata.people(.director)
                if !directors.isEmpty {
                    row(directors.count == 1 ? "Director" : "Directors") { PeopleLinks(people: directors) }
                }
                let writers = metadata.people(.writer)
                if !writers.isEmpty {
                    row(writers.count == 1 ? "Writer" : "Writers") { PeopleLinks(people: Array(writers.prefix(4))) }
                }
                if !metadata.studios.isEmpty {
                    row(isShow ? "Network" : metadata.studios.count == 1 ? "Studio" : "Studios") {
                        Text(metadata.studios.prefix(4).joined(separator: ", "))
                    }
                }
                let others = metadata.originalTitles.filter { MatchName($0) != MatchName(title) }
                if !others.isEmpty {
                    row("Original Title") { Text(others.joined(separator: ", ")) }
                }
            }
            .font(.callout)
        }
    }

    private func row(_ label: String, @ViewBuilder value: () -> some View) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            value()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Names that open each person's page.
private struct PeopleLinks: View {
    let people: [MergedPerson]

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(Array(people.enumerated()), id: \.element.id) { offset, person in
                NavigationLink(value: Route.person(person.name)) {
                    Text(person.name + (offset < people.count - 1 ? "," : ""))
                        .foregroundStyle(.tint)
                }
                .buttonStyle(.borderless)
            }
        }
    }
}

/// "Part of <collection>", for each collection the title is in.
struct CollectionMembership: View {
    let collections: [LibraryIndex.Collection]

    var body: some View {
        ForEach(collections) { collection in
            NavigationLink(value: Route.collection(collection.id)) {
                Label("Part of \(collection.displayName)", systemImage: "square.stack")
            }
            .buttonStyle(.borderless)
        }
    }
}

/// The cast, with their pictures, in billing order. Each opens the
/// person's page.
struct CastRow: View {
    @Environment(AppModel.self) private var app
    let metadata: MergedMetadata

    var body: some View {
        let cast = Array((metadata.people(.actor) + metadata.people(.guestStar)).prefix(30))
        if !cast.isEmpty {
            BrowseRow(title: "Cast") {
                ForEach(cast) { person in
                    NavigationLink(value: Route.person(person.name)) {
                        VStack(spacing: 6) {
                            PersonPicture(name: person.name, sources: app.personImageSources(person.copies, maxHeight: 240))
                                .frame(width: 84, height: 84)
                            Text(person.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(2)
                            if let role = person.role, !role.isEmpty {
                                Text(role)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .multilineTextAlignment(.center)
                        .frame(width: 96, alignment: .top)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// Titles like this one: see `LibraryIndex.related(to:)`.
struct MoreLikeThisRow: View {
    @Environment(AppModel.self) private var app
    let id: CatalogItem.ID

    var body: some View {
        let items = app.index?.related(to: id) ?? []
        if !items.isEmpty {
            BrowseRow(title: "More Like This") {
                ForEach(items) { item in
                    ItemLink(item: item).frame(width: RowMetrics.posterWidth)
                }
            }
        }
    }
}

extension VideoInfo {
    /// `4K Dolby Vision`, `1080p HDR10`, `720p`.
    var label: String? {
        var parts: [String] = []
        if is4K {
            parts.append("4K")
        } else if let height = height, let width = width {
            // A wide film is cropped in height: name it by its width.
            let lines = max(height, width * 9 / 16)
            if lines >= 1000 { parts.append("1080p") } else if lines >= 700 { parts.append("720p") } else { parts.append("SD") }
        }
        if isHDR {
            let type = rangeType?.uppercased() ?? ""
            parts.append(type.hasPrefix("DOVI") ? "Dolby Vision" : type == "HDR10PLUS" ? "HDR10+" : type.isEmpty ? "HDR" : rangeType!)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

extension ShowEntry {
    /// The best picture among the show's episodes.
    var video: VideoSummary {
        VideoSummary(show.seasons.flatMap(\.episodes).flatMap(\.copies).flatMap(\.sources)
            + show.unnumbered.flatMap(\.copies).flatMap(\.sources))
    }
}

extension AppModel {
    /// The collections a show is in.
    func collections(containing show: MergedShow) -> [LibraryIndex.Collection] {
        let ids = Set(show.allIDs)
        return index?.collections.filter { $0.collection.showIDs.contains(where: ids.contains) } ?? []
    }

    /// The collections a film is in, under any of its IDs.
    func collections(containing movie: MergedMovie) -> [LibraryIndex.Collection] {
        let ids = Set(movie.allIDs)
        return index?.collections.filter { $0.collection.movieIDs.contains(where: ids.contains) } ?? []
    }
}
