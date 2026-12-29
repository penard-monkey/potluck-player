// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import Remotes

/// The list of downloads and their files, on this device only.
///
/// Everything is in the data folder's `Downloads` folder, which is left out
/// of backups: the files, and the list, `downloads.json`, so that a backup
/// restored never lists files it does not have. Nothing here goes to
/// iCloud or to a server.
public actor DownloadStore {
    public let folder: URL
    private let listFile: URL
    private var downloads: [Download]
    private let broadcast = Broadcast<[Download]>()
    private var lastSaved = ContinuousClock.now

    /// `dataDirectory` is the app's data folder.
    public init(dataDirectory: URL) {
        folder = dataDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
        listFile = folder.appending(path: "downloads.json")
        downloads = (try? Data(contentsOf: listFile)).flatMap { try? JSONDecoder().decode([Download].self, from: $0) } ?? []
        Self.prepare(folder)
        // A finished download whose file has gone (removed by hand, or the
        // system cleared space) is no longer listed.
        let folder = folder
        let gone = downloads.filter { $0.isDone && !FileManager.default.fileExists(atPath: folder.appending(path: $0.fileName).path) }
        for download in gone {
            try? FileManager.default.removeItem(at: Self.subtitlesFolder(of: download.id, in: folder))
        }
        downloads.removeAll { download in gone.contains { $0.id == download.id } }
    }

    /// Makes the folder, writable while the device is locked, and keeps
    /// it out of backups.
    private static func prepare(_ folder: URL) {
        try? FileProtection.createFolder(folder)
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    // MARK: Reading

    public var all: [Download] { downloads }

    public func download(_ id: UUID) -> Download? {
        downloads.first { $0.id == id }
    }

    /// Every version of an item, under any of its IDs, a file of several
    /// episodes that holds it included.
    public func versions(for ids: [MovieID]) -> [Download] {
        downloads.filter { $0.covers(ids) }
    }

    /// The finished version of an item that plays unless the person picks
    /// another (`versionToPlay`), of those whose file is there.
    public func versionToPlay(for ids: [MovieID], languages: [String] = []) -> Download? {
        versions(for: ids).filter { FileManager.default.fileExists(atPath: fileURL(of: $0).path) }.versionToPlay(languages: languages)
    }

    /// The list now, then again each time it changes.
    public func updates() -> AsyncStream<[Download]> {
        broadcast.stream(startingWith: downloads)
    }

    /// The file of the version of an item that plays, when one is on the
    /// device.
    public func file(for ids: [MovieID]) -> URL? {
        versionToPlay(for: ids).map(fileURL)
    }

    /// The subtitles kept beside that same file, with where each one is.
    /// Only those whose file is there.
    public func subtitles(for ids: [MovieID]) -> [(url: URL, file: SubtitleFile)] {
        versionToPlay(for: ids).map(subtitleFiles) ?? []
    }

    /// The subtitles of a download that are on the device, with where each
    /// one is.
    public nonisolated func subtitleFiles(of download: Download) -> [(url: URL, file: SubtitleFile)] {
        let folder = subtitlesFolder(of: download.id)
        return (download.subtitles ?? []).compactMap { file in
            let url = folder.appending(path: file.fileName)
            return FileManager.default.fileExists(atPath: url.path) ? (url, file) : nil
        }
    }

    /// The history IDs of every finished download, with every episode of
    /// a file holding several.
    public var downloadedIDs: Set<MovieID> {
        Set(downloads.filter(\.isDone).flatMap(\.historyIDs))
    }

    /// The space left on the device for downloads, when the system says.
    public nonisolated var availableBytes: Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map(Int64.init)
    }

    public nonisolated func fileURL(of download: Download) -> URL {
        folder.appending(path: download.fileName)
    }

    /// Where a paused original download keeps what it needs to carry on.
    public nonisolated func resumeDataURL(of id: UUID) -> URL {
        folder.appending(path: "\(id.uuidString).resume")
    }

    /// Where a converted download keeps its segments until they are joined
    /// into its file.
    public nonisolated func partsFolder(of id: UUID) -> URL {
        folder.appending(path: "\(id.uuidString).parts", directoryHint: .isDirectory)
    }

    /// Where a download keeps its subtitles, one file each.
    public nonisolated func subtitlesFolder(of id: UUID) -> URL {
        Self.subtitlesFolder(of: id, in: folder)
    }

    private static func subtitlesFolder(of id: UUID, in folder: URL) -> URL {
        folder.appending(path: "\(id.uuidString).subtitles", directoryHint: .isDirectory)
    }

    /// The bytes the downloads take on the device, finished or not.
    public var bytesUsed: Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))
        let files = (enumerator?.allObjects as? [URL]) ?? []
        return files.reduce(0) { total, url in
            let values = try? url.resourceValues(forKeys: keys)
            return total + Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
    }

    // MARK: Changing

    /// Adds a download, unless the item already has that version (or is in
    /// a file of several episodes that does), which is returned instead.
    @discardableResult
    public func add(_ download: Download) -> Download {
        add([download])[0]
    }

    /// Adds several downloads in order, saving once. Each one whose item
    /// already has that version gives the one there instead; with the scope
    /// `.missing`, each one whose item has any, and with `.missingSize` one
    /// that does for the size.
    @discardableResult
    public func add(_ new: [Download], scope: DownloadScope = .everyTitle) -> [Download] {
        var added = false
        let result = new.map { download in
            if let existing = downloads.first(where: {
                guard $0.id != download.id else { return true }
                guard $0.covers([download.item.historyID]) else { return false }
                return switch scope {
                case .missing: true
                case .missingSize: $0.meets(download.quality) || $0.meets(download.effectiveQuality) || $0.answers(download)
                case .everyTitle: $0.answers(download)
                }
            }) {
                return existing
            }
            downloads.append(download)
            added = true
            return download
        }
        if added { changed() }
        return result
    }

    /// Changes one download. `save` false keeps the change in memory only
    /// until the next save, for progress, which comes many times a second.
    @discardableResult
    public func update(_ id: UUID, save: Bool = true, _ change: (inout Download) -> Void) -> Download? {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return nil }
        change(&downloads[index])
        changed(save: save)
        return downloads[index]
    }

    /// Changes every download, in order, saving once. Gives the IDs of
    /// those `change` changed.
    @discardableResult
    public func updateAll(_ change: (inout Download) -> Void) -> [UUID] {
        var changedIDs: [UUID] = []
        for index in downloads.indices {
            let before = downloads[index]
            change(&downloads[index])
            if downloads[index] != before { changedIDs.append(before.id) }
        }
        if !changedIDs.isEmpty { changed() }
        return changedIDs
    }

    /// Removes several downloads and their files, saving once.
    public func remove(_ ids: Set<UUID>) {
        let gone = downloads.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        downloads.removeAll { ids.contains($0.id) }
        gone.forEach(removeFiles)
        changed()
    }

    /// Removes a download and its files.
    public func remove(_ id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        let download = downloads.remove(at: index)
        removeFiles(of: download)
        changed()
    }

    /// Removes every download and every file in the folder.
    public func removeAll() {
        downloads = []
        try? FileManager.default.removeItem(at: folder)
        Self.prepare(folder)
        changed()
    }

    private func removeFiles(of download: Download) {
        try? FileManager.default.removeItem(at: fileURL(of: download))
        try? FileManager.default.removeItem(at: resumeDataURL(of: download.id))
        try? FileManager.default.removeItem(at: partsFolder(of: download.id))
        try? FileManager.default.removeItem(at: subtitlesFolder(of: download.id))
    }

    private func changed(save: Bool = true) {
        broadcast.send(downloads)
        // Progress is still saved now and then, so a relaunch shows about
        // where a download had got to.
        if save || ContinuousClock.now - lastSaved > .seconds(5) { self.save() }
    }

    private func save() {
        lastSaved = .now
        guard let data = try? JSONEncoder().encode(downloads) else { return }
        try? data.write(to: listFile, options: FileProtection.writing)
    }
}
