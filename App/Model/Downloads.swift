// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if !os(tvOS)
import Downloads
import Foundation
import HealthChecks
import Merging
import Observation
import Remotes

/// Films and episodes downloaded to this device, for the screens.
///
/// The work is the core's (`DownloadManager`, `DownloadStore`); this keeps
/// the list for the screens and tells the library which titles are
/// downloaded, so they stay playable with every server offline. Not on
/// the Apple TV, which may only keep files in its caches.
@MainActor @Observable
final class DownloadsModel {
    /// The background session's identifier, which the system hands back
    /// when it wakes the app for it.
    nonisolated static let sessionIdentifier = "com.penard.potluckplayer.downloads"

    @ObservationIgnored let manager: DownloadManager
    @ObservationIgnored private let library: MergedLibrary
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    /// The one the app made, for the system's call when it wakes the app
    /// for the background session.
    private static weak var current: DownloadsModel?
    private static var pendingCompletion: (@Sendable () -> Void)?

    /// The system woke the app because downloads ended in the background:
    /// `handler` is called once the session has said everything.
    static func handleBackgroundEvents(_ handler: @escaping @Sendable () -> Void) {
        if let current {
            current.manager.setBackgroundCompletionHandler(handler)
        } else {
            pendingCompletion = handler
        }
    }

    /// Every download, oldest first.
    private(set) var all: [Download] = []
    /// The bytes downloads take on the device.
    private(set) var bytesUsed: Int64 = 0

    init(dataDirectory: URL, library: MergedLibrary, store: RemoteStore, health: HealthMonitor) {
        self.library = library
        #if os(iOS)
        // Carries on while the app is in the background or suspended, and
        // the system wakes the app when it ends.
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        #else
        // A Mac app keeps running in the background, so an ordinary session
        // does. (The system's background downloader also refuses an app
        // that is not sandboxed, as a debug build is.) A download stopped
        // by quitting starts again at the next launch.
        let configuration = URLSessionConfiguration.default
        #endif
        // Nothing of a download is kept in a shared cache.
        configuration.urlCache = nil
        manager = DownloadManager(
            store: DownloadStore(dataDirectory: dataDirectory),
            sources: LibrarySources(library: library, store: store, health: health),
            configuration: configuration,
            log: { Log.app($0) }
        )
        Self.current = self
        if let handler = Self.pendingCompletion {
            manager.setBackgroundCompletionHandler(handler)
            Self.pendingCompletion = nil
        }
    }

    func start() {
        guard tasks.isEmpty else { return }
        tasks = [
            Task { [self] in
                for await downloads in await manager.store.updates() {
                    let finishedChanged = Set(downloads.filter(\.isDone).map(\.id)) != Set(all.filter(\.isDone).map(\.id))
                    all = downloads
                    if finishedChanged || bytesUsed == 0 { await refreshSpace() }
                    await library.setDownloaded(Set(downloads.filter(\.isDone).map(\.item.historyID)))
                }
            },
            Task { [self] in
                await manager.start()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    if all.contains(where: { $0.state == .downloading }) { await refreshSpace() }
                }
            },
        ]
    }

    private func refreshSpace() async {
        bytesUsed = await manager.store.bytesUsed
    }

    // MARK: Looking up

    func download(for ids: [MovieID]) -> Download? {
        all.first { ids.contains($0.item.historyID) }
    }

    func download(for entry: LibraryEntry) -> Download? {
        download(for: entry.movie.allIDs)
    }

    func download(for episode: EpisodeEntry) -> Download? {
        download(for: episode.episode.allIDs)
    }

    /// The downloads of a show's episodes.
    func downloads(of show: ShowEntry) -> [Download] {
        let ids = Set(show.episodes.flatMap(\.episode.allIDs))
        return all.filter { ids.contains($0.item.historyID) }
    }

    /// The finished file of a film or an episode on this device.
    func file(for ids: [MovieID]) -> URL? {
        guard let download = all.first(where: { $0.isDone && ids.contains($0.item.historyID) }) else { return nil }
        let url = manager.store.fileURL(of: download)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var isEmpty: Bool { all.isEmpty }

    // MARK: Changing

    func download(_ entry: LibraryEntry, at quality: DownloadQuality = .standard) {
        let item = DownloadItem.film(entry.id)
        Log.app("Download asked for \(Log.labels.film(entry.id)) at \(quality.rawValue)")
        Task {
            await manager.download(item, title: entry.movie.title, quality: quality, runtime: entry.movie.runtime)
        }
    }

    func download(_ episode: EpisodeEntry, of show: ShowEntry, at quality: DownloadQuality = .standard) {
        let item = DownloadItem.episode(episode.id, show: show.id)
        Log.app("Download asked for \(Log.labels.episode(episode.episode.number, of: show.id)) at \(quality.rawValue)")
        Task {
            await manager.download(
                item, title: show.show.title, detail: episode.episode.label, quality: quality,
                runtime: episode.nearestCopy?.runtime ?? episode.episode.runtime
            )
        }
    }

    func pause(_ download: Download) {
        Task { await manager.pause(download.id) }
    }

    func resume(_ download: Download) {
        Task { await manager.resume(download.id) }
    }

    func remove(_ download: Download) {
        Task { await manager.remove(download.id) }
    }

    func removeAll() {
        Task {
            await manager.removeAll()
            await refreshSpace()
        }
    }
}
#endif
