// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Downloads
import HealthChecks
import Merging
import Search
import SwiftUI
import WatchHistory

/// One show: what it is, the episode to play next, and its seasons and
/// episodes from every server merged. An episode with no copy online is
/// greyed out, and so is a season with nothing online.
struct ShowDetailScreen: View {
    @Environment(AppModel.self) private var app
    let id: ShowID
    /// Whether the page opens at its seasons: it was asked for at one.
    private let opensAtSeason: Bool
    @State private var hasScrolled = false
    @State private var width: CGFloat = 0
    /// The season on show; nil until the person picks one, which means the
    /// season of the episode to play next.
    @State private var pickedSeason: Int?
    /// A season's or the show's downloads waiting to be confirmed.
    @State private var downloadRequest: EpisodeDownloadRequest?
    /// `POTLUCK_DOWNLOAD_MENU`: a download menu's items in a popover, for
    /// pictures.
    @State private var menuPicture: String?

    init(id: ShowID, season: Int? = nil) {
        self.id = id
        opensAtSeason = season != nil
        _pickedSeason = State(initialValue: season)
    }

    /// The season number that stands for episodes with no number.
    private static let unnumbered = -1
    private static let episodesID = "episodes"

    /// Looked up each time, so the screen follows servers going and coming.
    private var entry: ShowEntry? { app.showEntry(for: id) }

    var body: some View {
        Group {
            if let entry {
                let next = app.nextEpisode(in: entry)
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            // Side by side when there is room, stacked on a
                            // narrow window or a phone.
                            if width >= 640 {
                                HStack(alignment: .top, spacing: 28) {
                                    poster(entry).frame(width: 200)
                                    details(entry, next: next).frame(maxWidth: 640, alignment: .leading)
                                    Spacer(minLength: 0)
                                }
                            } else {
                                VStack(alignment: .leading, spacing: 20) {
                                    poster(entry).frame(maxWidth: 160)
                                    details(entry, next: next)
                                }
                            }
                            episodes(entry, next: next)
                                .id(Self.episodesID)
                            servers(entry)
                        }
                        .padding([.horizontal, .top])
                        .frame(maxWidth: .infinity, alignment: .leading)
                        CastRow(metadata: entry.show.metadata)
                            .padding(.top, 28)
                        MoreLikeThisRow(id: .show(entry.id))
                            .padding(.vertical, 28)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                    .navigationTitle(entry.show.title)
                    .episodeDownloadConfirmation($downloadRequest)
                    .task {
                        // Asked for at a season: its episodes on top, once the
                        // page knows its width.
                        guard opensAtSeason, !hasScrolled else { return }
                        hasScrolled = true
                        try? await Task.sleep(for: .milliseconds(100))
                        scroll.scrollTo(Self.episodesID, anchor: .top)
                    }
                    .onAppear { takeLaunchDownload(entry) }
                    .onChange(of: app.launchEpisodeDownload) { takeLaunchDownload(entry) }
                    #if DEBUG
                    .task {
                        // After the page has settled, so the popover has its place.
                        guard let wanted = AppModel.downloadMenuPicture else { return }
                        try? await Task.sleep(for: .seconds(1))
                        menuPicture = wanted
                    }
                    #endif
                }
            } else {
                ContentUnavailableView(
                    "No longer in the library",
                    systemImage: "tv",
                    description: Text("The server that held this was removed, or the show was taken off it.")
                )
            }
        }
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func poster(_ entry: ShowEntry) -> some View {
        PosterImage(title: entry.show.title, systemImage: "tv", sources: app.posterSources(for: entry))
            .saturation(entry.isPlayable ? 1 : 0)
            .opacity(entry.isPlayable ? 1 : 0.5)
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: The top of the page

    @ViewBuilder
    private func details(_ entry: ShowEntry, next: NextEpisode?) -> some View {
        let show = entry.show
        let isWatched = app.isWatched(entry)

        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(show.title)
                    .font(.largeTitle.bold())
                TitleFactsLine(facts: facts(entry, isWatched: isWatched), metadata: show.metadata, video: entry.video)
            }

            if let reason = entry.unavailableReason(health: { app.health(of: $0) }, serverName: app.serverName) {
                Label(reason, systemImage: "wifi.slash")
                    .foregroundStyle(.secondary)
                Text("It will be playable again when a server holding it comes back.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if let next {
                nextButton(next, in: entry)
            }

            HStack(spacing: 20) {
                Button {
                    app.setPlayed(!isWatched, for: entry.episodes)
                } label: {
                    Label(
                        isWatched ? "Mark Show as Unwatched" : "Mark Show as Watched",
                        systemImage: isWatched ? "circle" : "checkmark.circle"
                    )
                }
                FavouriteButton(isFavourite: app.isFavourite(show)) { app.setFavourite($0, for: show) }
                AddToPlaylistMenu(ids: show.playlistItemIDs)
                EpisodeDownloadMenu(
                    show: entry, episodes: entry.seasons.flatMap(\.episodes),
                    choices: [
                        EpisodeDownloadChoice(selection: .all, name: "All Episodes"),
                        EpisodeDownloadChoice(selection: .unwatched, name: "Unwatched Episodes"),
                    ],
                    noun: "Show", request: $downloadRequest
                )
                .popover(isPresented: picturing("show")) {
                    menuItems(entry, episodes: entry.seasons.flatMap(\.episodes), choices: [
                        EpisodeDownloadChoice(selection: .all, name: "All Episodes"),
                        EpisodeDownloadChoice(selection: .unwatched, name: "Unwatched Episodes"),
                    ])
                }
            }
            .buttonStyle(.borderless)

            if let overview = show.overview, !overview.isEmpty {
                Text(overview)
                    .fixedSize(horizontal: false, vertical: true)
            }

            CollectionMembership(collections: app.collections(containing: show))

            TitleDetails(title: show.title, metadata: show.metadata, isShow: true)
        }
    }

    @ViewBuilder
    private func nextButton(_ next: NextEpisode, in entry: ShowEntry) -> some View {
        let episode = next.episode
        let name = episode.episode.shortLabel
        VStack(alignment: .leading, spacing: 6) {
            Button {
                app.play(episode, of: entry)
            } label: {
                Label(
                    next.position > 0
                        ? "Resume \(name) from \(Duration.seconds(next.position).formattedAsTime)"
                        : next.kind == .start ? "Play \(name)" : "Play Next: \(name)",
                    systemImage: "play.fill"
                )
                .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!episode.isPlayable)
            // Held, the sizes to play at until the app quits.
            .contextMenu {
                if episode.isPlayable {
                    PlayAtItems(file: PlayableFile(episode)) { app.play(episode, of: entry) }
                }
            }

            if let reason = episode.unavailableReason(serverName: app.serverName) {
                Label("\(name) cannot be played now: \(reason)", systemImage: "wifi.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text(episode.episode.title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                SessionQualityNote()
            }
        }
    }

    private func facts(_ entry: ShowEntry, isWatched: Bool) -> [String] {
        var facts: [String] = []
        if let year = entry.show.year { facts.append(String(year)) }
        let seasons = entry.seasons.count(where: { !$0.isSpecials })
        if seasons > 0 { facts.append(seasons == 1 ? "1 season" : "\(seasons) seasons") }
        facts.append(entry.episodeCount == 1 ? "1 episode" : "\(entry.episodeCount) episodes")
        if entry.isPlayable, entry.playableCount < entry.episodeCount {
            facts.append("\(entry.playableCount) available now")
        }
        if isWatched { facts.append("Watched") }
        return facts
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

            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasonNumbers(entry), id: \.self) { number in
                            SeasonChip(
                                name: name(ofSeason: number),
                                isSelected: number == season,
                                isPlayable: episodes(of: number, in: entry).contains(where: \.isPlayable)
                            ) { pickedSeason = number }
                        }
                    }
                }

                HStack {
                    Text(summary(of: list))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if season != Self.unnumbered {
                        let choice = EpisodeDownloadChoice(selection: .season(season), name: name(ofSeason: season))
                        EpisodeDownloadMenu(show: entry, episodes: list, choices: [choice], noun: "Season", request: $downloadRequest)
                            .font(.callout)
                            .popover(isPresented: picturing("season")) {
                                menuItems(entry, episodes: list, choices: [choice])
                            }
                    }
                    if season != Self.unnumbered {
                        AddToPlaylistMenu(ids: entry.show.playlistItemIDs(season: season))
                            .fixedSize()
                            .font(.callout)
                    }
                    Button(allWatched ? "Mark Season as Unwatched" : "Mark Season as Watched") {
                        app.setPlayed(!allWatched, for: list)
                    }
                    .buttonStyle(.borderless)
                    .font(.callout)
                }

                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(list) { episode in
                        EpisodeRow(episode: episode, show: entry, isNext: episode.id == next?.id)
                        Divider()
                    }
                }
            }
        }
    }

    // MARK: Downloading a season or the show

    /// `POTLUCK_DOWNLOAD_SEASON`: plans what the launch asked for and asks
    /// to confirm it, on the season asked for.
    private func takeLaunchDownload(_ entry: ShowEntry) {
        guard let asked = app.launchEpisodeDownload, entry.show.allIDs.contains(asked.show) else { return }
        app.launchEpisodeDownload = nil
        let name: String
        switch asked.selection {
        case let .season(number):
            pickedSeason = number
            name = self.name(ofSeason: number)
        case .all: name = "All Episodes"
        case .unwatched: name = "Unwatched Episodes"
        }
        downloadRequest = EpisodeDownloadRequest(batch: app.downloadPlan(asked.selection, of: entry, at: asked.quality), name: name)
    }

    private func picturing(_ menu: String) -> Binding<Bool> {
        Binding(get: { menuPicture == menu }, set: { if !$0 { menuPicture = nil } })
    }

    /// A download menu's items as a list, for pictures: a menu cannot be
    /// opened from code.
    private func menuItems(_ entry: ShowEntry, episodes: [EpisodeEntry], choices: [EpisodeDownloadChoice]) -> some View {
        List {
            EpisodeDownloadItems(show: entry, state: app.downloads.state(of: episodes), choices: choices, request: $downloadRequest)
        }
        .frame(minWidth: 280, minHeight: 300)
    }

    private func summary(of episodes: [EpisodeEntry]) -> String {
        let playable = episodes.count(where: \.isPlayable)
        let count = episodes.count == 1 ? "1 episode" : "\(episodes.count) episodes"
        if playable == 0 { return "\(count) · none available now" }
        return playable < episodes.count ? "\(count) · \(playable) available now" : count
    }

    // MARK: Where it is

    private func servers(_ entry: ShowEntry) -> some View {
        let copies = entry.show.copies
        return VStack(alignment: .leading, spacing: 8) {
            Text(copies.count == 1 ? "On one server" : "On \(copies.count) servers")
                .font(.headline)
            ForEach(copies) { copy in
                let health = app.health(of: copy.remoteID)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Circle().fill(health.color).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.serverName(copy.remoteID))
                        Text("\(health.summary) · \(copy.episodes.count == 1 ? "1 episode" : "\(copy.episodes.count) episodes")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// One season in the row of seasons. Greyed when none of it is online.
private struct SeasonChip: View {
    let name: String
    let isSelected: Bool
    let isPlayable: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if !isPlayable {
                    Image(systemName: "wifi.slash")
                        .font(.caption2)
                }
                Text(name)
            }
            .font(.callout.weight(isSelected ? .semibold : .regular))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(isPlayable ? .primary : .secondary))
            .background(
                isSelected ? AnyShapeStyle(isPlayable ? Color.accentColor : Color.gray) : AnyShapeStyle(.quaternary.opacity(0.6)),
                in: Capsule()
            )
            .opacity(isPlayable || isSelected ? 1 : 0.6)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// One episode in a season's list. Pressing it plays it, from where it was
/// stopped when it was.
private struct EpisodeRow: View {
    @Environment(AppModel.self) private var app
    let episode: EpisodeEntry
    let show: ShowEntry
    let isNext: Bool

    var body: some View {
        let merged = episode.episode
        let watch = app.watchEntry(for: merged)
        let reason = episode.unavailableReason(serverName: app.serverName)
        let isPlayed = watch?.isPlayed == true

        HStack(alignment: .top, spacing: 12) {
            Button {
                app.play(episode, of: show)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    picture(watch: watch, isPlayable: reason == nil)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(heading(merged))
                                .font(.body.weight(.medium))
                                .foregroundStyle(reason == nil ? .primary : .secondary)
                                .lineLimit(2)
                            if isNext, reason == nil {
                                Text("Next")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.tint.opacity(0.2), in: Capsule())
                            }
                        }
                        HStack(spacing: 6) {
                            Text(facts(merged, watch: watch))
                            if let download = app.downloads.download(for: episode) {
                                Label(download.isDone ? "Downloaded" : DownloadState.text(download), systemImage: download.isDone ? "arrow.down.circle.fill" : "arrow.down.circle")
                                    .labelStyle(.titleAndIcon)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let reason {
                            Label(reason, systemImage: "wifi.slash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let overview = merged.overview, !overview.isEmpty {
                            Text(overview)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(reason != nil)

            Button {
                app.setPlayed(!isPlayed, for: [episode])
            } label: {
                Image(systemName: isPlayed ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isPlayed ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isPlayed ? "Mark as Unwatched" : "Mark as Watched")
            .accessibilityLabel(isPlayed ? "Watched. Mark as unwatched" : "Mark as watched")
        }
        .padding(.vertical, 10)
        .contextMenu {
            if reason == nil {
                Button("Play from the Beginning") { app.play(episode, of: show, fromBeginning: true) }
                Menu("Play At") {
                    PlayAtItems(file: PlayableFile(episode)) { app.play(episode, of: show) }
                }
            }
            Button(isPlayed ? "Mark as Unwatched" : "Mark as Watched") {
                app.setPlayed(!isPlayed, for: [episode])
            }
            AddToPlaylistMenu(ids: show.show.playlistItemIDs(episode: episode.episode))
            DownloadMenuItems(target: .episode(episode, of: show))
        }
    }

    private func picture(watch: WatchEntry?, isPlayable: Bool) -> some View {
        PosterImage(
            title: episode.episode.title, systemImage: "tv", aspectRatio: 16 / 9,
            sources: app.imageSources(for: episode)
        )
        .frame(width: 150)
        .saturation(isPlayable ? 1 : 0)
        .opacity(isPlayable ? 1 : 0.45)
        .overlay(alignment: .bottom) {
            if let watch, !watch.isPlayed, watch.position > 0,
               let length = watch.duration ?? episode.episode.runtime, length > 0
            {
                ProgressView(value: min(1, watch.position / length))
                    .tint(.white)
                    .padding(6)
                    .background(.black.opacity(0.45))
            }
        }
        .overlay {
            if isPlayable {
                Image(systemName: "play.circle.fill")
                    .font(.title)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.35))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func heading(_ episode: MergedEpisode) -> String {
        episode.number.map { "\($0.episode). \(episode.title)" } ?? episode.title
    }

    private func facts(_ merged: MergedEpisode, watch: WatchEntry?) -> String {
        var facts: [String] = []
        if let runtime = merged.runtime { facts.append(runtime.formattedAsLength) }
        if let watch, !watch.isPlayed, watch.position > 0 {
            facts.append("Stopped at \(Duration.seconds(watch.position).formattedAsTime)")
        }
        if watch?.isPlayed == true { facts.append("Watched") }
        let servers = Set(episode.copies.map(\.copy.remoteID))
        facts.append(servers.count == 1 ? app.serverName(servers.first!) : "\(servers.count) servers")
        return facts.joined(separator: " · ")
    }
}
