// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import Remotes

/// What a download is of: a film, or one episode of a show.
public enum DownloadItem: Codable, Sendable, Hashable {
    case film(MovieID)
    /// `id` is the episode's history ID, `show` its show's ID.
    case episode(MovieID, show: ShowID)

    /// The ID history is kept under: the film's or the episode's.
    public var historyID: MovieID {
        switch self {
        case let .film(id), let .episode(id, _): id
        }
    }
}

/// Which sound track a download at a smaller size keeps: a conversion
/// carries one. The original keeps every track the file has.
public enum DownloadSound: Codable, Sendable, Hashable {
    /// The first of the person's languages the copy has sound in, as the
    /// player would choose it.
    case myLanguages
    /// Sound in this language (a tag, "es", "pt-BR"), whichever copy it
    /// comes from.
    case language(String)
}

/// One film or episode kept on the device, or on its way there.
///
/// Kept in the data folder with the others (`downloads.json`), never in
/// iCloud. The file's name is the download's own ID, never the title.
public struct Download: Codable, Sendable, Identifiable, Equatable {
    public enum State: Codable, Sendable, Equatable {
        /// Waiting for its turn.
        case queued
        case downloading
        /// Paused by the person; it waits until resumed.
        case paused
        /// No server holding it is online. It starts again by itself when
        /// one is.
        case waiting
        case done
        /// It cannot be downloaded, for the reason given; the person may
        /// try again.
        case failed(String)

        /// True while the download is still to finish by itself.
        public var isActive: Bool {
            switch self {
            case .queued, .downloading, .waiting: true
            case .paused, .done, .failed: false
            }
        }
    }

    public let id: UUID
    public let item: DownloadItem
    /// The title as it was when downloaded, for when the catalog no longer
    /// has it. Episodes: the show's title.
    public var title: String
    /// For an episode, which one ("S1, E3"); nil for a film.
    public var detail: String?
    /// The size the person asked for.
    public let quality: DownloadQuality
    /// The size being downloaded: the one asked for, or the original when
    /// the file is not larger than it. Set once a copy is chosen, or before
    /// when the file is known (`expect`).
    public var resolvedQuality: DownloadQuality?
    /// The sound a converted download keeps. Nil means
    /// `DownloadSound.myLanguages`, and is what lists saved before it read
    /// as.
    public var sound: DownloadSound?
    /// The language of the sound track a converted download keeps, as the
    /// server gives it, when the file had sound in more than one: what the
    /// list says. Nil for the original and for a file with one.
    public var soundLanguage: String?
    /// The copy it comes, or came, from.
    public var copyID: CopyID?
    /// For an episode in a file holding several: the history IDs of the
    /// other episodes in it, which the file covers too. Nil otherwise, and
    /// in lists saved before it existed.
    public var otherEpisodes: [MovieID]?
    public var mediaSourceID: String?
    /// The picture size of the file it comes from, when the server says:
    /// what tells which of a title's versions has the better picture. Nil
    /// in lists saved before a title could have several.
    public var sourceWidth: Int?
    public var sourceHeight: Int?
    /// The length of the film or of the file, when known.
    public var runtime: TimeInterval?
    public var state: State
    public var bytesWritten: Int64
    /// The size the file will have: the server's, or for a converted
    /// download, which has none, an estimate.
    public var expectedBytes: Int64?
    /// Whether `expectedBytes` is only an estimate.
    public var isEstimate: Bool
    /// The address a paused original download's resume data is for: it
    /// can only carry on from there.
    public var resumeAddress: String?
    /// The file's extension, once known.
    public var fileExtension: String?
    /// For a converted download: how many segments the server's conversion
    /// has, and how many are on the device. Nil for the original.
    public var segmentCount: Int?
    public var segmentsDone: Int?
    /// The subtitles kept beside the file, in the download's subtitles
    /// folder (`DownloadStore.subtitlesFolder`). For the original, those
    /// beside the video on the server (the file carries its own); for a
    /// converted download, every text stream. Nil until fetched, and in
    /// lists saved before subtitles were kept.
    public var subtitles: [SubtitleFile]?
    /// The copy `subtitles` were all fetched from. Nil while some are still
    /// to fetch: never asked for, or one of them did not come. A finished
    /// download without it gets them once its copy's server answers.
    public var subtitlesCopyID: CopyID?
    public let addedAt: Date
    public var finishedAt: Date?

    public init(
        item: DownloadItem, title: String, detail: String? = nil, quality: DownloadQuality, sound: DownloadSound? = nil,
        runtime: TimeInterval? = nil, id: UUID = UUID(), addedAt: Date = .now
    ) {
        self.id = id
        self.item = item
        self.title = title
        self.detail = detail
        self.quality = quality
        self.sound = sound == .myLanguages ? nil : sound
        self.runtime = runtime
        self.state = .queued
        self.bytesWritten = 0
        self.isEstimate = false
        self.addedAt = addedAt
    }

    public var isDone: Bool { state == .done }

    /// Every episode or film the file holds: its item's, then the other
    /// episodes of a file holding several.
    public var historyIDs: [MovieID] {
        [item.historyID] + (otherEpisodes ?? [])
    }

    /// True when the file holds the film or episode known by any of `ids`.
    public func covers(_ ids: [MovieID]) -> Bool {
        historyIDs.contains(where: ids.contains)
    }

    /// The copy it is coming from now. For an episode, the other episodes
    /// that copy's file holds are covered too.
    mutating func chose(_ copy: DownloadCopy) {
        copyID = copy.id
        mediaSourceID = copy.mediaSourceID
        sourceWidth = copy.video?.width
        sourceHeight = copy.video?.height
        cover(copy)
    }

    /// Notes what asking `copy` for it would give, before it starts: the
    /// size it comes out as, and for an episode the others in the file.
    public mutating func expect(_ copy: DownloadCopy) {
        resolvedQuality = copy.resolved(quality)
        cover(copy)
    }

    /// For an episode, notes the other episodes `copy`'s file holds, which
    /// downloading it brings too. A copy that does not say leaves it.
    public mutating func cover(_ copy: DownloadCopy) {
        if case let .episode(id, show) = item, !copy.episodeNumbers.isEmpty {
            let showID = id.episode?.show ?? show
            let others = copy.episodeNumbers.filter { $0 != id.episode?.number }.map { MovieID.episode($0, of: showID) }
            otherEpisodes = others.isEmpty ? nil : others
        }
    }

    /// How far it has come, from 0 to 1, when the size is known. An
    /// estimate never reaches 1 before the end.
    public var progress: Double? {
        if isDone { return 1 }
        if let segmentCount, let segmentsDone, segmentCount > 0 {
            // Joining the segments is the last step: never 1 before it.
            return min(Double(segmentsDone) / Double(segmentCount), 0.99)
        }
        guard let expectedBytes, expectedBytes > 0 else { return nil }
        let fraction = Double(bytesWritten) / Double(expectedBytes)
        return min(fraction, isEstimate ? 0.99 : 1)
    }

    /// The name of its file in the downloads folder.
    public var fileName: String {
        "\(id.uuidString).\(fileExtension ?? "video")"
    }

    // MARK: Changes of state

    /// The person paused it. Only a download that has not ended can be.
    public mutating func pause() {
        guard state.isActive else { return }
        state = .paused
    }

    /// The person resumed or retried it. A failed download starts again.
    public mutating func resume() {
        switch state {
        case .paused, .waiting: state = .queued
        case .failed:
            state = .queued
            bytesWritten = 0
            segmentsDone = nil
        case .queued, .downloading, .done: break
        }
    }

    /// Bytes arrived.
    public mutating func progressed(written: Int64, expected: Int64?) {
        guard state == .downloading else { return }
        bytesWritten = written
        if let expected, expected > 0 {
            expectedBytes = expected
            isEstimate = false
        }
    }

    public mutating func finished(at date: Date = .now) {
        guard state == .downloading || state == .queued else { return }
        state = .done
        finishedAt = date
        if bytesWritten > 0 { expectedBytes = bytesWritten }
        isEstimate = false
    }
}
