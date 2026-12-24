// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes
import Synchronization

/// Fetches downloads in a `URLSession`, one title at a time, from the
/// nearest copy, and keeps `DownloadStore` up to date.
///
/// The original is one file, fetched with ranges so that it carries on from
/// where it stopped when it can. A smaller size is the server's conversion
/// as HLS, fetched segment by segment (a few at a time), each kept on disk
/// as it arrives and retried on its own; once all are in they are joined
/// into one MP4. A dropped connection, a pause, the app being stopped or a
/// change of server costs at most the segments that were on their way.
///
/// On the iPhone and iPad the session is a background one, so transfers
/// carry on while the app is suspended and the system wakes the app when
/// they end; the Mac's app keeps running, with an ordinary session. In the
/// front a conversion's segments are asked for one at a time; once the app
/// is told it is leaving the front (`setQueuesAhead`), every remaining
/// segment is handed to the session at once, so the system fetches them
/// all without waking the app in between. Segments the system finished
/// while the app was not running are kept at the next launch.
///
/// A failed attempt is tried again after a pause that doubles each time, up
/// to `maxRetryDelay`, for as long as a server holding the title answers:
/// from the same copy, the same server at another address, or another copy.
/// Only when no server holding it is online does it wait, and it starts
/// again by itself once one is.
///
/// Nothing it logs names a title, a file or an address: a download is
/// named by the start of its own ID.
public final class DownloadManager: NSObject, @unchecked Sendable {
    /// Picks the index of the sound stream to keep from a copy's streams
    /// and the download's wish; nil for the server's own choice.
    public typealias SoundChooser = @Sendable (_ streams: [SourceStream], _ sound: DownloadSound) -> Int?

    public let store: DownloadStore
    private let runner: Runner
    private var session: URLSession!
    /// Files the session finished, moved aside until the runner takes them.
    private let finished = Mutex<[Int: URL]>([:])
    private let backgroundCompletion = Mutex<(@Sendable () -> Void)?>(nil)

    /// `configuration` is a background configuration in the app; tests use
    /// an ordinary one. `retryDelay` is the pause after a first failed
    /// attempt, doubled after each further one up to `maxRetryDelay`;
    /// `recheckInterval` is how often waiting downloads look for a server
    /// when nothing says one is back. `segmentWindow` is how many segments
    /// of a converted download are fetched at once in the front: the
    /// server is often a laptop, and Jellyfin starts converting again when
    /// a segment far ahead is asked for. `queueAheadLimit` is how many are
    /// handed to the session at most while queuing ahead (the app in the
    /// background). `subtitleRetryInterval` is how long a finished download
    /// whose subtitles could not be fetched waits before they are tried
    /// again. `clock` gives the time the speeds are measured by; tests set
    /// it instead of waiting. `chooseSound` picks the sound stream a
    /// converted download keeps from the copy's streams (the app's
    /// `TrackPreferences`); nil, or none chosen, leaves it to the server,
    /// which takes the file's default.
    public init(
        store: DownloadStore,
        sources: any DownloadSources,
        configuration: URLSessionConfiguration,
        retryDelay: Duration = .seconds(1),
        maxRetryDelay: Duration = .seconds(60),
        recheckInterval: Duration = .seconds(60),
        segmentWindow: Int = 1,
        queueAheadLimit: Int = 400,
        queuesAhead: Bool = false,
        subtitleRetryInterval: Duration = .seconds(600),
        clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        chooseSound: SoundChooser? = nil,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.store = store
        self.runner = Runner(
            store: store, sources: sources, retryDelay: retryDelay, maxRetryDelay: maxRetryDelay,
            recheckInterval: recheckInterval, segmentWindow: max(1, segmentWindow),
            queueAheadLimit: max(1, queueAheadLimit), queuesAhead: queuesAhead,
            subtitleRetryInterval: subtitleRetryInterval, clock: clock, chooseSound: chooseSound, log: log
        )
        super.init()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        runner.session = session
    }

    /// Picks up downloads the session kept going while the app was not
    /// running, and starts what is queued, converted downloads carrying on
    /// from the segments already on the device. Call it once at launch.
    public func start() async {
        let tasks = await session.allTasks.compactMap { $0 as? URLSessionDownloadTask }
        await start(adopting: tasks)
    }

    /// `start()` with the tasks a session kept from before, for tests.
    func start(adopting tasks: [URLSessionDownloadTask]) async {
        await runner.start(adopting: tasks)
    }

    /// What a segment's task finishing with `file` does, for tests of tasks
    /// kept from before a relaunch.
    func segmentFinished(_ task: URLSessionDownloadTask, file: URL) async {
        guard let label = TaskLabel(task.taskDescription), let index = label.segment else { return }
        await runner.segmentEnded(label.id, index: index, parts: label.parts, task: task.taskIdentifier, .finished(file))
    }

    /// Adds a download and starts it when its turn comes. A version already
    /// downloaded or on its way is returned as it is.
    @discardableResult
    public func download(
        _ item: DownloadItem, title: String, detail: String? = nil, quality: DownloadQuality, sound: DownloadSound? = nil,
        runtime: TimeInterval? = nil
    ) async -> Download {
        let added = await store.add(Download(item: item, title: title, detail: detail, quality: quality, sound: sound, runtime: runtime))
        await runner.pump()
        return added
    }

    /// Adds several downloads in order, as one request (a season, a whole
    /// show), and starts them in turn. Those whose item already has that
    /// version, or with the scope `.missing` any, give that one instead.
    @discardableResult
    public func download(_ downloads: [Download], scope: DownloadScope = .everyTitle) async -> [Download] {
        let added = await store.add(downloads, scope: scope)
        await runner.pump()
        return added
    }

    /// Whether every remaining segment of a converted download is handed
    /// to the session at once, rather than a few at a time. The app sets
    /// it when it leaves the front (on the iPhone and iPad, as soon as it
    /// is inactive: a transfer asked for in the background is left to the
    /// system's discretion) and clears it when it comes back. Segments
    /// already handed over stay with the session.
    public func setQueuesAhead(_ queuesAhead: Bool) async { await runner.setQueuesAhead(queuesAhead) }

    /// Pauses a download. The next in the queue takes its turn.
    public func pause(_ id: UUID) async { await runner.pause([id]) }

    /// Pauses several downloads at once (a season's), so that none of them
    /// starts as the one before it stops.
    public func pause(_ ids: Set<UUID>) async { await runner.pause(ids) }

    /// Resumes a paused download, or tries a failed one again.
    public func resume(_ id: UUID) async { await runner.resume(id) }

    /// Pauses every download that has not ended: queued, downloading or
    /// waiting. Each keeps what it has (resume data for an original, the
    /// segments on disk for a conversion), and none starts again, at a
    /// relaunch or a wake-up of the background session, until resumed.
    public func pauseAll() async { await runner.pauseAll() }

    /// Resumes every download the person paused, in the order they were
    /// added: the list's order is the queue's. Failed ones stay as they are.
    public func resumeAll() async { await runner.resumeAll() }

    /// Stops a download and removes it and its file.
    public func remove(_ id: UUID) async { await runner.remove(id) }

    /// Stops several downloads and removes them and their files.
    public func remove(_ ids: Set<UUID>) async { await runner.remove(ids) }

    public func removeAll() async { await runner.removeAll() }

    /// How fast each download under way is coming in now, by its ID: over
    /// the last few seconds, or stalled. Live only, never saved.
    public func speeds() async -> [UUID: DownloadSpeed] { await runner.speeds() }

    /// The meter of a download under way, for tests.
    func meter(of id: UUID) async -> TransferMeter? { await runner.running[id]?.meter }

    /// Drops every transfer under way as a broken connection would, to try
    /// how downloads carry on. Debug builds and tests only.
    public func simulateDroppedConnection() async { await runner.dropConnections() }

    /// What a change in a server's state does, for tests.
    func runnerWake() async { await runner.wake() }

    /// Waits until no subtitles are being fetched, for tests.
    func subtitlesSettled() async { await runner.subtitlesSettled() }

    /// Stops everything at once, as quitting the app does, leaving the
    /// list and the files as they are. For tests of a later launch.
    func shutDown() async {
        await runner.shutDown()
        session.invalidateAndCancel()
    }

    /// The system's handler for when a background session's events have
    /// all been delivered. iOS only.
    public func setBackgroundCompletionHandler(_ handler: @escaping @Sendable () -> Void) {
        backgroundCompletion.withLock { $0 = handler }
    }
}

/// What a task of the session fetches, from its description: a download's
/// file ("<id>") or one segment of it ("<id>#<index>#<parts>", `parts`
/// being the parts folder's `SegmentParts.generation`, so that a segment
/// finished after a relaunch goes only into the parts it was cut for).
/// Builds before 0.7.2 wrote segments as "<id>#<index>", with no parts.
struct TaskLabel: Equatable {
    let id: UUID
    let segment: Int?
    let parts: UUID?

    init(id: UUID, segment: Int? = nil, parts: UUID? = nil) {
        self.id = id
        self.segment = segment
        self.parts = parts
    }

    init?(_ description: String?) {
        guard let description else { return nil }
        let pieces = description.split(separator: "#", maxSplits: 2)
        guard let first = pieces.first, let id = UUID(uuidString: String(first)) else { return nil }
        self.id = id
        if pieces.count >= 2 {
            guard let index = Int(pieces[1]) else { return nil }
            segment = index
        } else {
            segment = nil
        }
        if pieces.count == 3 {
            guard let parts = UUID(uuidString: String(pieces[2])) else { return nil }
            self.parts = parts
        } else {
            parts = nil
        }
    }

    var description: String {
        guard let segment else { return id.uuidString }
        guard let parts else { return "\(id.uuidString)#\(segment)" }
        return "\(id.uuidString)#\(segment)#\(parts.uuidString)"
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file must be moved before this returns, or it is deleted.
        let aside = store.folder.appending(path: "\(UUID().uuidString).finished")
        if (try? FileManager.default.moveItem(at: location, to: aside)) != nil {
            FileProtection.apply(to: aside)
            finished.withLock { $0[downloadTask.taskIdentifier] = aside }
        }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let label = TaskLabel(downloadTask.taskDescription) else { return }
        let runner = runner
        let identifier = downloadTask.taskIdentifier
        if let index = label.segment {
            // Counted as they arrive, not once the segment is whole.
            Task { await runner.segmentProgressed(label.id, index: index, task: identifier, received: bytesWritten) }
        } else {
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
            Task { await runner.progressed(label.id, received: bytesWritten, written: totalBytesWritten, expected: expected) }
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let file = finished.withLock { $0.removeValue(forKey: task.taskIdentifier) }
        guard let label = TaskLabel(task.taskDescription) else {
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let outcome: Runner.Outcome
        if let error {
            if let file { try? FileManager.default.removeItem(at: file) }
            let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            outcome = .failed(error as NSError, resumeData: resumeData)
        } else if let file, let status, (200 ..< 300).contains(status) {
            outcome = .finished(file)
        } else {
            if let file { try? FileManager.default.removeItem(at: file) }
            outcome = .refused(status ?? 0)
        }
        let runner = runner
        Task {
            if let index = label.segment {
                await runner.segmentEnded(label.id, index: index, parts: label.parts, task: task.taskIdentifier, outcome)
            } else {
                await runner.ended(label.id, task: task.taskIdentifier, outcome)
            }
        }
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        let handler = backgroundCompletion.withLock { handler in
            defer { handler = nil }
            return handler
        }
        guard let handler else { return }
        // The next segments are asked for before the system is told the
        // app is done, so the session has them to fetch while it sleeps.
        let runner = runner
        Task {
            await runner.pump()
            DispatchQueue.main.async { handler() }
        }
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

        struct Attempt {
            enum Kind {
                /// The original, as one file.
                case file(URLSessionDownloadTask)
                /// A conversion, segment by segment.
                case segments(SegmentJob)
            }

            var kind: Kind
            let address: String?
            /// How fast it comes in, for the screens and the log.
            var meter: TransferMeter
            /// Where the log's last line about the speed left off.
            var logMark: (at: ContinuousClock.Instant, received: Int64)
            var isPausing = false
            var isRemoving = false

            init(kind: Kind, address: String?, at now: ContinuousClock.Instant) {
                self.kind = kind
                self.address = address
                meter = TransferMeter(startedAt: now)
                logMark = (now, 0)
            }

            var fileTask: URLSessionDownloadTask? {
                if case let .file(task) = kind { task } else { nil }
            }
        }

        let store: DownloadStore
        let sources: any DownloadSources
        let retryDelay: Duration
        let maxRetryDelay: Duration
        let recheckInterval: Duration
        let segmentWindow: Int
        let queueAheadLimit: Int
        /// Every remaining segment goes to the session at once.
        var queuesAhead: Bool
        let subtitleRetryInterval: Duration
        let clock: @Sendable () -> ContinuousClock.Instant
        let chooseSound: SoundChooser?
        let log: @Sendable (String) -> Void
        nonisolated(unsafe) var session: URLSession!

        /// One title at a time: a server is often a laptop, and one download
        /// at full speed finishes the first title soonest.
        let maxRunning = 1
        var running: [UUID: Attempt] = [:]
        /// Copies whose server refused a download, per download.
        var refused: [UUID: Set<CopyID>] = [:]
        /// Failed attempts in a row, per download.
        var failures: [UUID: Int] = [:]
        /// Error statuses in a row from one copy, per download.
        var refusals: [UUID: (copy: CopyID, count: Int)] = [:]
        /// Segments still with the session from before a relaunch, per
        /// download: the attempt that starts takes them over, when they
        /// belong to the parts it carries on from.
        var adopted: [UUID: [Int: (task: URLSessionDownloadTask, parts: UUID)]] = [:]
        private var listener: Task<Void, Never>?
        /// Downloads being started: between being picked and having a task.
        /// They count as running, so two pumps never start the same one.
        private var starting: Set<UUID> = []
        /// Goes up each time a server may be back, so a download that found
        /// none while it changed looks again instead of waiting.
        private var wakeCount = 0
        /// Downloads waiting a moment after a failed attempt.
        var coolingDown: Set<UUID> = []
        /// Set when the manager stops, as the app quitting would.
        var isShutDown = false
        /// Subtitles being fetched, per download, beside its file's transfer.
        var subtitleWork: [UUID: Task<Void, Never>] = [:]
        /// When each download's subtitles were last asked for.
        var subtitlesTriedAt: [UUID: ContinuousClock.Instant] = [:]
        /// The finished download whose missing subtitles are being fetched:
        /// one at a time, since taking them out of a video keeps the server
        /// busy.
        var fillingIn: UUID?

        func shutDown() {
            isShutDown = true
            listener?.cancel()
            for work in subtitleWork.values { work.cancel() }
            subtitleWork = [:]
        }

        init(
            store: DownloadStore, sources: any DownloadSources, retryDelay: Duration, maxRetryDelay: Duration,
            recheckInterval: Duration, segmentWindow: Int, queueAheadLimit: Int, queuesAhead: Bool,
            subtitleRetryInterval: Duration,
            clock: @escaping @Sendable () -> ContinuousClock.Instant, chooseSound: SoundChooser?,
            log: @escaping @Sendable (String) -> Void
        ) {
            self.chooseSound = chooseSound
            self.store = store
            self.sources = sources
            self.retryDelay = retryDelay
            self.maxRetryDelay = maxRetryDelay
            self.recheckInterval = recheckInterval
            self.segmentWindow = segmentWindow
            self.queueAheadLimit = queueAheadLimit
            self.queuesAhead = queuesAhead
            self.subtitleRetryInterval = subtitleRetryInterval
            self.clock = clock
            self.log = log
        }

        func start(adopting tasks: [URLSessionDownloadTask]) async {
            let downloads = await store.all
            var segments = 0
            for task in tasks {
                guard let label = TaskLabel(task.taskDescription),
                      let download = downloads.first(where: { $0.id == label.id }), download.state == .downloading
                else {
                    task.cancel()
                    continue
                }
                if let index = label.segment {
                    // A segment still with the session is kept for the
                    // attempt that carries on, when it was cut for the
                    // parts on disk; one from before 0.7.2 says not which.
                    guard let parts = label.parts else {
                        task.cancel()
                        continue
                    }
                    adopted[label.id, default: [:]][index] = (task, parts)
                    segments += 1
                } else {
                    running[label.id] = Attempt(kind: .file(task), address: nil, at: clock())
                }
            }
            if segments > 0 { log("Downloads: \(segments) segments still with the system from before") }
            // Downloads that were running when the app stopped, with no task
            // left, start again: a converted one from its last segment.
            for download in downloads where download.state == .downloading && running[download.id] == nil {
                await store.update(download.id) { $0.state = .queued }
            }
            await listen()
            await pump()
            await fillInSubtitles()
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
            await fillInSubtitles()
        }

        /// Starts queued downloads while there is room.
        func pump() async {
            guard !isShutDown else { return }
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
            // Carry on from the copy it was coming from, while its server
            // answers: one that is reconnecting goes after any that answer.
            if let index = copies.firstIndex(where: { $0.id == download.copyID && $0.isAnswering }), index > 0 {
                copies.insert(copies.remove(at: index), at: 0)
            }
            let copy = copies[0]
            guard let connection = try? await sources.connection(for: copy.id.remoteID) else {
                // Its server answered the health check a moment ago: try
                // again shortly rather than wait for a change.
                log("Download \(Self.label(id)): no connection to its server")
                await retryLater(id)
                return
            }
            let quality = copy.resolved(download.quality)
            if quality == .original, await dropIfThere(id, copy: copy, quality: quality) { return }
            // The subtitles come beside the file, from the same copy, and
            // never hold it up.
            if download.subtitlesCopyID != copy.id {
                fetchSubtitles(id, copy: copy, connection: connection, selection: quality == .original ? .external : .allText)
            }
            if quality == .original {
                await beginFile(download, copy: copy, connection: connection)
            } else {
                await beginSegments(download, copy: copy, connection: connection, quality: quality)
            }
        }

        /// Takes a download off the list when another, finished one already
        /// is what it would give: only now, with the copy and its sound
        /// known, is it certain (a size that comes out as the original, or
        /// "Spanish" beside "My Languages" that took the Spanish track). The
        /// same file is never kept twice. True when it was.
        func dropIfThere(_ id: UUID, copy: DownloadCopy, quality: DownloadQuality, soundLanguage: String? = nil) async -> Bool {
            guard var download = await store.download(id) else { return false }
            download.cover(copy)
            let twin = await store.all.first { other in
                other.id != id && other.isDone && other.isSameFile(as: quality, soundLanguage: soundLanguage)
                    && download.historyIDs.allSatisfy(other.historyIDs.contains)
                    && FileManager.default.fileExists(atPath: store.fileURL(of: other).path)
            }
            guard let twin else { return false }
            await stopForRemoval(id)
            await store.remove(id)
            log("Download \(Self.label(id)) not needed: \(Self.label(twin.id)) is the same file")
            return true
        }

        private func beginFile(_ download: Download, copy: DownloadCopy, connection: RemoteConnection) async {
            let id = download.id
            guard let request = copy.originalRequest(from: connection) else {
                await retryLater(id)
                return
            }
            // Paused or removed while the copies were looked for.
            guard await store.download(id)?.state == .queued else { return }
            let address = connection.address.description
            let resumeFile = store.resumeDataURL(of: id)
            let resumeData = try? Data(contentsOf: resumeFile)
            try? FileManager.default.removeItem(at: resumeFile)
            let resumes = download.copyID == copy.id && download.resumeAddress == address && resumeData != nil

            let task = resumes ? session.downloadTask(withResumeData: resumeData!) : session.downloadTask(with: request.url)
            task.taskDescription = TaskLabel(id: id).description
            running[id] = Attempt(kind: .file(task), address: address, at: clock())
            await store.update(id) { download in
                download.state = .downloading
                download.chose(copy)
                download.resolvedQuality = .original
                download.fileExtension = request.fileExtension
                download.resumeAddress = nil
                download.segmentCount = nil
                download.segmentsDone = nil
                if download.runtime == nil { download.runtime = copy.runtime }
                if !resumes {
                    download.bytesWritten = 0
                    download.expectedBytes = copy.sizeInBytes
                    download.isEstimate = false
                }
            }
            log("Download \(Self.label(id)) started at original\(resumes ? ", carrying on" : ""), network \(connection.address.network)")
            task.resume()
        }

        func progressed(_ id: UUID, received: Int64, written: Int64, expected: Int64?) async {
            guard running[id]?.fileTask != nil else { return }
            measure(id, received)
            await store.update(id, save: false) { $0.progressed(written: written, expected: expected) }
        }

        /// Bytes of an attempt under way arrived: counted for its speed,
        /// which the log gives every half minute.
        func measure(_ id: UUID, _ bytes: Int64) {
            guard var attempt = running[id] else { return }
            let now = clock()
            attempt.meter.add(bytes, at: now)
            logThroughput(id, &attempt, at: now)
            running[id] = attempt
        }

        /// Logs the speed every half minute: bytes a second and the kind of
        /// network, never an address or a title.
        private func logThroughput(_ id: UUID, _ attempt: inout Attempt, at now: ContinuousClock.Instant) {
            let elapsed = (now - attempt.logMark.at).seconds
            guard elapsed >= 30 else { return }
            let rate = Int(Double(attempt.meter.received - attempt.logMark.received) / elapsed)
            switch attempt.kind {
            case let .segments(job):
                log("Download \(Self.label(id)): \(rate) B/s, segment \(job.done.count) of \(job.count), network \(job.connection.address.network)")
            case .file:
                log("Download \(Self.label(id)): \(rate) B/s")
            }
            attempt.logMark = (now, attempt.meter.received)
        }

        func speeds() -> [UUID: DownloadSpeed] {
            let now = clock()
            return running.mapValues { $0.meter.speed(at: now) }
        }

        /// The original's transfer ended.
        func ended(_ id: UUID, task identifier: Int, _ outcome: Outcome) async {
            guard !isShutDown, let attempt = running[id], let task = attempt.fileTask,
                  task.taskIdentifier == identifier || attempt.address == nil
            else {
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
                if await failForGood(id, error) { return }
                if let resumeData { await keep(resumeData, for: id, address: attempt.address) }
                log("Download \(Self.label(id)) stopped (\(error.domain) \(error.code))")
                await retryLater(id)
            }
        }

        /// A failure no retry mends: no space left, or a file that cannot be
        /// written. True when the download was marked failed.
        func failForGood(_ id: UUID, _ error: NSError) async -> Bool {
            if Self.isOutOfSpace(error) {
                await store.update(id) { $0.state = .failed("There is not enough space on this device.") }
                log("Download \(Self.label(id)) failed: no space left")
                return true
            }
            if error.domain == NSURLErrorDomain, error.code == NSURLErrorCannotCreateFile || error.code == NSURLErrorCannotWriteToFile {
                await store.update(id) { $0.state = .failed("The file could not be kept on this device.") }
                log("Download \(Self.label(id)) failed: the file could not be written (\(error.code))")
                return true
            }
            return false
        }

        /// The pause before the next attempt after `count` failed ones in a
        /// row: `retryDelay`, doubled each time, at most `maxRetryDelay`.
        static func backoff(after count: Int, base: Duration, cap: Duration) -> Duration {
            let doublings = min(max(count - 1, 0), 30)
            let delay = base * Double(1 << doublings)
            return min(delay, cap)
        }

        /// Puts a download back in the queue after a pause that grows with
        /// each failed attempt in a row. The next attempt checks the servers
        /// again, and may go to another address or copy; it waits only when
        /// no server holding it is online.
        func retryLater(_ id: UUID) async {
            let count = (failures[id] ?? 0) + 1
            failures[id] = count
            let delay = Self.backoff(after: count, base: retryDelay, cap: maxRetryDelay)
            log("Download \(Self.label(id)): attempt \(count) failed; trying again in \(delay.components.seconds) s")
            await store.update(id) { Self.requeue(&$0) }
            coolingDown.insert(id)
            try? await Task.sleep(for: delay)
            coolingDown.remove(id)
            await pump()
        }

        /// Back in the queue after a failed attempt, unless the person
        /// paused it meanwhile.
        static func requeue(_ download: inout Download) {
            if download.state == .downloading { download.state = .queued }
        }

        private func keep(_ data: Data, for id: UUID, address: String?) async {
            try? data.write(to: store.resumeDataURL(of: id), options: FileProtection.writing)
            await store.update(id) { $0.resumeAddress = address }
        }

        /// Keeps a finished file as the download's own and marks it done.
        func finish(_ id: UUID, file: URL) async {
            guard let download = await store.download(id) else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            let destination = store.fileURL(of: download)
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: file, to: destination)
                FileProtection.apply(to: destination)
            } catch {
                await store.update(id) { $0.state = .failed("The file could not be kept on this device.") }
                return
            }
            let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            await store.update(id) { download in
                if let size { download.bytesWritten = size }
                if let count = download.segmentCount { download.segmentsDone = count }
                // Done whatever it was set to while the file came in (a pause
                // that came too late).
                download.state = .downloading
                download.finished()
            }
            refused[id] = nil
            failures[id] = nil
            refusals[id] = nil
            log("Download \(Self.label(id)) done")
        }

        /// Cancels the segments kept from before a relaunch that no attempt
        /// took over.
        func dropAdopted(_ id: UUID) {
            guard let tasks = adopted.removeValue(forKey: id) else { return }
            for (task, _) in tasks.values { task.cancel() }
        }

        func pause(_ ids: Set<UUID>) async {
            // Marked before the first suspension, so an end arriving in the
            // meantime is taken as the pause and not as a failure to retry.
            for id in ids {
                dropAdopted(id)
                running[id]?.isPausing = true
            }
            await store.updateAll { if ids.contains($0.id) { $0.pause() } }
            for id in ids {
                await halt(id)
                log("Download \(Self.label(id)) paused")
            }
            // A conversion gives its turn up here; an original as its
            // transfer ends.
            await pump()
        }

        func pauseAll() async {
            for id in adopted.keys { dropAdopted(id) }
            for id in running.keys { running[id]?.isPausing = true }
            let paused = await store.updateAll { $0.pause() }
            for id in running.keys { await halt(id) }
            log("Every download paused (\(paused.count))")
        }

        func resumeAll() async {
            let resumed = await store.updateAll { download in
                if download.state == .paused { download.resume() }
            }
            for id in resumed {
                refused[id] = nil
                failures[id] = nil
                refusals[id] = nil
            }
            log("Every paused download resumed (\(resumed.count))")
            await pump()
        }

        /// Stops the transfers of an attempt being paused, keeping what it
        /// has: the original's resume data, a conversion's segments on disk.
        private func halt(_ id: UUID) async {
            guard let attempt = running[id], attempt.isPausing else { return }
            switch attempt.kind {
            case let .file(task):
                let file = store.resumeDataURL(of: id)
                let address = attempt.address
                task.cancel { data in
                    if let data { try? data.write(to: file, options: FileProtection.writing) }
                }
                await store.update(id) { $0.resumeAddress = address }
            case let .segments(job):
                // What is on disk stays; it carries on from there.
                running[id] = nil
                await stop(job)
            }
        }

        func resume(_ id: UUID) async {
            refused[id] = nil
            failures[id] = nil
            refusals[id] = nil
            await store.update(id) { $0.resume() }
            await pump()
        }

        func remove(_ id: UUID) async {
            await stopForRemoval(id)
            await store.remove(id)
            log("Download \(Self.label(id)) removed")
            await pump()
        }

        func remove(_ ids: Set<UUID>) async {
            for id in ids { await stopForRemoval(id) }
            await store.remove(ids)
            log("\(ids.count) downloads removed")
            await pump()
        }

        /// Stops what is under way for a download about to be removed.
        private func stopForRemoval(_ id: UUID) async {
            dropAdopted(id)
            subtitleWork.removeValue(forKey: id)?.cancel()
            if var attempt = running[id] {
                switch attempt.kind {
                case let .file(task):
                    attempt.isRemoving = true
                    running[id] = attempt
                    task.cancel()
                case let .segments(job):
                    running[id] = nil
                    await stop(job)
                }
            }
        }

        func removeAll() async {
            for id in adopted.keys { dropAdopted(id) }
            for work in subtitleWork.values { work.cancel() }
            subtitleWork = [:]
            for (id, var attempt) in running {
                switch attempt.kind {
                case let .file(task):
                    attempt.isRemoving = true
                    running[id] = attempt
                    task.cancel()
                case let .segments(job):
                    running[id] = nil
                    await stop(job)
                }
            }
            await store.removeAll()
            log("Every download removed")
        }

        /// Breaks every transfer under way, as a dropped connection does.
        func dropConnections() async {
            for (id, attempt) in running {
                log("Download \(Self.label(id)): dropping its connection, as asked")
                switch attempt.kind {
                case let .file(task):
                    let file = store.resumeDataURL(of: id)
                    let address = attempt.address
                    task.cancel { data in
                        if let data { try? data.write(to: file, options: FileProtection.writing) }
                    }
                    await store.update(id) { $0.resumeAddress = address }
                case let .segments(job):
                    for task in job.inFlight.values { task.cancel() }
                }
            }
        }

        // MARK: Subtitles

        /// Fetches a download's subtitles from `copy` in the background,
        /// unless they are already being fetched.
        func fetchSubtitles(_ id: UUID, copy: DownloadCopy, connection: RemoteConnection, selection: SubtitleSelection) {
            guard !isShutDown, subtitleWork[id] == nil else { return }
            subtitlesTriedAt[id] = clock()
            let store = store
            let log = log
            subtitleWork[id] = Task {
                await Self.keepSubtitles(id, copy: copy, connection: connection, selection: selection, store: store, log: log)
                await self.subtitlesEnded(id)
            }
        }

        private func subtitlesEnded(_ id: UUID) async {
            subtitleWork[id] = nil
            if fillingIn == id {
                fillingIn = nil
                await fillInSubtitles()
            }
        }

        /// Fetches the subtitles a download of `copy` needs beside its file
        /// and keeps them in its subtitles folder: those beside the video on
        /// the server for the original, every text stream for a converted
        /// download. They are fetched into a new folder and only then take
        /// the old one's place. Nothing about them is logged but how many.
        private static func keepSubtitles(
            _ id: UUID, copy: DownloadCopy, connection: RemoteConnection, selection: SubtitleSelection,
            store: DownloadStore, log: @Sendable (String) -> Void
        ) async {
            let streams: [SourceStream]
            do {
                streams = try await connection.sourceStreams(itemID: copy.id.itemID, mediaSourceID: copy.mediaSourceID, timeout: .seconds(20))
            } catch {
                if !(error is CancellationError) { log("Download \(label(id)): its subtitles could not be listed yet") }
                return
            }
            let wanted = selection.streams(in: streams)
            let folder = store.subtitlesFolder(of: id)
            let fresh = folder.deletingLastPathComponent().appending(path: "\(id.uuidString).subtitles-new", directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: fresh)
            let result: (files: [SubtitleFile], missed: Int)
            do {
                try FileProtection.createFolder(fresh)
                // Taking them out of a long video can keep the server busy
                // for a while the first time.
                result = try await connection.fetchSubtitles(
                    wanted, itemID: copy.id.itemID, mediaSourceID: copy.mediaSourceID, into: fresh, timeout: .seconds(180)
                )
            } catch {
                try? FileManager.default.removeItem(at: fresh)
                return
            }
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: fresh)
                return
            }
            for file in result.files { FileProtection.apply(to: fresh.appending(path: file.fileName)) }
            try? FileManager.default.removeItem(at: folder)
            do {
                try FileManager.default.moveItem(at: fresh, to: folder)
            } catch {
                try? FileManager.default.removeItem(at: fresh)
                return
            }
            let kept = await store.update(id) { download in
                download.subtitles = result.files
                download.subtitlesCopyID = result.missed == 0 ? copy.id : nil
            }
            // Removed while they came.
            guard kept != nil else {
                try? FileManager.default.removeItem(at: folder)
                return
            }
            let missed = result.missed > 0 ? ", \(result.missed) to try again later" : ""
            log("Download \(label(id)): \(result.files.count) subtitles kept\(missed)")
        }

        /// Fetches the subtitles of a finished download that has none yet
        /// (downloaded before subtitles were kept, or one of them did not
        /// come), one download at a time, from the copy it came from, or
        /// for the original from a copy with the same file. A download
        /// whose copy is not online is tried again after
        /// `subtitleRetryInterval`.
        func fillInSubtitles() async {
            guard !isShutDown, fillingIn == nil else { return }
            let now = clock()
            for download in await store.all where download.isDone && download.subtitlesCopyID == nil && subtitleWork[download.id] == nil {
                // Only an attempt counts as tried (`fetchSubtitles`): at launch
                // no server has answered yet, and the download must not then
                // wait out the interval once one does.
                if let tried = subtitlesTriedAt[download.id], now - tried < subtitleRetryInterval { continue }
                let isOriginal = (download.resolvedQuality ?? download.quality) == .original
                let copies = await sources.copies(of: download.item).filter(\.isAnswering)
                let copy = copies.first { $0.id == download.copyID } ?? copies.first { copy in
                    isOriginal && copy.sizeInBytes != nil && copy.sizeInBytes == download.expectedBytes
                }
                guard let copy, let connection = try? await sources.connection(for: copy.id.remoteID) else { continue }
                // Removed, or started again, while the copies were looked for.
                guard let current = await store.download(download.id), current.isDone, fillingIn == nil, !isShutDown else { continue }
                fillingIn = download.id
                fetchSubtitles(download.id, copy: copy, connection: connection, selection: isOriginal ? .external : .allText)
                if subtitleWork[download.id] == nil { fillingIn = nil }
                return
            }
        }

        /// Waits until no subtitles are being fetched, for tests.
        func subtitlesSettled() async {
            while let work = subtitleWork.values.first {
                await work.value
            }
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
