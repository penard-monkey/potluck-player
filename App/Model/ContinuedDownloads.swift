// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if os(iOS)
import BackgroundTasks
import Downloads
import Foundation

/// iOS 26's continued processing for downloads: when the person starts a
/// download, a season or Resume All, the app asks to keep running in the
/// background, and the system shows the downloads' progress and a way to
/// stop them. The background session keeps fetching without it; with it
/// the app can also start the next segment, join the file and move on to
/// the next download without waiting for the system to wake it.
///
/// The system ends a task whose progress stops moving, so it is ended here
/// first when nothing is coming in (every server offline, all paused), and
/// once nothing is left to download. Stopping it from the system's progress
/// (or the system ending it) pauses the downloads it covers.
///
/// The identifier is `<prefix>.<random>`, matching the wildcard in
/// `BGTaskSchedulerPermittedIdentifiers` (project.yml); each request
/// registers its own, since one identifier may be registered only once.
@available(iOS 26.0, *)
@MainActor
final class ContinuedDownloads {
    static let prefix = "com.penard.potluckplayer.downloads.continued"
    /// Nothing downloading for this long ends the task before the system
    /// takes it for stalled.
    private static let quietLimit: TimeInterval = 30
    private static let unitsPerDownload: Int64 = 1000

    private let pause: @MainActor (Set<UUID>) -> Void
    private var task: BGContinuedProcessingTask?
    private var isSubmitted = false
    /// The downloads the task reports on: those on their way when it was
    /// asked for, and any added while it runs.
    private var covered: Set<UUID> = []
    private var quietSince: Date?

    /// `pause` pauses downloads, when the task is stopped.
    init(pause: @escaping @MainActor (Set<UUID>) -> Void) {
        self.pause = pause
    }

    /// Asks to carry on in the background with `downloads`, the list as it
    /// now is: what is queued or downloading in it is covered. A task
    /// already running covers them too.
    func request(_ downloads: [Download]) {
        covered.formUnion(downloads.filter { $0.state == .queued || $0.state == .downloading }.map(\.id))
        guard task == nil, !isSubmitted, !covered.isEmpty else { return }
        let identifier = "\(Self.prefix).\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.run(task)
            }
        }
        guard registered else {
            Log.app("Continued downloads: the identifier is not permitted")
            return
        }
        let (title, subtitle) = Self.titles(downloads.filter { covered.contains($0.id) })
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        // Now or not at all: the background session carries on regardless.
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            isSubmitted = true
            Log.app("Continued downloads asked for")
        } catch {
            let error = error as NSError
            Log.app("Continued downloads not started (\(error.domain) \(error.code))")
        }
    }

    private func run(_ task: BGContinuedProcessingTask) {
        self.task = task
        isSubmitted = false
        quietSince = nil
        task.expirationHandler = { [weak self] in
            DispatchQueue.main.async { self?.expired() }
        }
        task.progress.totalUnitCount = Int64(max(covered.count, 1)) * Self.unitsPerDownload
        Log.app("Continued downloads running")
    }

    /// Stopped by the person from the system's progress, or by the system:
    /// what it covered is paused, keeping what each has.
    private func expired() {
        guard let task else { return }
        Log.app("Continued downloads stopped by the system; pausing \(covered.count) downloads")
        pause(covered)
        end(task, success: false)
    }

    /// Feeds the system's progress from the list, each time it changes and
    /// each second.
    func update(_ downloads: [Download]) {
        guard let task else { return }
        covered.formUnion(downloads.filter { $0.state == .queued || $0.state == .downloading }.map(\.id))
        let tracked = downloads.filter { covered.contains($0.id) }
        let remaining = tracked.filter { $0.state == .queued || $0.state == .downloading }
        guard !remaining.isEmpty else {
            end(task, success: tracked.allSatisfy(\.isDone))
            return
        }
        if tracked.contains(where: { $0.state == .downloading }) {
            quietSince = nil
        } else if let since = quietSince {
            if Date.now.timeIntervalSince(since) > Self.quietLimit {
                end(task, success: false)
                return
            }
        } else {
            quietSince = .now
        }
        let units = Self.unitsPerDownload
        task.progress.totalUnitCount = Int64(tracked.count) * units
        task.progress.completedUnitCount = tracked.reduce(Int64(0)) { total, download in
            total + (download.isDone ? units : Int64(min(max(download.progress ?? 0, 0), 1) * Double(units)))
        }
        let (title, subtitle) = Self.titles(remaining)
        task.updateTitle(title, subtitle: subtitle)
    }

    private func end(_ task: BGContinuedProcessingTask, success: Bool) {
        task.setTaskCompleted(success: success)
        self.task = nil
        covered = []
        quietSince = nil
        Log.app("Continued downloads ended")
    }

    /// What the system's progress says: the download under way, and how
    /// many more follow. On screen only, never in the log.
    private static func titles(_ downloads: [Download]) -> (String, String) {
        let current = downloads.first { $0.state == .downloading } ?? downloads.first
        guard let current else { return (String(localized: "Downloading"), "") }
        let name = [current.title, current.detail].compactMap(\.self).joined(separator: ", ")
        let more = downloads.count - 1
        let subtitle = more > 0 ? String(localized: "\(name) and \(more) more") : name
        return (String(localized: "Downloading"), subtitle)
    }
}
#endif
