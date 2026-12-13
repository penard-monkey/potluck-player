// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes
import Synchronization

/// Fetches downloads in a `URLSession`, one at a time, from the nearest
/// copy, and keeps `DownloadStore` up to date.
///
/// On the iPhone and iPad the session is a background one, so a download
/// carries on while the app is suspended and the system wakes the app when
/// it ends; the Mac's app keeps running, with an ordinary session. When a copy fails the download carries on from another copy, or
/// from the same server at another address; an original carries on from
/// where it stopped when it can. With no server online it waits and starts
/// again by itself once one is.
///
/// Nothing it logs names a title, a file or an address: a download is
/// named by the start of its own ID.
public final class DownloadManager: NSObject, @unchecked Sendable {
    public let store: DownloadStore
    private let runner: Runner
    private var session: URLSession!
    /// Files the session finished, moved aside until the runner takes them.
    private let finished = Mutex<[Int: URL]>([:])
    private let backgroundCompletion = Mutex<(@Sendable () -> Void)?>(nil)

    /// `configuration` is a background configuration in the app; tests use
    /// an ordinary one. `retryDelay` is how long a failed attempt waits
    /// before the next; `recheckInterval` how often waiting downloads look
    /// for a server when nothing says one is back.
    public init(
        store: DownloadStore,
        sources: any DownloadSources,
        configuration: URLSessionConfiguration,
        retryDelay: Duration = .seconds(3),
        recheckInterval: Duration = .seconds(60),
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.store = store
        self.runner = Runner(store: store, sources: sources, retryDelay: retryDelay, recheckInterval: recheckInterval, log: log)
        super.init()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        runner.session = session
    }

    /// Picks up downloads the session kept going while the app was not
    /// running, and starts what is queued. Call it once at launch.
    public func start() async {
        let tasks = await session.allTasks.compactMap { $0 as? URLSessionDownloadTask }
        await runner.start(adopting: tasks)
    }

    /// Adds a download and starts it when its turn comes. An item already
    /// downloaded or on its way is returned as it is.
    @discardableResult
    public func download(_ item: DownloadItem, title: String, detail: String? = nil, quality: DownloadQuality, runtime: TimeInterval? = nil) async -> Download {
        let added = await store.add(Download(item: item, title: title, detail: detail, quality: quality, runtime: runtime))
        await runner.pump()
        return added
    }

    public func pause(_ id: UUID) async { await runner.pause(id) }

    /// Resumes a paused download, or tries a failed one again.
    public func resume(_ id: UUID) async { await runner.resume(id) }

    /// Stops a download and removes it and its file.
    public func remove(_ id: UUID) async { await runner.remove(id) }

    public func removeAll() async { await runner.removeAll() }

    /// What a change in a server's state does, for tests.
    func runnerWake() async { await runner.wake() }

    /// The system's handler for when a background session's events have
    /// all been delivered. iOS only.
    public func setBackgroundCompletionHandler(_ handler: @escaping @Sendable () -> Void) {
        backgroundCompletion.withLock { $0 = handler }
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file must be moved before this returns, or it is deleted.
        let aside = store.folder.appending(path: "\(downloadTask.taskDescription ?? UUID().uuidString).finished")
        try? FileManager.default.removeItem(at: aside)
        if (try? FileManager.default.moveItem(at: location, to: aside)) != nil {
            finished.withLock { $0[downloadTask.taskIdentifier] = aside }
        }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        let runner = runner
        Task { await runner.progressed(id, written: totalBytesWritten, expected: expected) }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
        let file = finished.withLock { $0.removeValue(forKey: task.taskIdentifier) }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let outcome: Runner.Outcome
        if let error {
            let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            outcome = .failed(error as NSError, resumeData: resumeData)
        } else if let file, let status, (200 ..< 300).contains(status) {
            outcome = .finished(file)
        } else {
            if let file { try? FileManager.default.removeItem(at: file) }
            outcome = .refused(status ?? 0)
        }
        let runner = runner
        Task { await runner.ended(id, task: task.taskIdentifier, outcome) }
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        let handler = backgroundCompletion.withLock { handler in
            defer { handler = nil }
            return handler
        }
        if let handler { DispatchQueue.main.async { handler() } }
    }
}

// MARK: - The work

extension DownloadManager {
    /// Decides what runs, from which copy, and what happens when it ends.
    actor Runner {
        enum Outcome: Sendable {
            case finished(URL)
            /// The server answered with an error status.
            case refused(Int)
            case failed(NSError, resumeData: Data?)
        }

        private struct Attempt {
            let task: URLSessionDownloadTask
            let address: String?
            var isPausing = false
            var isRemoving = false
        }

        private let store: DownloadStore
        private let sources: any DownloadSources
        private let retryDelay: Duration
        private let recheckInterval: Duration
        private let log: @Sendable (String) -> Void
        nonisolated(unsafe) var session: URLSession!

        /// One at a time: a server is often a laptop, and one download at
        /// full speed finishes the first title soonest.
        private let maxRunning = 1
        private var running: [UUID: Attempt] = [:]
        /// Copies whose server refused a download, per download.
        private var refused: [UUID: Set<CopyID>] = [:]
        /// Failed attempts in a row, per download.
        private var failures: [UUID: Int] = [:]
        private var listener: Task<Void, Never>?
        /// Downloads being started: between being picked and having a task.
        /// They count as running, so two pumps never start the same one.
        private var starting: Set<UUID> = []
        /// Goes up each time a server may be back, so a download that found
        /// none while it changed looks again instead of waiting.
        private var wakeCount = 0
        /// Downloads waiting a moment after a failed attempt.
        private var coolingDown: Set<UUID> = []

        init(
            store: DownloadStore, sources: any DownloadSources, retryDelay: Duration, recheckInterval: Duration,
            log: @escaping @Sendable (String) -> Void
        ) {
            self.store = store
            self.sources = sources
            self.retryDelay = retryDelay
            self.recheckInterval = recheckInterval
            self.log = log
        }

        func start(adopting tasks: [URLSessionDownloadTask]) async {
            let downloads = await store.all
            for task in tasks {
                guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)),
                      let download = downloads.first(where: { $0.id == id }), download.state == .downloading
                else {
                    task.cancel()
                    continue
                }
                running[id] = Attempt(task: task, address: nil)
            }
            // Downloads that were running when the app stopped, with no task
            // left, start again.
            for download in downloads where download.state == .downloading && running[download.id] == nil {
                await store.update(download.id) { $0.state = .queued }
            }
            await listen()
            await pump()
        }

        /// Starts waiting downloads again whenever a server may be back, and
        /// every `recheckInterval` in case nothing says so. The stream is
        /// subscribed to before this returns, so no change is missed.
        private func listen() async {
            guard listener == nil else { return }
            listener = Task {}
            let changes = await sources.changes()
            let interval = recheckInterval
            listener = Task { [weak self] in
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        for await _ in changes { await self?.wake() }
                    }
                    group.addTask {
                        while !Task.isCancelled {
                            try? await Task.sleep(for: interval)
                            await self?.wake()
                        }
                    }
                }
            }
        }

        func wake() async {
            wakeCount += 1
            for download in await store.all where download.state == .waiting {
                await store.update(download.id) { $0.state = .queued }
            }
            await pump()
        }

        /// Starts queued downloads while there is room.
        func pump() async {
            await listen()
            while running.count + starting.count < maxRunning {
                let all = await store.all
                guard running.count + starting.count < maxRunning,
                      let next = all.first(where: {
                          $0.state == .queued && running[$0.id] == nil && !starting.contains($0.id) && !coolingDown.contains($0.id)
                      })
                else { return }
                // Taken before the next suspension, so no other pump takes it.
                starting.insert(next.id)
                await begin(next)
                starting.remove(next.id)
            }
        }

        private func begin(_ download: Download) async {
            let id = download.id
            let excluded = refused[id] ?? []
            let wakesBefore = wakeCount
            let all = await sources.copies(of: download.item)
            var copies = all.filter { !excluded.contains($0.id) }
            if copies.isEmpty {
                if !all.isEmpty {
                    await store.update(id) { $0.state = .failed("No server would send this.") }
                    log("Download \(Self.label(id)) failed: every server refused it")
                } else if wakeCount != wakesBefore {
                    // A server may have come back while the copies were
                    // looked for: look again rather than wait.
                    return
                } else {
                    await store.update(id) { download in
                        if download.state == .queued { download.state = .waiting }
                    }
                    log("Download \(Self.label(id)) waiting: no server holding it is online")
                }
                return
            }
            // Carry on from the copy it was coming from, while it is online.
            if let index = copies.firstIndex(where: { $0.id == download.copyID }), index > 0 {
                copies.insert(copies.remove(at: index), at: 0)
            }
            let copy = copies[0]
            guard let connection = try? await sources.connection(for: copy.id.remoteID),
                  let request = copy.request(at: download.quality, from: connection)
            else {
                await store.update(id) { $0.state = .waiting }
                log("Download \(Self.label(id)) waiting: no connection to its server")
                return
            }
            let quality = download.quality.resolved(for: copy.video)
            let address = connection.address.description
            let resumeFile = await store.resumeDataURL(of: id)
            let resumeData = try? Data(contentsOf: resumeFile)
            try? FileManager.default.removeItem(at: resumeFile)
            let resumes = quality == .original && download.copyID == copy.id && download.resumeAddress == address && resumeData != nil

            let task = resumes ? session.downloadTask(withResumeData: resumeData!) : session.downloadTask(with: request.url)
            task.taskDescription = id.uuidString
            running[id] = Attempt(task: task, address: address)
            await store.update(id) { download in
                download.state = .downloading
                download.copyID = copy.id
                download.mediaSourceID = copy.mediaSourceID
                download.resolvedQuality = quality
                download.fileExtension = request.fileExtension
                download.resumeAddress = nil
                if download.runtime == nil { download.runtime = copy.runtime }
                if !resumes {
                    download.bytesWritten = 0
                    download.expectedBytes = request.estimate ?? copy.sizeInBytes
                    download.isEstimate = request.estimate != nil
                }
            }
            log("Download \(Self.label(id)) started at \(quality.rawValue)\(resumes ? ", carrying on" : ""), network \(connection.address.network)")
            task.resume()
        }

        func progressed(_ id: UUID, written: Int64, expected: Int64?) async {
            guard running[id] != nil else { return }
            await store.update(id, save: false) { $0.progressed(written: written, expected: expected) }
        }

        func ended(_ id: UUID, task identifier: Int, _ outcome: Outcome) async {
            guard let attempt = running[id], attempt.task.taskIdentifier == identifier || attempt.address == nil else {
                if case let .finished(file) = outcome { try? FileManager.default.removeItem(at: file) }
                return
            }
            running[id] = nil
            defer { Task { await self.pump() } }

            if attempt.isRemoving {
                if case let .finished(file) = outcome { try? FileManager.default.removeItem(at: file) }
                return
            }
            if attempt.isPausing {
                if case let .failed(_, data?) = outcome { await keep(data, for: id, address: attempt.address) }
                // It finished before the pause took: it is done.
                if case let .finished(file) = outcome { await finish(id, file: file) }
                return
            }

            switch outcome {
            case let .finished(file):
                await finish(id, file: file)
            case let .refused(status):
                // That copy will not come; try the others.
                if let copy = await store.download(id)?.copyID { refused[id, default: []].insert(copy) }
                log("Download \(Self.label(id)) refused by its server (HTTP \(status)); trying another copy")
                await store.update(id) { Self.requeue(&$0) }
            case let .failed(error, resumeData):
                if Self.isOutOfSpace(error) {
                    await store.update(id) { $0.state = .failed("There is not enough space on this device.") }
                    log("Download \(Self.label(id)) failed: no space left")
                    return
                }
                if error.domain == NSURLErrorDomain, error.code == NSURLErrorCannotCreateFile || error.code == NSURLErrorCannotWriteToFile {
                    await store.update(id) { $0.state = .failed("The file could not be kept on this device.") }
                    log("Download \(Self.label(id)) failed: the file could not be written (\(error.code))")
                    return
                }
                if let resumeData { await keep(resumeData, for: id, address: attempt.address) }
                let count = (failures[id] ?? 0) + 1
                failures[id] = count
                log("Download \(Self.label(id)) stopped (\(error.domain) \(error.code)), attempt \(count)")
                // Give the server a moment; the next attempt checks the
                // servers again and may go to another copy or address.
                if count >= 5 {
                    failures[id] = 0
                    await store.update(id) { download in
                        if download.state == .downloading { download.state = .waiting }
                    }
                    return
                }
                await store.update(id) { Self.requeue(&$0) }
                coolingDown.insert(id)
                try? await Task.sleep(for: retryDelay * count)
                coolingDown.remove(id)
            }
        }

        /// Back in the queue after a failed attempt, unless the person
        /// paused it meanwhile.
        private static func requeue(_ download: inout Download) {
            if download.state == .downloading { download.state = .queued }
        }

        private func keep(_ data: Data, for id: UUID, address: String?) async {
            try? data.write(to: store.resumeDataURL(of: id), options: .atomic)
            await store.update(id) { $0.resumeAddress = address }
        }

        private func finish(_ id: UUID, file: URL) async {
            guard let download = await store.download(id) else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            let destination = store.fileURL(of: download)
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: file, to: destination)
            } catch {
                await store.update(id) { $0.state = .failed("The file could not be kept on this device.") }
                return
            }
            let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            await store.update(id) { download in
                if let size { download.bytesWritten = size }
                // Done whatever it was set to while the file came in (a pause
                // that came too late).
                download.state = .downloading
                download.finished()
            }
            refused[id] = nil
            failures[id] = nil
            log("Download \(Self.label(id)) done")
        }

        func pause(_ id: UUID) async {
            // Marked before the first suspension, so an end arriving in the
            // meantime is taken as the pause and not as a failure to retry.
            if var attempt = running[id] {
                attempt.isPausing = true
                running[id] = attempt
            }
            await store.update(id) { $0.pause() }
            guard let attempt = running[id], attempt.isPausing else { return }
            let file = store.resumeDataURL(of: id)
            let address = attempt.address
            attempt.task.cancel { data in
                if let data { try? data.write(to: file, options: .atomic) }
            }
            await store.update(id) { $0.resumeAddress = address }
            log("Download \(Self.label(id)) paused")
        }

        func resume(_ id: UUID) async {
            refused[id] = nil
            failures[id] = nil
            await store.update(id) { $0.resume() }
            await pump()
        }

        func remove(_ id: UUID) async {
            if var attempt = running[id] {
                attempt.isRemoving = true
                running[id] = attempt
                attempt.task.cancel()
            }
            await store.remove(id)
            log("Download \(Self.label(id)) removed")
            await pump()
        }

        func removeAll() async {
            for (id, var attempt) in running {
                attempt.isRemoving = true
                running[id] = attempt
                attempt.task.cancel()
            }
            await store.removeAll()
            log("Every download removed")
        }

        static func label(_ id: UUID) -> String {
            String(id.uuidString.prefix(8)).lowercased()
        }

        private static func isOutOfSpace(_ error: NSError) -> Bool {
            if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError { return true }
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
                return (underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOSPC)) || isOutOfSpace(underlying)
            }
            return error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC)
        }
    }
}
