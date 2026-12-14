// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Downloads
import Merging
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

    @MainActor func start(at quality: DownloadQuality, in downloads: DownloadsModel) {
        switch self {
        case let .film(entry): downloads.download(entry, at: quality)
        case let .episode(episode, show): downloads.download(episode, of: show, at: quality)
        }
    }

    /// The nearest file's picture, size and length, for the sizes offered.
    private var nearest: (video: VideoInfo?, bytes: Int64?, runtime: TimeInterval?) {
        switch self {
        case let .film(entry):
            let copy = entry.nearestCopy ?? entry.movie.copies.first
            return (copy?.sources.first?.video, copy?.sources.first?.sizeInBytes, copy?.runtime ?? entry.movie.runtime)
        case let .episode(episode, _):
            let copy = episode.nearestCopy ?? episode.episode.copies.first
            return (copy?.sources.first?.video, copy?.sources.first?.sizeInBytes, copy?.runtime ?? episode.episode.runtime)
        }
    }

    /// "720p, 3 Mbps, up to 1.2 GB": what a size gives for this title.
    func label(for quality: DownloadQuality) -> String {
        let nearest = nearest
        let name = quality == .original ? "Original" : quality.rawValue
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
        if resolved != .original { parts.append(resolved.level.label) }
        if let bytes { parts.append((resolved == .original ? "" : "up to ") + bytes.formatted(.byteCount(style: .file))) }
        return parts.joined(separator: ", ")
    }
}

/// The sizes to download at, 1080p first as the usual one.
private let offeredSizes: [DownloadQuality] = [.p1080, .p720, .p480, .original]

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
            Menu("Download", systemImage: "arrow.down.circle") {
                ForEach(offeredSizes) { quality in
                    Button(target.label(for: quality)) { target.start(at: quality, in: downloads) }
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

    static func quality(_ download: Download) -> String {
        let quality = download.resolvedQuality ?? download.quality
        return quality == .original ? "Original" : quality.rawValue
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
        let active = downloads.all.filter { !$0.isDone }
        let done = downloads.all.filter(\.isDone).reversed()
        List {
            Section {
                LabeledContent("On this device", value: downloads.bytesUsed.formatted(.byteCount(style: .file)))
            } footer: {
                Text("Downloads stay on this device only. They are not backed up or synced, and they play with no server online.")
            }
            if !active.isEmpty {
                Section("Downloading") {
                    ForEach(active) { DownloadRow(download: $0) }
                }
            }
            if !done.isEmpty {
                Section("Downloaded") {
                    ForEach(Array(done)) { DownloadRow(download: $0) }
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
}

/// One download in the list.
private struct DownloadRow: View {
    @Environment(AppModel.self) private var app
    let download: Download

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
                        Text(download.title)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        Text([download.detail, DownloadState.quality(download)].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !download.isDone {
                            ProgressView(value: download.progress ?? 0)
                        }
                        Text(DownloadState.text(download))
                            .font(.caption)
                            .foregroundStyle(stateColor)
                            .monospacedDigit()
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
