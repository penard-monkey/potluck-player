// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging

/// Several downloads asked for in one go, worked out before anything is
/// queued, so the person can be told how many and how much: a season's or a
/// show's episodes (`EpisodeBatch`), a collection's films (`FilmBatch`), or what
/// a playlist plays (`PlaylistBatch`).
public protocol DownloadBatch: Sendable {
    var quality: DownloadQuality { get }
    /// What it adds, in the order to queue it.
    var downloads: [Download] { get }
    /// Titles chosen that need nothing: downloaded or on their way.
    var alreadyThere: Int { get }
    /// The estimated size of everything planned, counting what is known.
    var estimatedBytes: Int64 { get }
    /// How many planned titles have no size to go by.
    var unknownSizes: Int { get }
    /// How many have no copy online now, and will wait for one.
    var waitingCount: Int { get }
}

extension DownloadBatch {
    /// How many downloads it adds.
    public var count: Int { downloads.count }
    public var isEmpty: Bool { downloads.isEmpty }

    /// True when the estimate is more than `available` bytes.
    public func exceeds(available: Int64?) -> Bool {
        guard let available else { return false }
        return estimatedBytes > available
    }
}

extension EpisodeBatch: DownloadBatch {}

/// The downloads a collection's films ask for, in the order given. A film
/// already downloaded or on its way is skipped. One with no copy online is
/// planned all the same, and waits until a server holding it answers.
public struct FilmBatch: DownloadBatch {
    public let quality: DownloadQuality
    public let downloads: [Download]
    public let alreadyThere: Int
    public let estimatedBytes: Int64
    public let unknownSizes: Int
    public let waitingCount: Int

    /// `existing` is every download on the device.
    public init(_ films: [LibraryEntry], at quality: DownloadQuality, existing: [Download], now: Date = .now) {
        self.quality = quality
        var covered = Set(existing.flatMap(\.historyIDs))
        var downloads: [Download] = []
        var alreadyThere = 0, unknown = 0, waiting = 0
        var bytes: Int64 = 0
        for (index, film) in films.enumerated() {
            let ids = film.movie.allIDs
            if ids.contains(where: covered.contains) {
                alreadyThere += 1
                continue
            }
            covered.formUnion(ids)
            let copy = film.nearestCopy ?? film.movie.copies.first
            downloads.append(Download(
                item: .film(film.id), title: film.movie.title, quality: quality,
                runtime: copy?.runtime ?? film.movie.runtime,
                // A moment apart, so the list keeps their order.
                addedAt: now.addingTimeInterval(Double(index) / 1000)
            ))
            if film.nearestCopy == nil { waiting += 1 }
            let source = copy.map(DownloadCopy.init)
            if let estimate = source.flatMap({ $0.estimate(at: $0.resolved(quality)) }) {
                bytes += estimate
            } else {
                unknown += 1
            }
        }
        self.downloads = downloads
        self.alreadyThere = alreadyThere
        estimatedBytes = bytes
        unknownSizes = unknown
        waitingCount = waiting
    }
}
