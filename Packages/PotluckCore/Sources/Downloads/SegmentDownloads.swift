// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes

/// One attempt at a converted download: the server's HLS conversion of one
/// copy, fetched a few segments at a time into the download's parts folder.
///
/// The parts folder holds `init.mp4`, the segments as `<index>.m4s`, and
/// `parts.json` (`SegmentParts`), which says what they were cut from. A
/// segment is only ever moved in whole, so a file there is complete: what
/// is on disk is what a later attempt, or a later launch, carries on from.
struct SegmentJob {
    let copyID: CopyID
    let connection: RemoteConnection
    /// Ties the server's conversion to this attempt; stopping it stops the
    /// server's work.
    let playSessionID: String
    let playlist: HLSMediaPlaylist
    let parts: URL
    /// The parts folder's `SegmentParts.generation`, which every segment
    /// asked for carries in its task's label.
    let generation: UUID
    /// The segments on disk.
    var done: Set<Int>
    var inFlight: [Int: URLSessionDownloadTask] = [:]
    /// Set once a segment failed: no more are asked for, and the attempt
    /// ends when those on their way have.
    var failure: Failure?
    /// Bytes of segments on disk. How fast they come is the attempt's
    /// meter (`Attempt.meter`), fed by every segment on its way.
    var bytes: Int64

    enum Failure {
        case refused(Int)
        case failed(NSError)
    }

    var count: Int { playlist.segments.count }

    /// The next segment to ask for: the first not on disk and not on its way.
    var next: Int? {
        (0 ..< count).first { !done.contains($0) && inFlight[$0] == nil }
    }

    static func file(of index: Int, in parts: URL) -> URL {
        parts.appending(path: "\(index).m4s")
    }

    static func initFile(in parts: URL) -> URL {
        parts.appending(path: "init.mp4")
    }
}

/// What a parts folder's segments were cut from: a copy, a size, and the
/// segments' lengths. Segments of another copy carry on only when that
/// copy's conversion is cut the same way and starts with the same
/// initialisation segment: the same file on another server.
struct SegmentParts: Codable, Equatable {
    var copyID: CopyID
    var quality: DownloadQuality
    var durations: [TimeInterval]
    /// The sound stream asked for (`SoundChoice`): its index in the copy,
    /// and its language, which another copy's must match. Nil when the
    /// server chose, and in folders of builds before 0.8.0.
    var audioIndex: Int?
    var audioLanguage: String?
    /// Made anew each time the folder starts again from nothing, so that
    /// a segment the system finished after a relaunch is kept only in the
    /// parts it was asked for. None in folders of builds before 0.7.2.
    var generation: UUID?

    static func url(in parts: URL) -> URL {
        parts.appending(path: "parts.json")
    }

    static func read(in parts: URL) -> SegmentParts? {
        (try? Data(contentsOf: url(in: parts))).flatMap { try? JSONDecoder().decode(SegmentParts.self, from: $0) }
    }

    func write(in parts: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.url(in: parts), options: FileProtection.writing)
    }
}

/// The sound stream a converted download asks the server for.
struct SoundChoice: Equatable {
    var index: Int
    /// As the server gives it ("spa"), when it does.
    var language: String?
    /// The file's default: what the server took when none was asked for.
    var isDefault: Bool
}

extension DownloadManager.Runner {
    /// Error statuses in a row from one copy before it is left for another.
    static let refusalsBeforeAnotherCopy = 3

    /// The sound stream of `copy` to keep, from the app's chooser, and the
    /// language noted on the download when the file has more than one.
    /// No choice leaves it to the server: no chooser, one sound track or
    /// none, or the copy's streams could not be listed (`isKnown` false).
    func chooseSound(
        for download: Download, copy: DownloadCopy, connection: RemoteConnection
    ) async -> (choice: SoundChoice?, isKnown: Bool) {
        guard let chooseSound else { return (nil, true) }
        let streams: [SourceStream]
        do {
            streams = try await connection.sourceStreams(itemID: copy.id.itemID, mediaSourceID: copy.mediaSourceID, timeout: .seconds(20))
        } catch {
            log("Download \(Self.label(download.id)): sound tracks could not be listed; the server chooses")
            return (nil, false)
        }
        let audio = streams.filter { $0.kind == .audio }
        guard audio.count > 1, let index = chooseSound(streams, download.sound ?? .myLanguages),
              let stream = audio.first(where: { $0.index == index })
        else {
            await store.update(download.id) { $0.soundLanguage = nil }
            return (nil, true)
        }
        await store.update(download.id) { $0.soundLanguage = stream.language }
        return (SoundChoice(index: index, language: stream.language, isDefault: stream.isDefault), true)
    }

    /// Starts, or carries on, a converted download: reads the conversion's
    /// playlist, keeps the segments already on disk that belong to it, takes
    /// over those still with the session from before a relaunch, and asks
    /// for the rest: a few at a time, or all at once while queuing ahead.
    func beginSegments(_ download: Download, copy: DownloadCopy, connection: RemoteConnection, quality: DownloadQuality) async {
        let id = download.id
        let playSessionID = UUID().uuidString
        let (sound, isSoundKnown) = await chooseSound(for: download, copy: copy, connection: connection)
        if isSoundKnown, await dropIfThere(id, copy: copy, quality: quality, soundLanguage: sound?.language) { return }
        guard let url = copy.convertedRequest(
            at: quality, from: connection, playSessionID: playSessionID, audioStreamIndex: sound?.index
        ) else {
            await retryLater(id)
            return
        }
        let playlist: HLSMediaPlaylist
        let parts = store.partsFolder(of: id)
        let kept: Set<Int>
        let generation: UUID
        do {
            playlist = try await connection.hlsSegments(at: url, timeout: .seconds(60))
            (kept, generation) = try await prepare(
                parts, copy: copy.id, quality: quality, sound: sound, playlist: playlist, connection: connection
            )
        } catch {
            Task { try? await connection.stopConverting(playSessionID: playSessionID) }
            await segmentsFailed(id, copy: copy.id, reason: Self.reason(error))
            return
        }
        // Paused or removed while the playlist was read.
        guard await store.download(id)?.state == .queued else {
            Task { try? await connection.stopConverting(playSessionID: playSessionID) }
            return
        }

        // Segments still with the session from before a relaunch carry on
        // when they were asked for these parts.
        var inFlight: [Int: URLSessionDownloadTask] = [:]
        for (index, entry) in adopted.removeValue(forKey: id) ?? [:] {
            if entry.parts == generation, !kept.contains(index), (0 ..< playlist.segments.count).contains(index) {
                inFlight[index] = entry.task
            } else {
                entry.task.cancel()
            }
        }
        let bytes = kept.reduce(Int64(0)) { $0 + Self.size(of: SegmentJob.file(of: $1, in: parts)) }
        let job = SegmentJob(
            copyID: copy.id, connection: connection, playSessionID: playSessionID, playlist: playlist,
            parts: parts, generation: generation, done: kept, inFlight: inFlight, bytes: bytes
        )
        running[id] = Attempt(kind: .segments(job), address: connection.address.description, at: clock())
        let estimate = Self.estimate(job, fallback: copy.estimate(at: quality))
        await store.update(id) { download in
            download.state = .downloading
            download.chose(copy)
            download.resolvedQuality = quality
            download.fileExtension = "mp4"
            download.resumeAddress = nil
            download.segmentCount = job.count
            download.segmentsDone = kept.count
            download.bytesWritten = bytes
            download.expectedBytes = estimate
            download.isEstimate = true
            if download.runtime == nil { download.runtime = copy.runtime ?? playlist.duration }
        }
        let carrying = kept.isEmpty ? "" : ", carrying on with \(kept.count) of \(job.count) segments"
        let taken = inFlight.isEmpty ? "" : ", \(inFlight.count) still with the system"
        log("Download \(Self.label(id)) started at \(quality == .audio ? "audio only" : quality.rawValue) as \(job.count) segments\(carrying)\(taken), network \(connection.address.network)")
        await fill(id)
    }

    /// Makes the parts folder ready for a conversion and says which of its
    /// segments are kept: all of them when they were cut from the same
    /// copy at the same size, or from a copy cut the same way with the same
    /// initialisation segment; else none. Segments of another length (an
    /// older build's 6-second ones) are not kept: the download starts
    /// again. Also gives the folder's generation, new when it starts again.
    private func prepare(
        _ parts: URL, copy: CopyID, quality: DownloadQuality, sound: SoundChoice?, playlist: HLSMediaPlaylist,
        connection: RemoteConnection
    ) async throws -> (Set<Int>, UUID) {
        let manager = FileManager.default
        let initFile = SegmentJob.initFile(in: parts)
        var keeps = false
        let saved = SegmentParts.read(in: parts)
        if let saved, saved.quality == quality, saved.durations == playlist.durations,
           manager.fileExists(atPath: initFile.path), Self.sameSound(saved, sound, copy: copy)
        {
            if saved.copyID == copy {
                keeps = true
            } else {
                let fresh = try await connection.fetch(playlist.initURL, timeout: .seconds(60))
                keeps = (try? Data(contentsOf: initFile)) == fresh
            }
        }
        if !keeps {
            try? manager.removeItem(at: parts)
            try FileProtection.createFolder(parts)
            let initData = try await connection.fetch(playlist.initURL, timeout: .seconds(60))
            guard !initData.isEmpty else { throw RemoteError.invalidResponse("an empty initialisation segment") }
            try initData.write(to: initFile, options: FileProtection.writing)
        } else {
            FileProtection.apply(to: parts)
        }
        let generation = keeps ? saved?.generation ?? UUID() : UUID()
        try SegmentParts(
            copyID: copy, quality: quality, durations: playlist.durations, audioIndex: sound?.index,
            audioLanguage: sound?.language, generation: generation
        ).write(in: parts)
        let names = (try? manager.contentsOfDirectory(atPath: parts.path)) ?? []
        let indexes = names.compactMap { name -> Int? in
            guard name.hasSuffix(".m4s") else { return nil }
            return Int(name.dropLast(4))
        }
        return (Set(indexes.filter { (0 ..< playlist.segments.count).contains($0) }), generation)
    }

    /// Whether segments cut with the sound of `saved` carry on with
    /// `sound`. The same copy: the same stream, or none asked for before
    /// (the server took the default) and the default now. Another copy:
    /// the same language, since its streams are numbered its own way. The
    /// initialisation segment cannot tell: two AAC tracks start alike.
    static func sameSound(_ saved: SegmentParts, _ sound: SoundChoice?, copy: CopyID) -> Bool {
        if saved.copyID == copy {
            guard let index = saved.audioIndex else { return sound == nil || sound?.isDefault == true }
            return index == sound?.index
        }
        guard saved.audioIndex != nil || sound != nil else { return true }
        return saved.audioIndex != nil && sound != nil && saved.audioLanguage == sound?.language
    }

    /// Starts or stops queuing ahead; starting hands every running
    /// conversion's remaining segments to the session now.
    func setQueuesAhead(_ on: Bool) async {
        guard on != queuesAhead else { return }
        queuesAhead = on
        guard on else { return }
        for id in running.keys { await fill(id) }
    }

    /// Asks for segments until `segmentWindow` are on their way, or, while
    /// queuing ahead, every remaining one (up to `queueAheadLimit`), in
    /// order. Once every segment is on disk, joins them.
    func fill(_ id: UUID) async {
        guard !isShutDown, var attempt = running[id], case var .segments(job) = attempt.kind else { return }
        if job.failure == nil {
            let limit = queuesAhead ? queueAheadLimit : segmentWindow
            var added = 0
            while job.inFlight.count < limit, let index = job.next {
                let task = session.downloadTask(with: job.playlist.segments[index].url)
                task.taskDescription = TaskLabel(id: id, segment: index, parts: job.generation).description
                job.inFlight[index] = task
                task.resume()
                added += 1
            }
            if queuesAhead, added > 1 {
                log("Download \(Self.label(id)): \(added) segments handed to the system, \(job.inFlight.count) on their way")
            }
        }
        attempt.kind = .segments(job)
        running[id] = attempt
        if job.inFlight.isEmpty {
            if let failure = job.failure {
                running[id] = nil
                await stop(job)
                switch failure {
                case let .refused(status):
                    await segmentsFailed(id, copy: job.copyID, reason: .refused(status))
                case let .failed(error):
                    await segmentsFailed(id, copy: job.copyID, reason: .failed(error))
                }
            } else if job.done.count == job.count {
                running[id] = nil
                await join(id, job, meter: attempt.meter)
                // The next in the queue starts now, not at the next recheck.
                await pump()
            }
        }
    }

    /// Bytes of a segment on its way arrived.
    func segmentProgressed(_ id: UUID, index: Int, task identifier: Int, received: Int64) {
        guard case let .segments(job)? = running[id]?.kind, job.inFlight[index]?.taskIdentifier == identifier else { return }
        measure(id, received)
    }

    /// A segment's transfer ended. `generation` is the parts it was asked
    /// for, from its task's label.
    func segmentEnded(_ id: UUID, index: Int, parts generation: UUID?, task identifier: Int, _ outcome: Outcome) async {
        guard !isShutDown, var attempt = running[id], case var .segments(job) = attempt.kind,
              job.inFlight[index]?.taskIdentifier == identifier
        else {
            // One kept from before a relaunch that no attempt has taken
            // over yet: kept on disk when it belongs to the parts there.
            if adopted[id]?[index]?.task.taskIdentifier == identifier {
                adopted[id]?[index] = nil
                if adopted[id]?.isEmpty == true { adopted[id] = nil }
                if case let .finished(file) = outcome, keepAdopted(file, of: id, index: index, parts: generation) { return }
            }
            // From an attempt that has ended: paused, removed, or before a
            // launch. Its segment is asked for again if still needed.
            if case let .finished(file) = outcome { try? FileManager.default.removeItem(at: file) }
            return
        }
        job.inFlight[index] = nil

        switch outcome {
        case let .finished(file) where job.done.contains(index):
            // Already on disk (kept from before a relaunch meanwhile).
            try? FileManager.default.removeItem(at: file)
        case let .finished(file):
            let size = Self.size(of: file)
            let destination = SegmentJob.file(of: index, in: job.parts)
            try? FileManager.default.removeItem(at: destination)
            if size > 0, (try? FileManager.default.moveItem(at: file, to: destination)) != nil {
                FileProtection.apply(to: destination)
                job.done.insert(index)
                job.bytes += size
                failures[id] = nil
                refusals[id] = nil
            } else {
                try? FileManager.default.removeItem(at: file)
                if job.failure == nil {
                    let error = NSError(domain: NSURLErrorDomain, code: size > 0 ? NSURLErrorCannotWriteToFile : NSURLErrorZeroByteResource)
                    job.failure = .failed(error)
                }
            }
        case let .refused(status):
            if job.failure == nil { job.failure = .refused(status) }
        case let .failed(error, _):
            if job.failure == nil { job.failure = .failed(error) }
        }

        let done = job.done.count
        let bytes = job.bytes
        let estimate = Self.estimate(job, fallback: nil)
        attempt.kind = .segments(job)
        running[id] = attempt
        await store.update(id, save: false) { download in
            guard download.state == .downloading else { return }
            download.segmentsDone = done
            download.bytesWritten = bytes
            if let estimate { download.expectedBytes = max(estimate, bytes) }
        }
        await fill(id)
    }

    /// Moves a segment the system finished after a relaunch into its
    /// download's parts, when they are still the parts it was asked for.
    /// True when it was kept.
    private func keepAdopted(_ file: URL, of id: UUID, index: Int, parts generation: UUID?) -> Bool {
        let parts = store.partsFolder(of: id)
        guard let generation, SegmentParts.read(in: parts)?.generation == generation, Self.size(of: file) > 0 else { return false }
        let destination = SegmentJob.file(of: index, in: parts)
        guard !FileManager.default.fileExists(atPath: destination.path),
              (try? FileManager.default.moveItem(at: file, to: destination)) != nil
        else { return false }
        FileProtection.apply(to: destination)
        return true
    }

    enum SegmentFailure {
        case refused(Int)
        case failed(NSError)
    }

    private static func reason(_ error: Error) -> SegmentFailure {
        if let error = error as? RemoteError {
            switch error {
            case let .server(status): return .refused(status)
            case .unauthorized: return .refused(401)
            default: return .failed(NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost))
            }
        }
        return .failed(error as NSError)
    }

    /// An attempt at a conversion ended without every segment. A copy that
    /// answers with errors several times in a row is left for another; any
    /// other failure is tried again after a pause.
    private func segmentsFailed(_ id: UUID, copy: CopyID, reason: SegmentFailure) async {
        switch reason {
        case let .refused(status):
            let count = refusals[id]?.copy == copy ? (refusals[id]?.count ?? 0) + 1 : 1
            refusals[id] = (copy, count)
            log("Download \(Self.label(id)): its server answered HTTP \(status) (\(count) in a row)")
            if count >= Self.refusalsBeforeAnotherCopy {
                refused[id, default: []].insert(copy)
                refusals[id] = nil
                log("Download \(Self.label(id)): trying another copy")
                await store.update(id) { Self.requeue(&$0) }
                await pump()
                return
            }
        case let .failed(error):
            if await failForGood(id, error) { return }
            log("Download \(Self.label(id)) stopped (\(error.domain) \(error.code))")
        }
        await retryLater(id)
    }

    /// Joins the initialisation segment and every segment, in order, into
    /// the download's file, then removes the parts.
    private func join(_ id: UUID, _ job: SegmentJob, meter: TransferMeter) async {
        await stop(job)
        let parts = job.parts
        let count = job.count
        let output = store.folder.appending(path: "\(id.uuidString).joining")
        let joined = await Task.detached { () -> Bool in
            do {
                try Self.join(parts: parts, count: count, into: output)
                return true
            } catch {
                return false
            }
        }.value
        guard joined else {
            try? FileManager.default.removeItem(at: output)
            await store.update(id) { $0.state = .failed("The file could not be kept on this device.") }
            log("Download \(Self.label(id)) failed: its segments could not be joined")
            return
        }
        let now = clock()
        let seconds = (now - meter.startedAt).seconds
        log("Download \(Self.label(id)): \(Int(meter.average(at: now))) B/s on average over \(Int(seconds)) s, network \(job.connection.address.network)")
        try? FileManager.default.removeItem(at: parts)
        await finish(id, file: output)
    }

    /// Writes the initialisation segment and the segments in order into
    /// one file: a fragmented MP4 whose fragments carry their own times.
    /// The fragments are numbered again in order: the server numbers them
    /// from 1 each time it starts converting, as it does after a gap, and
    /// some players stop at a number that goes back.
    static func join(parts: URL, count: Int, into output: URL) throws {
        let manager = FileManager.default
        try? manager.removeItem(at: output)
        guard manager.createFile(atPath: output.path, contents: nil, attributes: FileProtection.attributes) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        try handle.write(contentsOf: Data(contentsOf: SegmentJob.initFile(in: parts)))
        var sequence: UInt32 = 1
        for index in 0 ..< count {
            var data = try Data(contentsOf: SegmentJob.file(of: index, in: parts))
            MP4Fragments.renumber(&data, from: &sequence)
            try handle.write(contentsOf: data)
        }
    }

    /// Ends an attempt's transfers and the server's work on it.
    /// Cancels the segments on their way and tells the server to stop
    /// converting, waiting for its answer (a few seconds at most): once a
    /// removal, a pause or a join is over, nothing of the job is left
    /// running behind it.
    func stop(_ job: SegmentJob) async {
        for task in job.inFlight.values { task.cancel() }
        try? await job.connection.stopConverting(playSessionID: job.playSessionID)
    }

    /// The download's size, from what the segments on disk weigh for their
    /// length; `fallback` until there are a few.
    private static func estimate(_ job: SegmentJob, fallback: Int64?) -> Int64? {
        guard job.done.count >= 3 else { return fallback }
        let doneLength = job.done.reduce(0.0) { $0 + job.playlist.segments[$1].duration }
        guard doneLength > 0 else { return fallback }
        return Int64(Double(job.bytes) / doneLength * job.playlist.duration)
    }

    static func size(of file: URL) -> Int64 {
        Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}

/// The few boxes of a fragmented MP4 the join touches.
enum MP4Fragments {
    /// Sets the sequence number of each fragment (`moof`'s `mfhd`) in a
    /// segment to `sequence`, counting up. Data that is not boxes is left
    /// as it is.
    static func renumber(_ data: inout Data, from sequence: inout UInt32) {
        var offset = data.startIndex
        while let (type, start, end) = box(in: data, at: offset, limit: data.endIndex) {
            if type == "moof" {
                var child = start
                while let (childType, childStart, childEnd) = box(in: data, at: child, limit: end) {
                    // Version and flags, then the number.
                    if childType == "mfhd", childEnd - childStart >= 8 {
                        let at = childStart + 4
                        withUnsafeBytes(of: sequence.bigEndian) { data.replaceSubrange(at ..< at + 4, with: $0) }
                        sequence &+= 1
                    }
                    child = childEnd
                }
            }
            offset = end
        }
    }

    /// The box at `offset`: its type, where its content starts, and where
    /// it ends. Nil when no whole box is there.
    private static func box(in data: Data, at offset: Int, limit: Int) -> (String, Int, Int)? {
        guard offset + 8 <= limit else { return nil }
        var size = Int(read32(data, at: offset))
        var header = 8
        if size == 1 {
            guard offset + 16 <= limit else { return nil }
            size = Int(UInt64(read32(data, at: offset + 8)) << 32 | UInt64(read32(data, at: offset + 12)))
            header = 16
        } else if size == 0 {
            size = limit - offset
        }
        guard size >= header, offset + size <= limit else { return nil }
        let type = String(decoding: data[offset + 4 ..< offset + 8], as: UTF8.self)
        return (type, offset + header, offset + size)
    }

    private static func read32(_ data: Data, at offset: Int) -> UInt32 {
        data[offset ..< offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
}
