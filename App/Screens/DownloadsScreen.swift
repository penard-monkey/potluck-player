// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Downloads
import Merging
import SwiftUI
import WatchHistory

// The Downloads place: what is on its way at the top, then what is on the
// device as posters, films and shows apart, each opening a page of what is
// downloaded of it. The menus that start a download are in
// DownloadViews.swift.

/// Everything downloaded or on its way, and the space it takes.
struct DownloadsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var confirmsRemovingAll = false

    var body: some View {
        let downloads = app.downloads
        let here = app.downloadGroups.filter(\.isOnDevice)
        let films = here.filter { if case .film = $0 { true } else { false } }
        let shows = here.filter { if case .show = $0 { true } else { false } }
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !downloads.isEmpty {
                    UnfinishedDownloads()
                    grid("Films", films)
                    grid("Shows", shows)
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("On this device", value: downloads.bytesUsed.formatted(.byteCount(style: .file)))
                            .monospacedDigit()
                        Text("Downloads stay on this device only. They are not backed up or synced, and they play with no server online.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .overlay {
            if downloads.isEmpty {
                ContentUnavailableView(
                    "No Downloads", systemImage: "arrow.down.circle",
                    description: Text("Hold a film or an episode, or use the button on its page, and choose Download.")
                )
            }
        }
        .navigationTitle("Downloads")
        .toolbar {
            // Pause All while anything is on its way, Resume All once
            // everything the person paused is all there is left.
            if downloads.canPauseAll {
                ToolbarItem(placement: .primaryAction) {
                    Button("Pause All", systemImage: "pause.circle") { downloads.pauseAll() }
                        .help("Pause every download; each keeps what it has")
                }
            }
            if downloads.canResumeAll {
                ToolbarItem(placement: .primaryAction) {
                    Button("Resume All", systemImage: "arrow.down.circle") { downloads.resumeAll() }
                        .help("Resume every paused download, in its order")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Delete All", systemImage: "trash", role: .destructive) { confirmsRemovingAll = true }
                    .disabled(downloads.isEmpty)
                    .help("Delete every download from this device")
            }
        }
        .confirmationDialog(
            "Delete all downloads from this device?", isPresented: $confirmsRemovingAll, titleVisibility: .visible
        ) {
            Button("Delete All Downloads", role: .destructive) { downloads.removeAll() }
        } message: {
            Text("They can be downloaded again while a server holding them is online.")
        }
    }

    @ViewBuilder
    private func grid(_ title: String, _ groups: [DownloadGroup]) -> some View {
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.title3.weight(.semibold))
                PosterGrid {
                    ForEach(groups) { DownloadedLink(group: $0) }
                }
            }
        }
    }
}

extension AppModel {
    /// Every download by film and show, the newest first, each show under
    /// the ID the library knows it by.
    var downloadGroups: [DownloadGroup] {
        DownloadGroup.grouped(downloads.all) { showEntry(for: $0)?.id ?? $0 }
    }

    /// Why a download's page cannot be opened: the library does not have
    /// its title, or has not been read yet.
    fileprivate var noPageReason: String {
        hasLoadedLibrary ? "No longer in the library" : "The library is still loading"
    }

    /// A show's page, at `season` when given; nil when the library does not
    /// have the show.
    fileprivate func page(ofShow id: ShowID, season: Int? = nil) -> Route? {
        guard let show = showEntry(for: id) else { return nil }
        return season.map { .season(show.id, $0) } ?? .show(show.id)
    }

    fileprivate func film(for id: MovieID) -> LibraryEntry? {
        entries.first { $0.movie.allIDs.contains(id) }
    }
}

// MARK: - What is on its way

/// Every download that is not finished, together, with how fast they come
/// in. Nothing when everything is here.
private struct UnfinishedDownloads: View {
    @Environment(AppModel.self) private var app
    /// A season queued in one go would push the posters off the screen.
    @State private var showsAll = false
    private static let shownAtFirst = 4

    var body: some View {
        let downloads = app.downloads
        // What comes in now first, then the queue in its order.
        let waiting = downloads.all.filter { !$0.isDone }
        let all = waiting.filter { $0.state == .downloading } + waiting.filter { $0.state != .downloading }
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("On Their Way").font(.title3.weight(.semibold))
                    Spacer()
                    if let total = downloads.totalSpeed {
                        Group {
                            if downloads.isStalled {
                                Text("\(Image(systemName: "exclamationmark.triangle.fill")) Stalled").foregroundStyle(.orange)
                            } else {
                                Text(DownloadState.speedText(total)).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .font(.callout)
                        .accessibilityLabel(
                            downloads.isStalled ? "Downloads stalled" : "Downloading at \(DownloadState.speedText(total))"
                        )
                    }
                }
                VStack(spacing: 0) {
                    ForEach(showsAll ? all : Array(all.prefix(Self.shownAtFirst))) { download in
                        DownloadRow(download: download, heading: .title)
                        Divider()
                    }
                }
                if all.count > Self.shownAtFirst {
                    Button(showsAll ? "Show Fewer" : "Show All \(all.count)") { showsAll.toggle() }
                        .buttonStyle(.borderless)
                        .font(.callout)
                }
            }
        }
    }
}

// MARK: - Posters

/// Downloads on the home screen, newest first, a poster for each title.
/// Nothing when there are none.
struct DownloadsRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let groups = app.downloadGroups
        if !groups.isEmpty {
            BrowseRow(title: "Downloads", seeAll: .downloads) {
                ForEach(groups.prefix(BrowseSnapshot.rowLength)) { group in
                    DownloadedLink(group: group)
                        .frame(width: RowMetrics.posterWidth)
                }
            }
        }
    }
}

/// A film's or show's poster, opening the page of what is downloaded of it.
private struct DownloadedLink: View {
    @Environment(AppModel.self) private var app
    let group: DownloadGroup

    var body: some View {
        switch group {
        case let .film(film):
            NavigationLink(value: Route.downloadedFilm(film.id)) { DownloadedCard(group: group) }
                .buttonStyle(.plain)
                .contextMenu { DownloadedFilmItems(film: film) }
        case let .show(show):
            NavigationLink(value: Route.downloadedShow(show.show)) { DownloadedCard(group: group) }
                .buttonStyle(.plain)
                .contextMenu { ShowDownloadsItems(show: show) }
        }
    }
}

/// One film or show with something downloaded: its poster, what is on the
/// device ("1080p", "2 versions", "6 episodes") and how much is watched.
private struct DownloadedCard: View {
    @Environment(AppModel.self) private var app
    let group: DownloadGroup

    var body: some View {
        let watch = watched
        VStack(alignment: .leading, spacing: 6) {
            DownloadedPoster(group: group)
                .overlay(alignment: .topTrailing) {
                    if watch.isPlayed { WatchedMark() }
                }
                .overlay(alignment: .bottom) {
                    if let progress = watch.progress {
                        ProgressView(value: progress)
                            .tint(.white)
                            .padding(8)
                            .background(.black.opacity(0.45))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        switch group {
        case let .film(film): film.title
        case let .show(show): show.title
        }
    }

    private var caption: String {
        guard group.isOnDevice else {
            // Nothing here yet: how far it has come.
            guard let coming = group.downloads.first(where: { $0.state == .downloading }) ?? group.downloads.first else { return "" }
            return DownloadState.text(coming)
        }
        switch group {
        case let .film(film):
            return film.finished.count == 1 ? DownloadState.quality(film.finished[0]) : "\(film.finished.count) versions"
        case .show:
            return group.titlesOnDevice == 1 ? "1 episode" : "\(group.titlesOnDevice) episodes"
        }
    }

    /// A film's place in history; a show's tick once every episode here is
    /// watched, and its bar how many of them are.
    private var watched: (isPlayed: Bool, progress: Double?) {
        switch group {
        case let .film(film):
            let watch = app.watch(of: film.versions[0])
            return (watch.isPlayed, watch.progress)
        case let .show(show):
            let count = app.watchCount(of: show.downloads)
            guard count.downloaded > 0, count.watched > 0 else { return (false, nil) }
            return count.watched == count.downloaded
                ? (true, nil) : (false, Double(count.watched) / Double(count.downloaded))
        }
    }
}

/// The tick of what is watched, as on the other posters.
private struct WatchedMark: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .green)
            .font(.title3)
            .padding(6)
            .accessibilityLabel("Watched")
    }
}

/// The poster the library has for a downloaded film or show, or its name
/// when the library no longer has it.
private struct DownloadedPoster: View {
    @Environment(AppModel.self) private var app
    let group: DownloadGroup

    var body: some View {
        switch group {
        case let .film(film):
            PosterImage(title: film.title, sources: app.film(for: film.id).map { app.posterSources(for: $0) } ?? [])
        case let .show(show):
            PosterImage(
                title: show.title, systemImage: "tv", sources: app.showEntry(for: show.show).map { app.posterSources(for: $0) } ?? []
            )
        }
    }
}

// MARK: - A film's downloaded page

/// What is on the device, or on its way, of one film: each version, to play
/// or remove by itself.
struct DownloadedFilmScreen: View {
    @Environment(AppModel.self) private var app
    let id: MovieID

    private var film: TitleDownloads? {
        let ids = app.film(for: id)?.movie.allIDs ?? [id]
        for group in app.downloadGroups {
            if case let .film(film) = group, ids.contains(film.id) { return film }
        }
        return nil
    }

    var body: some View {
        DownloadedPage(title: film?.title, group: film.map(DownloadGroup.film), page: app.film(for: id).map { .title($0.id) }) {
            if let film { details(film) }
        }
    }

    @ViewBuilder
    private func details(_ film: TitleDownloads) -> some View {
        let entry = app.film(for: id)
        let first = app.versionToPlay(for: entry?.movie.allIDs ?? [film.id])
        let watch = app.watch(of: film.versions[0])

        VStack(alignment: .leading, spacing: 4) {
            Text(film.title).font(.largeTitle.bold())
            if let watched = DownloadState.watched(watch) {
                Text(watched).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        if let first {
            FlowLayout(spacing: 12) {
                Button {
                    app.play(first, isNamed: false)
                } label: {
                    Label(
                        watch.position > 0 ? "Resume from \(Duration.seconds(watch.position).formattedAsTime)" : "Play",
                        systemImage: "play.fill"
                    )
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                if watch.position > 0 {
                    Button("From the Beginning") { app.play(first, isNamed: false, fromBeginning: true) }
                }
            }
            .controlSize(.large)
        }
        FlowLayout(spacing: 20) {
            MarkWatchedButton(downloads: [film.versions[0]])
            if let entry {
                Button("Go to Film", systemImage: "info.circle") { app.goToPage(.title(entry.id)) }
                DownloadSizesMenu(target: .film(entry))
                    .menuStyle(.button)
                    .fixedSize(horizontal: false, vertical: true)
                    .task(id: entry.nearestCopy?.id) { await app.downloads.loadSoundLanguages(of: DownloadTarget.film(entry).copy) }
            }
        }
        .buttonStyle(.borderless)
        NotInLibraryNote(isInLibrary: entry != nil)

        VStack(alignment: .leading, spacing: 0) {
            Text(film.versions.count == 1 ? "Downloaded Version" : "Versions").font(.headline).padding(.bottom, 4)
            DownloadedVersions(
                versions: app.downloads.inOrder(film.versions), first: app.source(for: entry?.movie.allIDs ?? [film.id]).download?.id
            )
        }
    }
}

/// Said on a page whose title no server holds any more.
private struct NotInLibraryNote: View {
    @Environment(AppModel.self) private var app
    let isInLibrary: Bool

    var body: some View {
        if !isInLibrary {
            Label(
                app.hasLoadedLibrary ? "No longer in the library. What is downloaded still plays." : app.noPageReason,
                systemImage: "questionmark.folder"
            )
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}

/// A title's versions, one under the other. With several here, the one Play
/// takes at the size picked says so: none, when it would stream.
private struct DownloadedVersions: View {
    let versions: [Download]
    let first: UUID?

    var body: some View {
        let several = versions.count(where: \.isDone) > 1
        ForEach(versions) { version in
            DownloadRow(download: version, heading: .version(playsFirst: several && version.id == first))
            Divider()
        }
    }
}

extension DownloadsModel {
    /// A title's versions as its page lists them.
    fileprivate func inOrder(_ versions: [Download]) -> [Download] {
        guard let first = versions.first else { return [] }
        let ids = Set(versions.map(\.id))
        let ordered = self.versions(for: first.historyIDs).filter { ids.contains($0.id) }
        return ordered.count == versions.count ? ordered : versions
    }
}

extension AppModel {
    /// Opens a title's page from its downloaded page, or goes back to it
    /// when that is where the person came from.
    fileprivate func goToPage(_ page: Route) {
        openDownloaded(page)
    }
}

// MARK: - A show's downloaded page

/// What is on the device, or on its way, of one show: its episodes by
/// season, each with its versions.
struct DownloadedShowScreen: View {
    @Environment(AppModel.self) private var app
    let id: ShowID
    @State private var downloadRequest: EpisodeDownloadRequest?

    private var show: DownloadGroup.ShowDownloads? {
        let ids = app.showEntry(for: id)?.show.allIDs ?? [id]
        for group in app.downloadGroups {
            if case let .show(show) = group, ids.contains(show.show) { return show }
        }
        return nil
    }

    var body: some View {
        DownloadedPage(title: show?.title, group: show.map(DownloadGroup.show), page: app.page(ofShow: id)) {
            if let show { details(show) }
        }
        .episodeDownloadConfirmation($downloadRequest)
    }

    @ViewBuilder
    private func details(_ show: DownloadGroup.ShowDownloads) -> some View {
        let entry = app.showEntry(for: id)
        VStack(alignment: .leading, spacing: 4) {
            Text(show.title).font(.largeTitle.bold())
            Text(summary(show)).foregroundStyle(.secondary).monospacedDigit()
        }
        FlowLayout(spacing: 20) {
            MarkWatchedButton(downloads: show.downloads, verb: "Mark Episodes")
            if let entry {
                Button("Go to Show", systemImage: "info.circle") { app.goToPage(.show(entry.id)) }
                EpisodeDownloadMenu(
                    show: entry, episodes: entry.seasons.flatMap(\.episodes),
                    choices: [
                        EpisodeDownloadChoice(selection: .all, name: "All Episodes"),
                        EpisodeDownloadChoice(selection: .unwatched, name: "Unwatched Episodes"),
                    ],
                    noun: "Show", request: $downloadRequest
                )
            }
            Menu("Downloads", systemImage: "ellipsis.circle") { DownloadGroupActions(downloads: show.downloads) }
                .menuStyle(.button)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Downloads of this show")
        }
        .buttonStyle(.borderless)
        NotInLibraryNote(isInLibrary: entry != nil)

        ForEach(show.seasons) { season in
            VStack(alignment: .leading, spacing: 0) {
                SeasonDownloadsHeading(show: show.show, season: season)
                Divider()
                ForEach(season.episodes) { DownloadedEpisode(episode: $0) }
            }
        }
    }

    private func summary(_ show: DownloadGroup.ShowDownloads) -> String {
        let all = show.downloads
        let here = Set(all.filter(\.isDone).flatMap(\.historyIDs))
        let coming = Set(all.filter { !$0.isDone }.flatMap(\.historyIDs)).subtracting(here).count
        var parts = [here.count == 1 ? "1 episode" : "\(here.count) episodes"]
        if coming > 0 { parts.append("\(coming) still to come") }
        if let watched = watchedText(all, in: app) { parts.append(watched) }
        let bytes = all.filter(\.isDone).reduce(Int64(0)) { $0 + $1.bytesWritten }
        if bytes > 0 { parts.append(bytes.formatted(.byteCount(style: .file))) }
        return parts.joined(separator: " · ")
    }
}

/// One episode: a row that plays it, and its versions under it when it has
/// several.
private struct DownloadedEpisode: View {
    @Environment(AppModel.self) private var app
    let episode: TitleDownloads

    var body: some View {
        if episode.versions.count == 1 {
            DownloadRow(download: episode.versions[0], heading: .episode)
            Divider()
        } else {
            let first = app.versionToPlay(for: [episode.id])
            let playsFirst = app.source(for: [episode.id]).download?.id
            VStack(alignment: .leading, spacing: 0) {
                DownloadRow(download: first ?? episode.versions[0], heading: .episodeOfSeveral(episode.versions.count))
                VStack(spacing: 0) {
                    ForEach(app.downloads.inOrder(episode.versions)) { version in
                        Divider()
                        DownloadRow(
                            download: version,
                            heading: .version(playsFirst: episode.finished.count > 1 && version.id == playsFirst)
                        )
                    }
                }
                .padding(.leading, 28)
            }
            Divider()
        }
    }
}

/// A season's heading: its name, how many of its episodes here are watched,
/// and what can be done with them all.
private struct SeasonDownloadsHeading: View {
    @Environment(AppModel.self) private var app
    let show: ShowID
    let season: DownloadGroup.Season

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.headline)
                if let watched = watchedText(season.downloads, in: app) {
                    Text(watched.prefix(1).uppercased() + watched.dropFirst())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Menu {
                items
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(width: 36, height: 36)
                    .accessibilityLabel("Downloads of \(name)")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
        }
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .contextMenu { items }
    }

    @ViewBuilder
    private var items: some View {
        GoToPageButton(title: "Go to Show", page: app.page(ofShow: show, season: season.number))
        MarkWatchedButton(downloads: season.downloads, verb: "Mark Episodes")
        Divider()
        DownloadGroupActions(downloads: season.downloads)
    }

    private var name: String {
        switch season.number {
        case nil: "Other"
        case 0: "Specials"
        case let number?: "Season \(number)"
        }
    }
}

// MARK: - Shared by the pages

/// A downloaded page's frame: the poster beside the rest, or above it where
/// there is no room, as on the title's own page. With nothing downloaded
/// any more it says so.
private struct DownloadedPage<Details: View>: View {
    @Environment(AppModel.self) private var app
    /// Nil once nothing of it is downloaded.
    let title: String?
    let group: DownloadGroup?
    /// The title's own page, when the library has it.
    let page: Route?
    @ViewBuilder let details: Details
    @State private var width: CGFloat = 0

    var body: some View {
        Group {
            if let group {
                ScrollView {
                    Group {
                        if width >= 640 {
                            HStack(alignment: .top, spacing: 28) {
                                poster(group).frame(width: 240)
                                VStack(alignment: .leading, spacing: 16) { details }
                                    .frame(maxWidth: 640, alignment: .leading)
                                Spacer(minLength: 0)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 16) {
                                poster(group).frame(maxWidth: 140)
                                details
                            }
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            } else {
                ContentUnavailableView {
                    Label("Nothing Downloaded", systemImage: "arrow.down.circle")
                } description: {
                    Text("Nothing of it is on this device any more.")
                } actions: {
                    if let page { Button("Go to Its Page") { app.goToPage(page) } }
                }
            }
        }
        .navigationTitle(title ?? "Downloads")
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func poster(_ group: DownloadGroup) -> some View {
        DownloadedPoster(group: group).clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// "2 of 5 watched", of the episodes on the device; nil with none there.
@MainActor
private func watchedText(_ downloads: [Download], in app: AppModel) -> String? {
    let count = app.watchCount(of: downloads)
    guard count.downloaded > 0 else { return nil }
    return count.watched == count.downloaded ? "all watched" : "\(count.watched) of \(count.downloaded) watched"
}

extension DownloadState {
    /// "Watched", "Stopped at 12:34", or both when it is being watched
    /// again; nil when it was not started.
    fileprivate static func watched(_ watch: DownloadWatch) -> String? {
        let stopped = watch.position > 0 ? "Stopped at \(Duration.seconds(watch.position).formattedAsTime)" : nil
        guard watch.isPlayed else { return stopped }
        return stopped.map { "\($0) · Watched" } ?? "Watched"
    }
}

// MARK: - Menus

/// "Go to Film" or "Go to Show", on the navigation of the tab on show.
/// Disabled, with the reason under it, when there is no page to go to.
private struct GoToPageButton: View {
    @Environment(AppModel.self) private var app
    let title: String
    let page: Route?

    var body: some View {
        Button {
            if let page { app.goToPage(page) }
        } label: {
            Label(title, systemImage: "info.circle")
            if page == nil { Text(app.noPageReason) }
        }
        .disabled(page == nil)
    }
}

/// "Mark as Watched" or the other way round, for a download or a group.
private struct MarkWatchedButton: View {
    @Environment(AppModel.self) private var app
    let downloads: [Download]
    /// "Mark", or for a group "Mark Episodes".
    var verb = "Mark"

    var body: some View {
        let isPlayed = downloads.allSatisfy { app.watch(of: $0).isPlayed }
        Button(isPlayed ? "\(verb) as Unwatched" : "\(verb) as Watched", systemImage: isPlayed ? "circle" : "checkmark.circle") {
            app.setPlayed(!isPlayed, for: downloads)
        }
    }
}

/// Pausing, resuming, cancelling and removing several downloads: a show's or
/// a season's.
private struct DownloadGroupActions: View {
    @Environment(AppModel.self) private var app
    let downloads: [Download]

    var body: some View {
        let unfinished = Set(downloads.filter { !$0.isDone }.map(\.id))
        let active = Set(downloads.filter(\.state.isActive).map(\.id))
        let paused = Set(downloads.filter { $0.state == .paused }.map(\.id))
        if !active.isEmpty {
            Button("Pause Downloads", systemImage: "pause.circle") { app.downloads.pause(active) }
        }
        if !paused.isEmpty {
            Button("Resume Downloads", systemImage: "arrow.down.circle") { app.downloads.resume(paused) }
        }
        if !unfinished.isEmpty {
            Button("Cancel Downloads", systemImage: "xmark") { app.downloads.remove(unfinished) }
        }
        Button("Remove Downloads", systemImage: "trash", role: .destructive) {
            app.downloads.remove(Set(downloads.map(\.id)))
        }
    }
}

/// A downloaded film's menu, on its poster.
private struct DownloadedFilmItems: View {
    @Environment(AppModel.self) private var app
    let film: TitleDownloads

    var body: some View {
        let entry = app.film(for: film.id)
        if let first = app.versionToPlay(for: entry?.movie.allIDs ?? [film.id]) {
            Button("Play", systemImage: "play.fill") { app.play(first, isNamed: false) }
        }
        GoToPageButton(title: "Go to Film", page: entry.map { .title($0.id) })
        MarkWatchedButton(downloads: [film.versions[0]])
        Divider()
        if let entry {
            DownloadMenuItems(target: .film(entry), leadsToDownloads: false)
        } else {
            DownloadGroupActions(downloads: film.versions)
        }
    }
}

/// A downloaded show's menu, on its poster.
private struct ShowDownloadsItems: View {
    @Environment(AppModel.self) private var app
    let show: DownloadGroup.ShowDownloads

    var body: some View {
        GoToPageButton(title: "Go to Show", page: app.page(ofShow: show.show, season: show.seasons.count == 1 ? show.seasons[0].number : nil))
        MarkWatchedButton(downloads: show.downloads, verb: "Mark Episodes")
        Divider()
        DownloadGroupActions(downloads: show.downloads)
    }
}

/// What can be done with one download, in its menu.
private struct DownloadActions: View {
    @Environment(AppModel.self) private var app
    let download: Download
    /// The download's film or show in the library, for its page and its
    /// other sizes.
    let found: DownloadedTitle
    /// The row names the version, and not only the title.
    let isNamed: Bool

    var body: some View {
        let downloads = app.downloads
        switch download.state {
        case .done:
            if found.canPlay(in: app) {
                Button("Play", systemImage: "play.fill") { app.play(download, isNamed: isNamed) }
            }
        case .paused, .failed:
            Button("Resume", systemImage: "arrow.down.circle") { downloads.resume(download) }
        case .queued, .downloading, .waiting:
            Button("Pause", systemImage: "pause.circle") { downloads.pause(download) }
        }
        GoToPageButton(title: found.pageTitle, page: found.page)
        MarkWatchedButton(downloads: [download])
        if let target = found.target { DownloadSizesMenu(target: target) }
        Button(download.isDone ? "Remove Download" : "Cancel Download", systemImage: "trash", role: .destructive) {
            downloads.remove(download)
        }
    }
}

// MARK: - A row

/// A download's film or episode in the catalog, when it is still there. A
/// finished one plays either way: with its title gone, from its file alone.
@MainActor
private struct DownloadedTitle {
    let download: Download
    var film: LibraryEntry?
    var episode: (EpisodeEntry, ShowEntry)?

    init(_ download: Download, in app: AppModel) {
        self.download = download
        switch download.item {
        case let .film(id):
            film = app.film(for: id)
        case let .episode(id, showID):
            if let show = app.showEntry(for: showID), let entry = show.episode(for: id) {
                episode = (entry, show)
            }
        }
    }

    /// Whether the file can be played. While the library loads, it is not
    /// known yet whether the title is in it.
    func canPlay(in app: AppModel) -> Bool {
        download.isDone && (film != nil || episode != nil || app.hasLoadedLibrary)
    }

    /// What to download another version of.
    var target: DownloadTarget? {
        if let film { return .film(film) }
        return episode.map { .episode($0.0, of: $0.1) }
    }

    var pageTitle: String {
        if case .film = download.item { "Go to Film" } else { "Go to Show" }
    }

    /// The film's page, or the show's at the episode's season; nil when the
    /// library does not have it.
    var page: Route? {
        if let film { return .title(film.id) }
        guard let (entry, show) = episode else { return nil }
        return entry.episode.number.map { .season(show.id, $0.season) } ?? .show(show.id)
    }

    /// The page of what is downloaded of it.
    var downloadedPage: Route {
        switch download.item {
        case let .film(id): .downloadedFilm(film?.id ?? id)
        case let .episode(_, show): .downloadedShow(episode?.1.id ?? show)
        }
    }

    @ViewBuilder
    func poster(in app: AppModel) -> some View {
        if let film {
            PosterImage(title: download.title, sources: app.posterSources(for: film))
        } else if let (entry, _) = episode {
            PosterImage(title: download.title, systemImage: "tv", aspectRatio: 2 / 3, sources: app.imageSources(for: entry))
        } else {
            PosterImage(title: download.title, sources: [])
        }
    }
}

/// How much of a download is watched, along the foot of its small poster:
/// slimmer than the system's bar, which would cover half of it.
private struct WatchedBar: View {
    let progress: Double

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.35))
            Rectangle().fill(.white).scaleEffect(x: progress, anchor: .leading)
        }
        .clipShape(Capsule())
        .frame(height: 3)
        .padding(4)
        .background(.black.opacity(0.55))
        .accessibilityHidden(true)
    }
}

/// One download, or an episode with several: pressed, it plays once it is
/// here, and until then opens the page of what is downloaded of its title.
private struct DownloadRow: View {
    enum Heading: Equatable {
        /// The film's or show's name: among downloads of every title.
        case title
        /// The episode's name: under its show's.
        case episode
        /// The episode's name, for one with this many versions, which have
        /// rows of their own under it.
        case episodeOfSeveral(Int)
        /// The version's size and sound: under its title's name.
        case version(playsFirst: Bool)
    }

    @Environment(AppModel.self) private var app
    let download: Download
    let heading: Heading

    var body: some View {
        let found = DownloadedTitle(download, in: app)
        HStack(spacing: 12) {
            Button {
                press(found)
            } label: {
                HStack(spacing: 12) {
                    lead(found)
                    lines(found)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(name)", isEnabled: isVersion && download.isDone)

            if !isOfSeveral {
                switch download.state {
                case .queued, .downloading, .waiting:
                    iconButton("Pause", "pause.circle") { app.downloads.pause(download) }
                case .paused, .failed:
                    iconButton("Resume", "arrow.clockwise.circle") { app.downloads.resume(download) }
                case .done:
                    EmptyView()
                }
                iconButton(download.isDone ? "Delete" : "Cancel", "trash") { app.downloads.remove(download) }
            }
        }
        .padding(.vertical, 8)
        .contextMenu { DownloadActions(download: download, found: found, isNamed: isVersion) }
        .task(id: found.target?.copy?.id) {
            // The sound languages its menu offers. Not for a long queue.
            if isVersion { await app.downloads.loadSoundLanguages(of: found.target?.copy) }
        }
    }

    private var name: String { DownloadState.versionName(download) }

    private var isVersion: Bool {
        if case .version = heading { true } else { false }
    }

    private var isOfSeveral: Bool {
        if case .episodeOfSeveral = heading { true } else { false }
    }

    private func press(_ found: DownloadedTitle) {
        if download.isDone {
            app.play(download, isNamed: isVersion)
        } else if heading == .title {
            app.path.append(found.downloadedPage)
        }
    }

    @ViewBuilder
    private func lead(_ found: DownloadedTitle) -> some View {
        if isVersion {
            Image(systemName: download.isDone ? "play.circle.fill" : "arrow.down.circle.dotted")
                .font(.title)
                .foregroundStyle(download.isDone ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 36)
        } else {
            let watch = app.watch(of: download)
            found.poster(in: app)
                .frame(width: 48)
                .overlay(alignment: .topTrailing) {
                    if watch.isPlayed {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .green)
                            .font(.callout)
                            .padding(3)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let progress = watch.progress { WatchedBar(progress: progress) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }

    @ViewBuilder
    private func lines(_ found: DownloadedTitle) -> some View {
        let watched = isVersion ? nil : DownloadState.watched(app.watch(of: download))
        VStack(alignment: .leading, spacing: 3) {
            switch heading {
            case .title:
                Text(download.title).font(.body.weight(.medium)).lineLimit(2)
                Text([download.detail, name].compactMap(\.self).joined(separator: " · ")).secondaryLine()
            case .episode:
                Text(download.detail ?? download.title).font(.body.weight(.medium)).lineLimit(2)
                Text(name).secondaryLine()
            case let .episodeOfSeveral(count):
                Text(download.detail ?? download.title).font(.body.weight(.medium)).lineLimit(2)
                Text(["\(count) versions", watched].compactMap(\.self).joined(separator: " · ")).secondaryLine()
            case let .version(playsFirst):
                // The mark goes under the name where there is no room.
                FlowLayout(spacing: 8) {
                    Text(name).font(.body.weight(.medium))
                    if playsFirst {
                        Text("Plays First")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.tint.opacity(0.2), in: Capsule())
                    }
                }
            }
            if !isOfSeveral {
                if !download.isDone {
                    ProgressView(value: download.progress ?? 0)
                }
                status(watched: download.isDone ? watched : nil)
                // Beside the size once it is here; until then the state's
                // line is long enough.
                if !download.isDone, let watched { Text(watched).secondaryLine() }
            }
            // The pages say it themselves, once.
            if heading == .title, found.page == nil, app.hasLoadedLibrary {
                Label(app.noPageReason, systemImage: "questionmark.folder").secondaryLine()
            }
        }
        .multilineTextAlignment(.leading)
    }

    /// The state, and while it downloads its speed and time left, or that
    /// it stalled: on one line when they fit, else on two (a narrow
    /// window).
    @ViewBuilder
    private func status(watched: String?) -> some View {
        let state = Text(DownloadState.text(download)).foregroundStyle(stateColor)
        let speed = app.downloads.speed(of: download)
        if let speed, let stall = DownloadState.stallText(speed) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { state; stalled(stall) }
                VStack(alignment: .leading, spacing: 2) { state; stalled(stall) }
            }
            .font(.caption)
            .monospacedDigit()
        } else if let speed, let line = DownloadState.speedLine(download, speed) {
            // The narrowest leaves the time left out rather than break it.
            let rate = speed.bytesPerSecond.map(DownloadState.speedText) ?? line
            ViewThatFits(in: .horizontal) {
                Text("\(state) · \(Text(line).foregroundStyle(.secondary))").lineLimit(1)
                VStack(alignment: .leading, spacing: 2) {
                    state.lineLimit(1)
                    Text(line).foregroundStyle(.secondary).lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 2) {
                    state
                    Text(rate).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .font(.caption)
            .monospacedDigit()
        } else if let watched {
            Text("\(state) · \(Text(watched).foregroundStyle(.secondary))")
                .font(.caption)
                .monospacedDigit()
        } else {
            state
                .font(.caption)
                .monospacedDigit()
        }
    }

    private func stalled(_ text: String) -> some View {
        Text("\(Image(systemName: "exclamationmark.triangle.fill")) \(text)")
            .foregroundStyle(.orange)
            .lineLimit(1)
    }

    private var stateColor: Color {
        if case .failed = download.state { return .red }
        return .secondary
    }

    private func iconButton(_ title: String, _ image: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .font(.title2)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
        // Which one, where several versions are listed together.
        .accessibilityLabel(isVersion ? "\(title) \(name)" : title)
    }
}

extension View {
    fileprivate func secondaryLine() -> some View {
        font(.caption).foregroundStyle(.secondary)
    }
}
