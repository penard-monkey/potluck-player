// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import HealthChecks
import Merging
import SwiftUI
import WatchHistory

/// One show: what it is, the episode to play next, and its seasons with
/// their episodes in a row, from every server merged. An episode with no
/// copy online is greyed out, and so is a season with nothing online.
struct TVShowScreen: View {
    @Environment(AppModel.self) private var app
    let id: ShowID
    /// The season on show; nil until the person picks one, which means the
    /// season of the episode to play next.
    @State private var pickedSeason: Int?

    /// The season number that stands for episodes with no number.
    private static let unnumbered = -1

    /// Looked up each time, so the screen follows servers going and coming.
    private var entry: ShowEntry? { app.showEntry(for: id) }

    var body: some View {
        if let entry {
            let next = app.nextEpisode(in: entry)
            ScrollView {
                VStack(alignment: .leading, spacing: 44) {
                    HStack(alignment: .top, spacing: 60) {
                        PosterImage(title: entry.show.title, systemImage: "tv", sources: app.posterSources(for: entry))
                            .saturation(entry.isPlayable ? 1 : 0)
                            .opacity(entry.isPlayable ? 1 : 0.5)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .frame(width: 280)
                        details(entry, next: next)
                        Spacer(minLength: 0)
                    }
                    episodes(entry, next: next)
                    TVTitleExtras(
                        id: .show(entry.id),
                        metadata: entry.show.metadata,
                        collections: app.collections(containing: entry.show)
                    )
                }
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView(
                "No longer in the library",
                systemImage: "tv",
                description: Text("The server that held this was removed, or the show was taken off it.")
            )
        }
    }

    // MARK: The top of the page

    @ViewBuilder
    private func details(_ entry: ShowEntry, next: NextEpisode?) -> some View {
        let show = entry.show
        let isWatched = app.isWatched(entry)
        let reason = entry.unavailableReason(health: { app.health(of: $0) }, serverName: app.serverName)

        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text(show.title)
                    .font(.title2.bold())
                    .lineLimit(2)
                Text(facts(entry, isWatched: isWatched))
                    .foregroundStyle(.secondary)
            }

            if let reason {
                VStack(alignment: .leading, spacing: 8) {
                    Label(reason, systemImage: "wifi.slash")
                    Text("It will be playable again when a server holding it comes back.")
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 30) {
                if reason == nil, let next, next.episode.isPlayable {
                    let name = next.episode.episode.shortLabel
                    Button {
                        app.play(next.episode, of: entry)
                    } label: {
                        Label(
                            next.position > 0
                                ? "Resume \(name) from \(Duration.seconds(next.position).formattedAsTime)"
                                : next.kind == .start ? "Play \(name)" : "Play Next: \(name)",
                            systemImage: "play.fill"
                        )
                    }
                    // Select held: the sizes to play at until the app quits.
                    .contextMenu { PlayAtItems(file: PlayableFile(next.episode)) { app.play(next.episode, of: entry) } }
                }
                Button {
                    app.setPlayed(!isWatched, for: entry.episodes)
                } label: {
                    Label(
                        isWatched ? "Mark Show as Unwatched" : "Mark Show as Watched",
                        systemImage: isWatched ? "circle" : "checkmark.circle"
                    )
                }
                FavouriteButton(isFavourite: app.isFavourite(show)) { app.setFavourite($0, for: show) }
                    .labelStyle(.iconOnly)
            }
            .fixedSize()
            .focusSection()
            SessionQualityNote()

            if reason == nil, let next, let why = next.episode.unavailableReason(serverName: app.serverName) {
                Label("\(next.episode.episode.shortLabel) cannot be played now: \(why)", systemImage: "wifi.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let overview = show.overview, !overview.isEmpty {
                Text(overview)
                    .font(.callout)
                    .lineLimit(3)
            }

            Text(servers(entry))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: 1200, alignment: .leading)
    }

    private func facts(_ entry: ShowEntry, isWatched: Bool) -> String {
        var facts: [String] = []
        if let year = entry.show.year { facts.append(String(year)) }
        facts += entry.show.metadata.factsForTV
        let seasons = entry.seasons.count(where: { !$0.isSpecials })
        if seasons > 0 { facts.append(seasons == 1 ? "1 season" : "\(seasons) seasons") }
        facts.append(entry.episodeCount == 1 ? "1 episode" : "\(entry.episodeCount) episodes")
        if entry.isPlayable, entry.playableCount < entry.episodeCount {
            facts.append("\(entry.playableCount) available now")
        }
        if isWatched { facts.append("Watched") }
        return facts.joined(separator: " · ")
    }

    /// Where the show is, in a line: each server with its state.
    private func servers(_ entry: ShowEntry) -> String {
        let copies = entry.show.copies
        let list = copies.map { copy in
            let count = copy.episodes.count == 1 ? "1 episode" : "\(copy.episodes.count) episodes"
            return "\(app.serverName(copy.remoteID)) (\(count), \(app.health(of: copy.remoteID).summary))"
        }
        return (copies.count == 1 ? "On one server: " : "On \(copies.count) servers: ") + list.joined(separator: "; ")
    }

    // MARK: Seasons and episodes

    /// The seasons to choose from, regular ones first, then the specials
    /// and the episodes with no number.
    private func seasonNumbers(_ entry: ShowEntry) -> [Int] {
        entry.seasons.filter { !$0.isSpecials }.map(\.number)
            + entry.seasons.filter(\.isSpecials).map(\.number)
            + (entry.unnumbered.isEmpty ? [] : [Self.unnumbered])
    }

    private func shownSeason(_ entry: ShowEntry, next: NextEpisode?) -> Int? {
        let numbers = seasonNumbers(entry)
        if let pickedSeason, numbers.contains(pickedSeason) { return pickedSeason }
        if let season = next?.episode.episode.number?.season, numbers.contains(season) { return season }
        return numbers.first
    }

    private func episodes(of season: Int, in entry: ShowEntry) -> [EpisodeEntry] {
        season == Self.unnumbered ? entry.unnumbered : entry.season(season)?.episodes ?? []
    }

    private func name(ofSeason season: Int) -> String {
        switch season {
        case Self.unnumbered: "Other"
        case 0: "Specials"
        default: "Season \(season)"
        }
    }

    @ViewBuilder
    private func episodes(_ entry: ShowEntry, next: NextEpisode?) -> some View {
        if let season = shownSeason(entry, next: next) {
            let list = episodes(of: season, in: entry)
            let allWatched = !list.isEmpty && list.allSatisfy { app.watchEntry(for: $0.episode)?.isPlayed == true }

            VStack(alignment: .leading, spacing: 30) {
                ScrollView(.horizontal) {
                    HStack(spacing: 24) {
                        ForEach(seasonNumbers(entry), id: \.self) { number in
                            TVSeasonButton(
                                name: name(ofSeason: number),
                                isSelected: number == season,
                                isPlayable: episodes(of: number, in: entry).contains(where: \.isPlayable)
                            ) { pickedSeason = number }
                        }
                    }
                }
                .scrollClipDisabled()
                .focusSection()

                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 40) {
                            ForEach(list) { episode in
                                TVEpisodeCard(episode: episode, show: entry, isNext: episode.id == next?.id)
                                    .id(episode.id)
                            }
                        }
                    }
                    .scrollClipDisabled()
                    .focusSection()
                    // Starts at the episode to play next, not at the first.
                    .onAppear {
                        if let next, list.contains(where: { $0.id == next.id }) {
                            proxy.scrollTo(next.id, anchor: .leading)
                        }
                    }
                }

                HStack(spacing: 30) {
                    Text(summary(of: list))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button(allWatched ? "Mark Season as Unwatched" : "Mark Season as Watched") {
                        app.setPlayed(!allWatched, for: list)
                    }
                    .font(.callout)
                }
                // As wide as the screen, so that moving down from any
                // episode lands here.
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
            }
        }
    }

    private func summary(of episodes: [EpisodeEntry]) -> String {
        let playable = episodes.count(where: \.isPlayable)
        let count = episodes.count == 1 ? "1 episode" : "\(episodes.count) episodes"
        if playable == 0 { return "\(count) · none available now" }
        return playable < episodes.count ? "\(count) · \(playable) available now" : count
    }
}

/// One season in the row of seasons. Marked when none of it is online.
private struct TVSeasonButton: View {
    let name: String
    let isSelected: Bool
    let isPlayable: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if isSelected {
                    Image(systemName: "checkmark")
                } else if !isPlayable {
                    Image(systemName: "wifi.slash")
                }
                Text(name)
            }
            .font(.callout.weight(isSelected ? .semibold : .regular))
            .opacity(isPlayable || isSelected ? 1 : 0.6)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// One episode in a season's row. Pressing it plays it, from where it was
/// stopped when it was; holding it gives the rest.
struct TVEpisodeCard: View {
    @Environment(AppModel.self) private var app
    let episode: EpisodeEntry
    let show: ShowEntry
    let isNext: Bool
    /// The playlist it is listed in, which it then plays on from there, and
    /// the row of it that holds it.
    var playlist: (id: PlaylistID, item: PlaylistItemID)?

    var body: some View {
        let merged = episode.episode
        let watch = app.watchEntry(for: merged)
        let reason = episode.unavailableReason(serverName: app.serverName)
        let isPlayed = watch?.isPlayed == true

        // Not disabled when it cannot be played: a disabled button cannot
        // be focused, and it must still be reachable to mark it watched.
        Button(action: play) {
            VStack(alignment: .leading, spacing: 0) {
                PosterImage(
                    title: merged.title, systemImage: "tv", aspectRatio: 16 / 9,
                    sources: app.imageSources(for: episode)
                )
                .saturation(reason == nil ? 1 : 0)
                .opacity(reason == nil ? 1 : 0.45)
                .overlay(alignment: .topTrailing) {
                    if isPlayed { TVWatchedMark() }
                }
                .overlay(alignment: .bottom) {
                    if let watch, watch.position > 0,
                       let length = watch.duration ?? merged.runtime, length > 0
                    {
                        TVProgressBar(value: min(1, watch.position / length))
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(heading(merged) + (isNext && reason == nil ? "  ·  Next" : ""))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(reason == nil ? .primary : .secondary)
                        .lineLimit(1)
                    Text(facts(merged, watch: watch))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let reason {
                        Label(reason, systemImage: "wifi.slash")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    } else if let overview = merged.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
            }
            .frame(width: 440)
        }
        .buttonStyle(.card)
        .contextMenu {
            if reason == nil {
                if let playlist {
                    Button("Play from Here", systemImage: "play", action: play)
                    Button("Shuffle from Here", systemImage: "shuffle") {
                        app.playPlaylist(playlist.id, from: playlist.item, episode: episode.id, shuffled: true)
                    }
                } else {
                    Button("Play from the Beginning") { app.play(episode, of: show, fromBeginning: true) }
                }
                Menu("Play At") {
                    PlayAtItems(file: PlayableFile(episode), play: play)
                }
            }
            Button(isPlayed ? "Mark as Unwatched" : "Mark as Watched") {
                app.setPlayed(!isPlayed, for: [episode])
            }
        }
    }

    private func play() {
        if let playlist {
            app.playPlaylist(playlist.id, from: playlist.item, episode: episode.id)
        } else {
            app.play(episode, of: show)
        }
    }

    private func heading(_ episode: MergedEpisode) -> String {
        if playlist != nil { return episode.label }
        return episode.number.map { "\($0.episode). \(episode.title)" } ?? episode.title
    }

    private func facts(_ merged: MergedEpisode, watch: WatchEntry?) -> String {
        var facts: [String] = []
        if let runtime = merged.runtime { facts.append(runtime.formattedAsLength) }
        if let watch, watch.position > 0 {
            facts.append("Stopped at \(Duration.seconds(watch.position).formattedAsTime)")
        }
        if watch?.isPlayed == true { facts.append("Watched") }
        let servers = Set(episode.copies.map(\.copy.remoteID))
        facts.append(servers.count == 1 ? app.serverName(servers.first!) : "\(servers.count) servers")
        return facts.joined(separator: " · ")
    }
}
