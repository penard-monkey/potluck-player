// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Downloads
import Merging
import PlayerKit
import Remotes
import SwiftUI

/// A film or an episode, as something to download.
enum DownloadTarget {
    case film(LibraryEntry)
    case episode(EpisodeEntry, of: ShowEntry)

    @MainActor func download(in downloads: DownloadsModel) -> Download? {
        switch self {
        case let .film(entry): downloads.download(for: entry)
        case let .episode(episode, _): downloads.download(for: episode)
        }
    }

    @MainActor func start(at quality: DownloadQuality, sound: DownloadSound = .myLanguages, in downloads: DownloadsModel) {
        switch self {
        case let .film(entry): downloads.download(entry, at: quality, sound: sound)
        case let .episode(episode, show): downloads.download(episode, of: show, at: quality, sound: sound)
        }
    }

    /// The copy a download would come from now.
    var copy: DownloadCopy? {
        switch self {
        case let .film(entry): (entry.nearestCopy ?? entry.movie.copies.first).map(DownloadCopy.init)
        case let .episode(episode, _): (episode.nearestCopy ?? episode.episode.copies.first).map(DownloadCopy.init)
        }
    }

    /// The nearest file's picture, size, length and server, for the sizes
    /// offered.
    private var nearest: (video: VideoInfo?, bytes: Int64?, runtime: TimeInterval?, remoteID: RemoteID?) {
        switch self {
        case let .film(entry):
            let copy = entry.nearestCopy ?? entry.movie.copies.first
            return (copy?.sources.first?.video, copy?.sources.first?.sizeInBytes, copy?.runtime ?? entry.movie.runtime, copy?.remoteID)
        case let .episode(episode, _):
            let copy = episode.nearestCopy ?? episode.episode.copies.first
            return (
                copy?.sources.first?.video, copy?.sources.first?.sizeInBytes, copy?.runtime ?? episode.episode.runtime, copy?.remoteID
            )
        }
    }

    /// "720p, 3 Mbps, up to 1.2 GB": what a size gives for this title,
    /// and "wrong colours" when the server's conversion gets them wrong.
    @MainActor func label(for quality: DownloadQuality, in app: AppModel) -> String {
        let nearest = nearest
        let name = quality.name
        let resolved = quality.resolved(for: nearest.video, sizeInBytes: nearest.bytes, runtime: nearest.runtime)
        var bytes: Int64?
        if let conversion = resolved.conversion, let runtime = nearest.runtime {
            bytes = Int64(runtime * Double(conversion.bytesPerSecond))
            if let size = nearest.bytes { bytes = min(bytes!, size) }
        } else {
            bytes = nearest.bytes
        }
        var parts = [name]
        if quality != .original, resolved == .original { parts.append("the original") }
        if resolved != .original, resolved != .audio { parts.append(resolved.level.label) }
        if let bytes { parts.append((resolved == .original ? "" : "up to ") + bytes.formatted(.byteCount(style: .file))) }
        if resolved != .original, resolved != .audio, let remoteID = nearest.remoteID,
           let note = app.convertedPicture(of: nearest.video, on: remoteID)?.shortNote {
            parts.append(note.lowercased())
        }
        return parts.joined(separator: ", ")
    }
}

/// The sizes to download at, 1080p first as the usual one.
private let offeredSizes: [DownloadQuality] = [.p1080, .p720, .p480, .original, .audio]

extension DownloadQuality {
    /// What a screen calls a size: "720p", "Original", "Audio Only".
    var name: String {
        switch self {
        case .original: "Original"
        case .audio: "Audio Only"
        default: rawValue
        }
    }
}

/// A size to download at: a button, or, when the file has sound in several
/// languages and the size is a conversion (which keeps one), a menu of
/// them: "My Languages" first, as the player would choose, then each.
/// The original keeps every track, so it asks nothing.
struct DownloadSizeItem: View {
    let title: String
    let quality: DownloadQuality
    /// The file's sound languages, as tags, when it has several.
    let languages: [String]
    let start: (DownloadSound) -> Void

    var body: some View {
        if languages.isEmpty || quality == .original {
            Button(title) { start(.myLanguages) }
        } else {
            Menu(title) {
                Section("Sound") {
                    Button("My Languages") { start(.myLanguages) }
                    ForEach(languages, id: \.self) { tag in
                        Button(TrackLanguage.name(of: tag)) { start(.language(tag)) }
                    }
                }
            }
        }
    }
}

/// "Download" in a menu: the sizes, or what can be done with the download
/// there is.
struct DownloadMenuItems: View {
    @Environment(AppModel.self) private var app
    let target: DownloadTarget

    var body: some View {
        let downloads = app.downloads
        if let download = target.download(in: downloads) {
            switch download.state {
            case .done:
                Button("Remove Download", systemImage: "trash", role: .destructive) { downloads.remove(download) }
            case .paused, .failed:
                Button("Resume Download", systemImage: "arrow.down.circle") { downloads.resume(download) }
                Button("Cancel Download", systemImage: "xmark", role: .destructive) { downloads.remove(download) }
            case .queued, .downloading, .waiting:
                Button("Pause Download", systemImage: "pause.circle") { downloads.pause(download) }
                Button("Cancel Download", systemImage: "xmark", role: .destructive) { downloads.remove(download) }
            }
        } else {
            let languages = target.copy.flatMap { downloads.soundLanguages[$0.id] } ?? []
            Menu("Download", systemImage: "arrow.down.circle") {
                ForEach(offeredSizes) { quality in
                    DownloadSizeItem(title: target.label(for: quality, in: app), quality: quality, languages: languages) { sound in
                        target.start(at: quality, sound: sound, in: downloads)
                    }
                }
            }
        }
    }
}

/// The download button on a film's page: the sizes before, the progress
/// during, and "Downloaded" after.
struct DownloadButton: View {
    @Environment(AppModel.self) private var app
    let target: DownloadTarget
    /// `POTLUCK_DOWNLOAD_MENU=film`: the menu's items in a popover, for
    /// pictures, since a menu cannot be opened from code.
    @State private var showsItems = false

    var body: some View {
        let download = target.download(in: app.downloads)
        Menu {
            DownloadMenuItems(target: target)
        } label: {
            label(download)
        } primaryAction: {
            if let download {
                switch download.state {
                case .paused, .failed: app.downloads.resume(download)
                case .queued, .downloading, .waiting: app.downloads.pause(download)
                case .done: break
                }
            } else {
                target.start(at: .standard, in: app.downloads)
            }
        }
        .menuStyle(.button)
        .fixedSize()
        .help(download == nil ? "Download at 1080p; hold for other sizes" : DownloadState.text(download!))
        // The sound languages the menu offers, once per copy.
        .task(id: target.copy?.id) { await app.downloads.loadSoundLanguages(of: target.copy) }
        #if DEBUG
        .popover(isPresented: $showsItems) {
            let languages = target.copy.flatMap { app.downloads.soundLanguages[$0.id] } ?? []
            List {
                Section("Download") {
                    ForEach(offeredSizes) { quality in
                        Button(target.label(for: quality, in: app)) { target.start(at: quality, in: app.downloads) }
                    }
                }
                if !languages.isEmpty {
                    Section("Sound") {
                        Button("My Languages") { target.start(at: .standard, in: app.downloads) }
                        ForEach(languages, id: \.self) { tag in
                            Button(TrackLanguage.name(of: tag)) {
                                target.start(at: .standard, sound: .language(tag), in: app.downloads)
                            }
                        }
                    }
                }
            }
            .frame(minWidth: 380, minHeight: 360)
        }
        .task {
            // After the page has settled, so the popover has its place.
            guard AppModel.downloadMenuPicture == "film" else { return }
            try? await Task.sleep(for: .seconds(1))
            showsItems = true
        }
        #endif
    }

    @ViewBuilder
    private func label(_ download: Download?) -> some View {
        if let download {
            switch download.state {
            case .done: Label("Downloaded", systemImage: "checkmark.circle.fill")
            case .paused: Label("Paused", systemImage: "pause.circle")
            case .failed: Label("Download Failed", systemImage: "exclamationmark.circle")
            case .waiting: Label("Waiting", systemImage: "wifi.slash")
            case .queued: Label("Queued", systemImage: "clock")
            case .downloading:
                Label {
                    Text(download.progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Downloading")
                        .monospacedDigit()
                } icon: {
                    DownloadRing(progress: download.progress)
                }
            }
        } else {
            Label("Download", systemImage: "arrow.down.circle")
        }
    }
}

// MARK: - A season or a whole show

/// A season's or a show's episodes asked for, waiting for the person to
/// confirm before anything is queued.
struct EpisodeDownloadRequest: Identifiable {
    let id = UUID()
    let batch: EpisodeBatch
    /// The sound the converted episodes keep.
    var sound: DownloadSound = .myLanguages
    /// What was asked for, for the question: "Season 1", "All Episodes".
    let name: String
}

/// One way of choosing episodes to download, with its name in the menu.
struct EpisodeDownloadChoice {
    let selection: EpisodeSelection
    /// "Season 1", "All Episodes", "Unwatched Episodes".
    let name: String
}

/// The download menu of a season (tap downloads it at 1080p, hold for the
/// other sizes) or of a show (all episodes or the unwatched ones), with its
/// state: how many are downloaded, and whether some are on their way.
struct EpisodeDownloadMenu: View {
    @Environment(AppModel.self) private var app
    let show: ShowEntry
    /// The episodes whose state it shows: the season's, or the show's.
    let episodes: [EpisodeEntry]
    let choices: [EpisodeDownloadChoice]
    /// "Season" or "Show", for the label before anything is downloaded.
    let noun: String
    @Binding var request: EpisodeDownloadRequest?

    /// The copy of the first episode that has one, whose sound languages
    /// the menu offers for all of them.
    private var sampleCopy: DownloadCopy? {
        episodes.lazy.compactMap { $0.nearestCopy ?? $0.episode.copies.first }.first.map(DownloadCopy.init)
    }

    var body: some View {
        let state = app.downloads.state(of: episodes)
        let languages = sampleCopy.flatMap { app.downloads.soundLanguages[$0.id] } ?? []
        Group {
            if choices.count == 1, !state.isComplete {
                Menu {
                    EpisodeDownloadItems(show: show, state: state, choices: choices, languages: languages, request: $request)
                } label: {
                    label(state)
                } primaryAction: {
                    EpisodeDownloadItems.ask(choices[0], at: .standard, show: show, app: app, request: $request)
                }
            } else {
                Menu {
                    EpisodeDownloadItems(show: show, state: state, choices: choices, languages: languages, request: $request)
                } label: {
                    label(state)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .task(id: sampleCopy?.id) { await app.downloads.loadSoundLanguages(of: sampleCopy) }
        .help(choices.count == 1 ? "Download the \(noun.lowercased()) at 1080p; hold for other sizes" : "Download episodes of the show")
    }

    @ViewBuilder
    private func label(_ state: EpisodeDownloadState) -> some View {
        if state.isComplete {
            Label("\(noun) Downloaded", systemImage: "checkmark.circle.fill")
        } else if state.isEmpty {
            Label("Download \(noun)", systemImage: "arrow.down.circle")
        } else if state.active > 0 {
            Label {
                Text("\(state.downloaded) of \(state.episodes) Downloaded").monospacedDigit()
            } icon: {
                DownloadRing(progress: state.progress)
            }
        } else {
            Label("\(state.downloaded) of \(state.episodes) Downloaded", systemImage: "arrow.down.circle")
        }
    }
}

/// What a season's or a show's download menu offers: the sizes for each
/// choice, then cancelling what is still on its way and removing what is
/// there. Also shown in a popover for pictures (`POTLUCK_DOWNLOAD_MENU`).
struct EpisodeDownloadItems: View {
    @Environment(AppModel.self) private var app
    let show: ShowEntry
    let state: EpisodeDownloadState
    let choices: [EpisodeDownloadChoice]
    /// The episodes' sound languages, when they have several.
    var languages: [String] = []
    @Binding var request: EpisodeDownloadRequest?

    var body: some View {
        if !state.isComplete {
            ForEach(choices, id: \.name) { choice in
                if choices.count == 1 {
                    Section("Download \(choice.name)") { sizes(for: choice) }
                } else {
                    Menu("Download \(choice.name)", systemImage: "arrow.down.circle") { sizes(for: choice) }
                }
            }
        }
        let downloads = app.downloads
        if !state.unfinishedIDs.isEmpty {
            Button("Cancel Downloads", systemImage: "xmark") { downloads.remove(state.unfinishedIDs) }
        }
        if !state.downloadIDs.isEmpty {
            Button("Remove Downloads", systemImage: "trash", role: .destructive) { downloads.remove(state.downloadIDs) }
        }
    }

    private func sizes(for choice: EpisodeDownloadChoice) -> some View {
        ForEach(offeredSizes) { quality in
            DownloadSizeItem(title: Self.sizeName(quality), quality: quality, languages: languages) { sound in
                Self.ask(choice, at: quality, sound: sound, show: show, app: app, request: $request)
            }
        }
    }

    /// "1080p, 6 Mbps".
    static func sizeName(_ quality: DownloadQuality) -> String {
        quality == .original || quality == .audio ? quality.name : "\(quality.rawValue), \(quality.level.label)"
    }

    /// Works out what the choice adds and asks the person to confirm.
    @MainActor
    static func ask(
        _ choice: EpisodeDownloadChoice, at quality: DownloadQuality, sound: DownloadSound = .myLanguages, show: ShowEntry,
        app: AppModel, request: Binding<EpisodeDownloadRequest?>
    ) {
        request.wrappedValue = EpisodeDownloadRequest(
            batch: app.downloadPlan(choice.selection, of: show, at: quality), sound: sound, name: choice.name
        )
    }
}

extension View {
    /// Asks before queueing a season's or a show's downloads: how many
    /// episodes, about how much, and whether that is more than the space
    /// left on the device.
    func episodeDownloadConfirmation(_ request: Binding<EpisodeDownloadRequest?>) -> some View {
        modifier(EpisodeDownloadConfirmation(request: request))
    }
}

private struct EpisodeDownloadConfirmation: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var request: EpisodeDownloadRequest?

    func body(content: Content) -> some View {
        let shown = request
        content.alert(
            shown.map(title) ?? "",
            isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
            presenting: shown
        ) { asked in
            if asked.batch.isEmpty {
                Button("OK") {}
            } else {
                Button(asked.batch.count == 1 ? "Download 1 Episode" : "Download \(asked.batch.count) Episodes") {
                    app.downloads.queue(asked.batch, sound: asked.sound)
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: { asked in
            Text(message(asked))
        }
    }

    private func title(_ asked: EpisodeDownloadRequest) -> String {
        asked.batch.isEmpty ? "Nothing to Download" : "Download \(asked.name)?"
    }

    private func message(_ asked: EpisodeDownloadRequest) -> String {
        let batch = asked.batch
        if batch.isEmpty {
            return batch.alreadyThere > 0
                ? "Every episode is already downloaded or on its way."
                : "There are no episodes to download."
        }
        let size = batch.quality.name
        let episodes = batch.count == 1 ? "1 episode" : "\(batch.count) episodes"
        var lines: [String] = []
        if batch.estimatedBytes > 0 {
            var bytes = "about \(batch.estimatedBytes.formatted(.byteCount(style: .file)))"
            if batch.unknownSizes > 0 { bytes += ", and \(batch.unknownSizes) of unknown size" }
            lines.append("\(episodes) at \(size), \(bytes).")
        } else {
            lines.append("\(episodes) at \(size).")
        }
        if case let .language(tag) = asked.sound, batch.quality != .original {
            lines.append("Sound in \(TrackLanguage.name(of: tag)) where an episode has it.")
        }
        if batch.alreadyThere > 0 {
            lines.append(batch.alreadyThere == 1
                ? "1 other is already downloaded or on its way."
                : "\(batch.alreadyThere) others are already downloaded or on their way.")
        }
        if batch.waitingCount > 0 {
            lines.append(batch.waitingCount == 1
                ? "1 has no server online now and will wait for one."
                : "\(batch.waitingCount) have no server online now and will wait for one.")
        }
        let available = app.downloads.availableBytes
        if batch.exceeds(available: available), let available {
            lines.append("That is more than the \(available.formatted(.byteCount(style: .file))) free on this device.")
        }
        return lines.joined(separator: "\n")
    }
}

/// A small ring filling as a download comes in.
struct DownloadRing: View {
    let progress: Double?

    var body: some View {
        ZStack {
            Circle().stroke(.tertiary, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: progress ?? 0.05)
                .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 16, height: 16)
    }
}

/// What a download's state says on screen.
enum DownloadState {
    static func text(_ download: Download) -> String {
        let size = sizeText(download)
        switch download.state {
        case .queued: return "Queued"
        case .downloading:
            if let progress = download.progress {
                return "\(progress.formatted(.percent.precision(.fractionLength(0)))) of \(size)"
            }
            return "Downloading, \(Int64(download.bytesWritten).formatted(.byteCount(style: .file)))"
        case .paused: return "Paused"
        case .waiting: return "Waiting for a server holding it"
        case .done: return size
        case let .failed(reason): return reason
        }
    }

    static func sizeText(_ download: Download) -> String {
        let bytes = download.isDone ? download.bytesWritten : (download.expectedBytes ?? download.bytesWritten)
        let size = bytes.formatted(.byteCount(style: .file))
        return download.isEstimate && !download.isDone ? "up to \(size)" : size
    }

    /// "1.2 MB/s".
    static func speedText(_ bytesPerSecond: Double) -> String {
        // Not "Zero kB/s".
        guard bytesPerSecond >= 1 else { return "0 KB/s" }
        return "\(Int64(bytesPerSecond.rounded()).formatted(.byteCount(style: .file)))/s"
    }

    /// "1.2 MB/s · 3 min left", while bytes come; nil until the speed is
    /// known. A stall says so instead (`stallText`).
    static func speedLine(_ download: Download, _ speed: DownloadSpeed) -> String? {
        guard !speed.isStalled, let rate = speed.bytesPerSecond else { return nil }
        var parts = [speedText(rate)]
        if let left = speed.secondsLeft(for: download) {
            parts.append(timeLeft(left))
        }
        return parts.joined(separator: " · ")
    }

    /// "Stalled: nothing for 25 s".
    static func stallText(_ speed: DownloadSpeed) -> String? {
        guard let quiet = speed.stalledFor else { return nil }
        let quietFor = quiet < .seconds(60)
            ? "\(quiet.components.seconds) s"
            : quiet.formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 1))
        return "Stalled: nothing for \(quietFor)"
    }

    /// "3 min left", "1 hr, 5 min left", "under a minute left". An
    /// estimate's size only makes it rougher.
    static func timeLeft(_ seconds: TimeInterval) -> String {
        guard seconds >= 60 else { return "under a minute left" }
        let rounded = Duration.seconds((seconds / 60).rounded() * 60)
        return "\(rounded.formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2))) left"
    }

    static func quality(_ download: Download) -> String {
        let quality = download.resolvedQuality ?? download.quality
        return quality.name
    }

    /// "Spanish sound": the sound a converted download kept, when its file
    /// had sound in more than one language.
    static func sound(_ download: Download) -> String? {
        guard (download.resolvedQuality ?? download.quality) != .original, let code = download.soundLanguage,
              let tag = TrackLanguage.tag(code)
        else { return nil }
        return "\(TrackLanguage.name(of: tag)) sound"
    }
}

// MARK: - The Downloads place

/// Downloads on the home screen, newest first. Nothing when there are none.
struct DownloadsRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let downloads = app.downloads.all.reversed()
        if !downloads.isEmpty {
            BrowseRow(title: "Downloads", seeAll: .downloads) {
                ForEach(Array(downloads.prefix(BrowseSnapshot.rowLength))) { download in
                    DownloadCard(download: download)
                        .frame(width: RowMetrics.posterWidth)
                }
            }
        }
    }
}

/// A download's poster: plays it when it is done, with its progress until
/// then.
private struct DownloadCard: View {
    @Environment(AppModel.self) private var app
    let download: Download

    var body: some View {
        let found = DownloadedTitle(download, in: app)
        Button {
            found.open(in: app)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                found.poster(in: app)
                    .overlay(alignment: .bottom) {
                        if !download.isDone {
                            ProgressView(value: download.progress ?? 0)
                                .tint(.white)
                                .padding(6)
                                .background(.black.opacity(0.5))
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if download.isDone {
                            Image(systemName: "arrow.down.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .tint)
                                .font(.title3)
                                .padding(6)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(download.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(download.detail.map { "\($0) · \(DownloadState.text(download))" } ?? DownloadState.text(download))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu { DownloadActions(download: download) }
    }
}

/// A download's film or episode in the catalog, when it is still there.
@MainActor
private struct DownloadedTitle {
    let download: Download
    var film: LibraryEntry?
    var episode: (EpisodeEntry, ShowEntry)?

    init(_ download: Download, in app: AppModel) {
        self.download = download
        switch download.item {
        case let .film(id):
            film = app.entries.first { $0.movie.allIDs.contains(id) }
        case let .episode(id, showID):
            if let show = app.showEntries.first(where: { $0.show.allIDs.contains(showID) }),
               let entry = show.episode(for: id)
            {
                episode = (entry, show)
            }
        }
    }

    func open(in app: AppModel) {
        if let film {
            if download.isDone { app.play(film) } else { app.path.append(.title(film.id)) }
        } else if let (entry, show) = episode {
            if download.isDone { app.play(entry, of: show) } else { app.path.append(.show(show.id)) }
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

/// What can be done with a download, in its menu.
private struct DownloadActions: View {
    @Environment(AppModel.self) private var app
    let download: Download

    var body: some View {
        let downloads = app.downloads
        switch download.state {
        case .done:
            let found = DownloadedTitle(download, in: app)
            if found.film != nil || found.episode != nil {
                Button("Play", systemImage: "play.fill") { found.open(in: app) }
            }
        case .paused, .failed:
            Button("Resume", systemImage: "arrow.down.circle") { downloads.resume(download) }
        case .queued, .downloading, .waiting:
            Button("Pause", systemImage: "pause.circle") { downloads.pause(download) }
        }
        Button(download.isDone ? "Remove Download" : "Cancel Download", systemImage: "trash", role: .destructive) {
            downloads.remove(download)
        }
    }
}

/// Every download, with its progress, and the space they take.
struct DownloadsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var confirmsRemovingAll = false

    var body: some View {
        let downloads = app.downloads
        let groups = DownloadGroup.grouped(downloads.all)
        let films = groups.compactMap { group -> Download? in
            if case let .film(download) = group { return download }
            return nil
        }
        let shows = groups.compactMap { group -> DownloadGroup.ShowDownloads? in
            if case let .show(show) = group { return show }
            return nil
        }
        List {
            Section {
                // How fast everything under way comes in, together: on
                // the page, since the toolbar folds into a menu on the iPad.
                if let total = downloads.totalSpeed {
                    LabeledContent {
                        if downloads.isStalled {
                            Text("\(Image(systemName: "exclamationmark.triangle.fill")) Stalled").foregroundStyle(.orange)
                        } else {
                            Text(DownloadState.speedText(total)).monospacedDigit()
                        }
                    } label: {
                        Label("Downloading", systemImage: "arrow.down.circle")
                    }
                    .accessibilityLabel(downloads.isStalled ? "Downloads stalled" : "Downloading at \(DownloadState.speedText(total))")
                }
                LabeledContent("On this device", value: downloads.bytesUsed.formatted(.byteCount(style: .file)))
            } footer: {
                Text("Downloads stay on this device only. They are not backed up or synced, and they play with no server online.")
            }
            if !films.isEmpty {
                Section("Films") {
                    ForEach(films) { DownloadRow(download: $0) }
                }
            }
            // Each show's episodes under it, by season, in order.
            ForEach(shows) { show in
                Section {
                    ForEach(show.seasons) { season in
                        if show.seasons.count > 1 || season.number != 1 {
                            Text(seasonName(season.number))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(season.downloads) { DownloadRow(download: $0, showsTitle: false) }
                    }
                } header: {
                    ShowDownloadsHeader(show: show)
                }
            }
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

    private func seasonName(_ number: Int?) -> String {
        switch number {
        case nil: "Other"
        case 0: "Specials"
        case let number?: "Season \(number)"
        }
    }
}

/// A show's heading in the downloads list: its name, how many episodes
/// and how many are still coming, and what can be done with them all.
private struct ShowDownloadsHeader: View {
    @Environment(AppModel.self) private var app
    let show: DownloadGroup.ShowDownloads

    var body: some View {
        let all = show.downloads
        let unfinished = Set(all.filter { !$0.isDone }.map(\.id))
        let active = Set(all.filter(\.state.isActive).map(\.id))
        let paused = Set(all.filter { $0.state == .paused }.map(\.id))
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(show.title)
                Text(summary(all, unfinished: unfinished.count))
                    .font(.caption)
                    .textCase(nil)
            }
            Spacer()
            Menu {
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
                    app.downloads.remove(Set(all.map(\.id)))
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .accessibilityLabel("Downloads of this show")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
        }
    }

    private func summary(_ all: [Download], unfinished: Int) -> String {
        let count = all.count == 1 ? "1 episode" : "\(all.count) episodes"
        return unfinished == 0 ? count : "\(count) · \(unfinished) still to come"
    }
}

/// One download in the list. Under a show's heading, `showsTitle` false
/// leads with the episode instead of the show's name.
private struct DownloadRow: View {
    @Environment(AppModel.self) private var app
    let download: Download
    var showsTitle = true

    var body: some View {
        let found = DownloadedTitle(download, in: app)
        HStack(spacing: 12) {
            Button {
                found.open(in: app)
            } label: {
                HStack(spacing: 12) {
                    found.poster(in: app)
                        .frame(width: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(showsTitle ? download.title : download.detail ?? download.title)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        Text([showsTitle ? download.detail : nil, DownloadState.quality(download), DownloadState.sound(download)].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !download.isDone {
                            ProgressView(value: download.progress ?? 0)
                        }
                        status
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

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
        .padding(.vertical, 4)
        .contextMenu { DownloadActions(download: download) }
        #if !os(macOS)
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { app.downloads.remove(download) }
        }
        #endif
    }

    /// The state, and while it downloads its speed and time left, or that
    /// it stalled: on one line when they fit, else on two (a narrow
    /// window).
    @ViewBuilder
    private var status: some View {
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
        .accessibilityLabel(title)
    }
}
