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
import WatchHistory

/// A film or an episode, as something to download.
enum DownloadTarget {
    case film(LibraryEntry)
    case episode(EpisodeEntry, of: ShowEntry)

    /// Its versions, downloaded or on their way: the best first.
    @MainActor func versions(in downloads: DownloadsModel) -> [Download] {
        switch self {
        case let .film(entry): downloads.versions(for: entry)
        case let .episode(episode, _): downloads.versions(for: episode)
        }
    }

    /// The page of what is downloaded of it.
    var downloadedPage: Route {
        switch self {
        case let .film(entry): .downloadedFilm(entry.id)
        case let .episode(_, show): .downloadedShow(show.id)
        }
    }

    /// The languages its file has sound in, when there are several and its
    /// server has said.
    @MainActor func soundLanguages(in downloads: DownloadsModel) -> [String] {
        copy.flatMap { downloads.soundLanguages[$0.id] } ?? []
    }

    /// The sound a size can still be downloaded with: what the menu offers,
    /// without the versions already here or on their way. Empty when there
    /// is nothing left to ask for at that size.
    @MainActor func soundsLeft(at quality: DownloadQuality, in downloads: DownloadsModel) -> [DownloadSound] {
        let versions = versions(in: downloads)
        let resolved = copy?.resolved(quality) ?? quality
        let sounds: [DownloadSound] = quality == .original
            ? [.myLanguages] : [.myLanguages] + soundLanguages(in: downloads).map(DownloadSound.language)
        return sounds.filter { sound in !versions.contains { $0.isVersion(resolved, sound: sound) } }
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
let offeredSizes: [DownloadQuality] = [.p1080, .p720, .p480, .original, .audio]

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
    /// The sound to choose from: one asks nothing.
    let sounds: [DownloadSound]
    let start: (DownloadSound) -> Void

    init(title: String, sounds: [DownloadSound], start: @escaping (DownloadSound) -> Void) {
        self.title = title
        self.sounds = sounds
        self.start = start
    }

    /// `languages` are the files' sound languages, as tags, when they have
    /// several.
    init(title: String, quality: DownloadQuality, languages: [String], start: @escaping (DownloadSound) -> Void) {
        self.init(
            title: title, sounds: quality == .original ? [.myLanguages] : [.myLanguages] + languages.map(DownloadSound.language),
            start: start
        )
    }

    var body: some View {
        if sounds == [.myLanguages] {
            Button(title) { start(.myLanguages) }
        } else {
            Menu(title) {
                Section("Sound") {
                    ForEach(sounds, id: \.self) { sound in
                        Button(Self.name(sound)) { start(sound) }
                    }
                }
            }
        }
    }

    static func name(_ sound: DownloadSound) -> String {
        switch sound {
        case .myLanguages: "My Languages"
        case let .language(tag): TrackLanguage.name(of: tag)
        }
    }
}

/// "Download" in a menu: what can be done with each version there is, and
/// the sizes there are not.
struct DownloadMenuItems: View {
    @Environment(AppModel.self) private var app
    let target: DownloadTarget
    /// False on the page of what is downloaded, which it would lead to.
    var leadsToDownloads = true

    var body: some View {
        let versions = target.versions(in: app.downloads)
        if versions.count == 1 {
            Section(DownloadState.versionLine(versions[0])) { DownloadVersionActions(download: versions[0]) }
        } else {
            ForEach(versions) { version in
                Menu(DownloadState.versionLine(version)) { DownloadVersionActions(download: version) }
            }
        }
        DownloadSizesMenu(target: target)
        if leadsToDownloads, !versions.isEmpty {
            Button("Show in Downloads", systemImage: "square.grid.2x2") { app.openDownloaded(target.downloadedPage) }
        }
    }
}

/// The sizes a title can still be downloaded at, in a menu of their own:
/// "Download", or "Download Another Version" once there is one.
struct DownloadSizesMenu: View {
    @Environment(AppModel.self) private var app
    let target: DownloadTarget

    var body: some View {
        if offeredSizes.contains(where: { !target.soundsLeft(at: $0, in: app.downloads).isEmpty }) {
            Menu(
                target.versions(in: app.downloads).isEmpty ? "Download" : "Download Another Version",
                systemImage: "arrow.down.circle"
            ) {
                DownloadSizes(target: target)
            }
        }
    }
}

/// Those sizes themselves.
struct DownloadSizes: View {
    @Environment(AppModel.self) private var app
    let target: DownloadTarget

    var body: some View {
        ForEach(offeredSizes) { quality in
            let sounds = target.soundsLeft(at: quality, in: app.downloads)
            if !sounds.isEmpty {
                DownloadSizeItem(title: target.label(for: quality, in: app), sounds: sounds) { sound in
                    target.start(at: quality, sound: sound, in: app.downloads)
                }
            }
        }
    }
}

/// What can be done with one version from a title's own menu.
struct DownloadVersionActions: View {
    @Environment(AppModel.self) private var app
    let download: Download

    var body: some View {
        let downloads = app.downloads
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
    }
}

extension AppModel {
    /// Opens the page of what is downloaded of a title, or goes back to it
    /// when it is the page before this one.
    func openDownloaded(_ page: Route) {
        if path.count >= 2, path[path.count - 2] == page { path.removeLast() } else { path.append(page) }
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
        // One on its way first: it is what there is to follow.
        let versions = target.versions(in: app.downloads)
        let download = versions.first { !$0.isDone } ?? versions.first
        Menu {
            DownloadMenuItems(target: target)
        } label: {
            label(download, count: versions.count(where: \.isDone))
        } primaryAction: {
            if let download {
                switch download.state {
                case .paused, .failed: app.downloads.resume(download)
                case .queued, .downloading, .waiting: app.downloads.pause(download)
                case .done: app.openDownloaded(target.downloadedPage)
                }
            } else {
                target.start(at: .standard, in: app.downloads)
            }
        }
        .menuStyle(.button)
        .fixedSize(horizontal: false, vertical: true)
        .help(download.map(DownloadState.versionLine) ?? "Download at 1080p; hold for other sizes")
        // The sound languages the menu offers, once per copy.
        .task(id: target.copy?.id) { await app.downloads.loadSoundLanguages(of: target.copy) }
        #if DEBUG
        .popover(isPresented: $showsItems) {
            let languages = target.soundLanguages(in: app.downloads)
            List {
                ForEach(versions) { version in
                    Section(DownloadState.versionLine(version)) { DownloadVersionActions(download: version) }
                }
                Section(versions.isEmpty ? "Download" : "Download Another Version") {
                    ForEach(offeredSizes.filter { !target.soundsLeft(at: $0, in: app.downloads).isEmpty }) { quality in
                        Button(target.label(for: quality, in: app)) {
                            target.start(at: quality, sound: target.soundsLeft(at: quality, in: app.downloads)[0], in: app.downloads)
                        }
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
    private func label(_ download: Download?, count: Int) -> some View {
        if let download {
            switch download.state {
            case .done:
                Label(count > 1 ? "Downloaded, \(count) Versions" : "Downloaded", systemImage: "checkmark.circle.fill")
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

/// A season's or a show's episodes, a collection's films, or what a
/// playlist plays, asked for,
/// waiting for the person to confirm before anything is queued.
struct EpisodeDownloadRequest: Identifiable {
    /// What the question calls each title.
    enum Noun: String {
        case episode, film, title

        func counted(_ count: Int) -> String { count == 1 ? "1 \(rawValue)" : "\(count) \(rawValue)s" }

        /// "an episode".
        var one: String { self == .episode ? "an episode" : "a \(rawValue)" }
    }

    let id = UUID()
    /// What was asked for, for the question: "Season 1", "All Episodes".
    let name: String
    let noun: Noun
    /// The playlist it downloads, which is then kept downloaded.
    let keep: Keep?

    struct Keep {
        let playlist: PlaylistID
        /// The size or sizes asked for now.
        let adds: [DownloadQuality]
        /// Beside the one it is kept at already.
        let also: Bool
        /// Those it is kept at from then on, and those no longer.
        let sizes: [DownloadQuality]
        let drops: [DownloadQuality]
    }
    /// The titles with no version here: any version counts as downloaded.
    let missing: any DownloadBatch
    /// Every title that lacks this very version, when that is more: some are
    /// here at another size or with other sound.
    let everyTitle: (any DownloadBatch)?
    /// The sound the converted ones keep.
    let sound: DownloadSound

    /// `plan` works out what is asked for with each scope.
    init(
        name: String, noun: Noun = .episode, sound: DownloadSound = .myLanguages, keep: Keep? = nil,
        plan: (DownloadScope) -> any DownloadBatch
    ) {
        self.name = name
        self.noun = noun
        self.sound = sound
        self.keep = keep
        missing = plan(.missing)
        let all = plan(.everyTitle)
        everyTitle = all.count > missing.count ? all : nil
    }

    /// Two sizes are asked for at once.
    var isPair: Bool { (keep?.adds.count ?? 1) > 1 }

    /// What there is to add: the missing titles, then all of them.
    var offers: [any DownloadBatch] {
        (missing.isEmpty ? [] : [missing]) + (everyTitle.map { [$0] } ?? [])
    }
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
            // With all of it here, a tap has nothing to add by itself: the
            // menu says what is here and offers the other sizes.
            if choices.count == 1, !state.isComplete {
                Menu {
                    EpisodeDownloadItems(show: show, state: state, choices: choices, languages: languages, request: $request)
                } label: {
                    DownloadBatchLabel(state: state, noun: noun)
                } primaryAction: {
                    EpisodeDownloadItems.ask(choices[0], at: .standard, show: show, app: app, request: $request)
                }
            } else {
                Menu {
                    EpisodeDownloadItems(show: show, state: state, choices: choices, languages: languages, request: $request)
                } label: {
                    DownloadBatchLabel(state: state, noun: noun)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: sampleCopy?.id) { await app.downloads.loadSoundLanguages(of: sampleCopy) }
        .help(choices.count == 1 ? "Download the \(noun.lowercased()) at 1080p; hold for other sizes" : "Download episodes of the show")
    }
}

/// The label of a menu that downloads several titles: "Download Season",
/// then how many are downloaded and whether some are on their way.
struct DownloadBatchLabel: View {
    let state: EpisodeDownloadState
    /// "Season", "Show", or "All" for a collection.
    let noun: String

    var body: some View {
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
        if choices.count == 1 {
            Section(DownloadState.heading("Download \(choices[0].name)", state)) { sizes(for: choices[0]) }
        } else {
            Section(DownloadState.heading("Download", state)) {
                ForEach(choices, id: \.name) { choice in
                    Menu("Download \(choice.name)", systemImage: "arrow.down.circle") { sizes(for: choice) }
                }
            }
        }
        DownloadBatchRemoval(state: state)
    }

    private func sizes(for choice: EpisodeDownloadChoice) -> some View {
        DownloadBatchSizes(languages: languages) { quality, sound in
            Self.ask(choice, at: quality, sound: sound, show: show, app: app, request: $request)
        }
    }

    /// Works out what the choice adds and asks the person to confirm.
    @MainActor
    static func ask(
        _ choice: EpisodeDownloadChoice, at quality: DownloadQuality, sound: DownloadSound = .myLanguages, show: ShowEntry,
        app: AppModel, request: Binding<EpisodeDownloadRequest?>
    ) {
        request.wrappedValue = EpisodeDownloadRequest(name: choice.name, sound: sound) {
            app.downloadPlan(choice.selection, of: show, at: quality, sound: sound, scope: $0)
        }
    }
}

/// The sizes to download several titles at.
struct DownloadBatchSizes: View {
    /// The titles' sound languages, when they have several.
    let languages: [String]
    let start: (DownloadQuality, DownloadSound) -> Void

    var body: some View {
        ForEach(offeredSizes) { quality in
            DownloadSizeItem(title: Self.name(quality), quality: quality, languages: languages) { start(quality, $0) }
        }
    }

    /// "1080p, 6 Mbps".
    private static func name(_ quality: DownloadQuality) -> String {
        quality == .original || quality == .audio ? quality.name : "\(quality.rawValue), \(quality.level.label)"
    }
}

/// Cancelling what is still on its way of several titles, and removing what
/// is there.
struct DownloadBatchRemoval: View {
    @Environment(AppModel.self) private var app
    let state: EpisodeDownloadState
    /// The playlist they are of, no longer kept once they are removed.
    var playlist: PlaylistID?

    var body: some View {
        let downloads = app.downloads
        if !state.unfinishedIDs.isEmpty {
            Button("Cancel Downloads", systemImage: "xmark") { downloads.remove(state.unfinishedIDs) }
        }
        if !state.downloadIDs.isEmpty {
            Button("Remove Downloads", systemImage: "trash", role: .destructive) {
                if let playlist { downloads.remove(state.downloadIDs, of: playlist) } else { downloads.remove(state.downloadIDs) }
            }
        }
    }
}

extension View {
    /// Asks before queueing the downloads of a season, a show, a
    /// collection or a playlist: how many titles, about how much, and whether that is more than the space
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
            if asked.offers.isEmpty, asked.keep == nil {
                Button("OK") {}
            } else {
                // A playlist with nothing missing can be kept all the same.
                if asked.missing.isEmpty, asked.keep != nil {
                    Button("Keep Downloaded") { start(asked.missing, of: asked) }
                }
                ForEach(asked.offers.indices, id: \.self) { index in
                    let batch = asked.offers[index]
                    Button(buttonTitle(batch, of: asked)) { start(batch, of: asked) }
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: { asked in
            Text(message(asked))
        }
    }

    private func start(_ batch: any DownloadBatch, of asked: EpisodeDownloadRequest) {
        if let keep = asked.keep {
            app.keepDownloaded(keep.playlist, at: keep.adds, also: keep.also, sound: asked.sound, scope: batch.scope)
        } else {
            app.downloads.queue(batch)
        }
    }

    /// "Download 3 Episodes"; with both to choose from, "Download 3 Missing
    /// Episodes" and "Download All 10 at 1080p".
    private func buttonTitle(_ batch: any DownloadBatch, of asked: EpisodeDownloadRequest) -> String {
        let titles = asked.noun.counted(batch.titleCount).capitalized
        guard asked.everyTitle != nil else { return "Download \(titles)" }
        if asked.isPair {
            return batch.scope == .everyTitle && !asked.missing.isEmpty ? "Download All at Both Sizes"
                : batch.scope == .everyTitle ? "Download \(titles)" : "Download What Is Missing"
        }
        if batch.scope == .everyTitle {
            return asked.missing.isEmpty ? "Download \(titles) at \(batch.quality.name)" : "Download All \(batch.count) at \(batch.quality.name)"
        }
        return "Download \(batch.count) Missing \((batch.count == 1 ? asked.noun.rawValue : asked.noun.rawValue + "s").capitalized)"
    }

    private func title(_ asked: EpisodeDownloadRequest) -> String {
        if asked.offers.isEmpty { return asked.keep == nil ? "Nothing to Download" : "Keep \(asked.name) Downloaded?" }
        return "Download \(asked.name)?"
    }

    private func message(_ asked: EpisodeDownloadRequest) -> String {
        let quality = asked.missing.quality
        var later = "What is added to the playlist later downloads at \(DownloadState.names(asked.keep?.sizes ?? [])) too, on this device."
        if let drops = asked.keep?.drops, !drops.isEmpty {
            later = "This takes the place of \(DownloadState.names(drops)). What is downloaded stays.\n" + later
        }
        guard let first = asked.offers.first else {
            if asked.keep != nil { return "Every title is already downloaded or on its way.\n\(later)" }
            return asked.missing.alreadyThere > 0
                ? "Every \(asked.noun.rawValue) is already downloaded or on its way."
                : "There are no \(asked.noun.rawValue)s to download."
        }
        var lines: [String] = []
        if asked.isPair {
            if asked.everyTitle == nil || !asked.missing.isEmpty { lines += perSize(asked.missing, of: asked) }
            if let every = asked.everyTitle {
                if !asked.missing.isEmpty { lines.append("All at both sizes, those here at another included:") }
                lines += perSize(every, of: asked)
            }
        } else if let every = asked.everyTitle {
            // How many of them are here in another version.
            let another = every.count - asked.missing.count
            if !asked.missing.isEmpty {
                lines.append("Missing: \(size(asked.missing, of: asked)).")
                lines.append("All at \(quality.name): \(size(every, of: asked)).")
            } else {
                lines.append("\(size(every, of: asked).prefix(1).uppercased() + size(every, of: asked).dropFirst()) at \(quality.name).")
            }
            lines.append(another == 1
                ? "1 is already here in another version, which stays."
                : "\(another) are already here in another version, which stays.")
        } else {
            lines.append("\(size(first, of: asked, at: quality.name)).")
        }
        if case let .language(tag) = asked.sound, asked.keep?.adds != [.original], quality != .original {
            lines.append("Sound in \(TrackLanguage.name(of: tag)) where \(asked.noun.one) has it.")
        }
        // Those that need nothing whatever is chosen.
        let there = (asked.everyTitle ?? asked.missing).alreadyThere
        if there > 0 {
            lines.append(there == 1
                ? "1 other is already downloaded or on its way."
                : "\(there) others are already downloaded or on their way.")
        }
        let waiting = (asked.everyTitle ?? asked.missing).waitingCount
        if waiting > 0 {
            lines.append(waiting == 1
                ? "1 has no server online now and will wait for one."
                : "\(waiting) have no server online now and will wait for one.")
        }
        if let available = app.downloads.availableBytes {
            let free = "the \(available.formatted(.byteCount(style: .file))) free on this device"
            if first.exceeds(available: available) {
                lines.append("That is more than \(free).")
            } else if let every = asked.everyTitle, every.exceeds(available: available) {
                lines.append("All of them are more than \(free).")
            }
        }
        if asked.keep != nil { lines.append(later) }
        return lines.joined(separator: "\n")
    }

    /// "Audio Only: 3 titles, about 90 MB.", the same for the other size,
    /// and the two together.
    private func perSize(_ batch: any DownloadBatch, of asked: EpisodeDownloadRequest) -> [String] {
        guard let parts = (batch as? PlaylistSizesBatch)?.parts else { return [] }
        var lines = parts.map { "\($0.quality.name): \($0.isEmpty ? "nothing to download" : size($0, of: asked))." }
        if batch.estimatedBytes > 0, parts.allSatisfy({ !$0.isEmpty }) {
            lines.append("Together about \(batch.estimatedBytes.formatted(.byteCount(style: .file))).")
        }
        return lines
    }

    /// "3 episodes at 1080p, about 1.2 GB".
    private func size(_ batch: any DownloadBatch, of asked: EpisodeDownloadRequest, at quality: String? = nil) -> String {
        let titles = asked.noun.counted(batch.count) + (quality.map { " at \($0)" } ?? "")
        guard batch.estimatedBytes > 0 else { return titles }
        let bytes = "\(titles), about \(batch.estimatedBytes.formatted(.byteCount(style: .file)))"
        return batch.unknownSizes > 0 ? "\(bytes), and \(batch.unknownSizes) of unknown size" : bytes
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
        download.effectiveQuality.name
    }

    /// "Spanish sound": the sound a converted download kept, when its file
    /// had sound in more than one language.
    static func sound(_ download: Download) -> String? {
        guard download.effectiveQuality != .original, let code = download.soundLanguage,
              let tag = TrackLanguage.tag(code)
        else { return nil }
        return "\(TrackLanguage.name(of: tag)) sound"
    }

    /// "480p", or "480p, Spanish sound": what tells a version from the
    /// title's others.
    static func versionName(_ download: Download) -> String {
        [quality(download), sound(download)].compactMap(\.self).joined(separator: ", ")
    }

    /// "480p, Spanish sound, 312 MB", or how far it has come.
    static func versionLine(_ download: Download) -> String {
        "\(versionName(download)): \(text(download))"
    }

    /// What a title's row says of its versions: "Downloaded",
    /// "Downloaded, 2 versions", or how far the first has come.
    static func text(ofVersions versions: [Download]) -> String? {
        switch versions.count(where: \.isDone) {
        case 0: versions.first.map(text)
        case 1: "Downloaded"
        case let count: "Downloaded, \(count) versions"
        }
    }

    /// "Audio Only and 480p".
    static func names(_ sizes: [DownloadQuality]) -> String {
        sizes.map(\.name).joined(separator: " and ")
    }

    /// A batch menu's heading, with what is here already: "Download Season 1
    /// (here: 3 at 1080p, 2 at 480p)".
    static func heading(_ title: String, _ state: EpisodeDownloadState) -> String {
        guard !state.versions.isEmpty else { return title }
        let here = state.versions.map { "\($0.titles) at \($0.quality.name)" }.joined(separator: ", ")
        return "\(title) (here: \(here))"
    }
}
