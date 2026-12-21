// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import HealthChecks
import Merging
import Remotes

/// A copy a download can come from.
public struct DownloadCopy: Sendable, Equatable {
    public let id: CopyID
    public let mediaSourceID: String?
    public let video: VideoInfo?
    public let sizeInBytes: Int64?
    public let container: String?
    public let runtime: TimeInterval?
    /// False while its server is reconnecting (`RemoteHealth.reconnecting`):
    /// still a copy to try, after those whose server answers.
    public var isAnswering = true
    /// For an episode's copy, every episode its file holds; more than one
    /// for a file holding several. Empty for a film or when unknown.
    public var episodeNumbers: [EpisodeNumber] = []

    public init(id: CopyID, mediaSourceID: String?, video: VideoInfo?, sizeInBytes: Int64?, container: String?, runtime: TimeInterval?) {
        self.id = id
        self.mediaSourceID = mediaSourceID
        self.video = video
        self.sizeInBytes = sizeInBytes
        self.container = container
        self.runtime = runtime
    }

    public init(_ copy: MovieCopy) {
        let source = copy.sources.first
        self.init(id: copy.id, mediaSourceID: source?.id, video: source?.video, sizeInBytes: source?.sizeInBytes, container: source?.container, runtime: copy.runtime)
    }

    public init(_ copy: EpisodeCopy) {
        let source = copy.sources.first
        self.init(id: copy.id, mediaSourceID: source?.id, video: source?.video, sizeInBytes: source?.sizeInBytes, container: source?.container, runtime: copy.runtime)
        episodeNumbers = copy.numbers
    }

    /// The size a download of this copy at `quality` is made at: the
    /// original when the file is no heavier than the size asked for.
    public func resolved(_ quality: DownloadQuality) -> DownloadQuality {
        quality.resolved(for: video, sizeInBytes: sizeInBytes, runtime: runtime)
    }

    /// The address of the file as it is, from `connection` (which must be
    /// to the copy's remote), and its extension. The address carries the
    /// token and must not be logged.
    public func originalRequest(from connection: RemoteConnection) -> (url: URL, fileExtension: String)? {
        guard let url = connection.directStreamURL(itemID: id.itemID, mediaSourceID: mediaSourceID ?? id.itemID) else { return nil }
        return (url, Self.fileExtension(of: container))
    }

    /// The address of the server's conversion of this copy at a size, as
    /// HLS. It carries the token and must not be logged.
    /// `audioStreamIndex` is the sound stream to keep; nil leaves it to
    /// the server, which takes the file's default.
    public func convertedRequest(
        at quality: DownloadQuality, from connection: RemoteConnection, playSessionID: String, audioStreamIndex: Int? = nil
    ) -> URL? {
        guard let conversion = quality.conversion else { return nil }
        return connection.hlsStreamURL(
            itemID: id.itemID, mediaSourceID: mediaSourceID ?? id.itemID, conversion: conversion, playSessionID: playSessionID,
            audioStreamIndex: audioStreamIndex, segmentLength: RemoteConnection.downloadSegmentLength
        )
    }

    /// The most a conversion at `quality` can weigh: the bitrate for the
    /// length, and never more than the file.
    public func estimate(at quality: DownloadQuality) -> Int64? {
        guard let conversion = quality.conversion, let runtime else { return sizeInBytes }
        let estimate = Int64(runtime * Double(conversion.bytesPerSecond))
        return sizeInBytes.map { min($0, estimate) } ?? estimate
    }

    /// The extension a file keeps, from the server's container. The server
    /// may give several ("mov,mp4,m4a"); the first is used.
    static func fileExtension(of container: String?) -> String {
        let first = container?.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        let allowed = first.allSatisfy { $0.isLetter || $0.isNumber }
        return !first.isEmpty && first.count <= 5 && allowed ? first : "video"
    }
}

/// Where the downloader finds copies and connections. The app's comes from
/// the merged library; tests stand in for it.
public protocol DownloadSources: Sendable {
    /// The copies of `item` that can be downloaded now, nearest first, after
    /// checking their remotes again.
    func copies(of item: DownloadItem) async -> [DownloadCopy]
    /// A connection to `remote` at the address in use.
    func connection(for remote: RemoteID) async throws -> RemoteConnection
    /// Something changed that may bring a server back.
    func changes() async -> AsyncStream<Void>
}

/// The app's sources: the merged library, the remotes' health, and the
/// store's connections at the address in use.
public struct LibrarySources: DownloadSources {
    private let library: MergedLibrary
    private let store: RemoteStore
    private let health: HealthMonitor

    public init(library: MergedLibrary, store: RemoteStore, health: HealthMonitor) {
        self.library = library
        self.store = store
        self.health = health
    }

    public func copies(of item: DownloadItem) async -> [DownloadCopy] {
        switch item {
        case let .film(id):
            guard let movie = await library.entry(for: id)?.movie else { return [] }
            let snapshot = await health.check(Array(movie.remoteIDs))
            return Self.copies(CopyChooser.ranked(movie.copies, health: snapshot), DownloadCopy.init, health: snapshot)
        case let .episode(id, show):
            guard let episode = await library.show(for: show)?.show.episode(for: id) else { return [] }
            let snapshot = await health.check(Array(episode.remoteIDs))
            return Self.copies(CopyChooser.ranked(episode.copies, health: snapshot), DownloadCopy.init, health: snapshot)
        }
    }

    /// The copies in the chooser's order (answering servers first, then
    /// those reconnecting), each saying whether its server answers.
    static func copies<Copy: CatalogCopy>(
        _ ranked: [Copy], _ make: (Copy) -> DownloadCopy, health: HealthSnapshot
    ) -> [DownloadCopy] {
        ranked.map { copy in
            var download = make(copy)
            if case .reconnecting = health[copy.remoteID] { download.isAnswering = false }
            return download
        }
    }

    public func connection(for remote: RemoteID) async throws -> RemoteConnection {
        try await store.connection(for: remote)
    }

    public func changes() async -> AsyncStream<Void> {
        let updates = await health.updates()
        return AsyncStream { continuation in
            let task = Task {
                for await _ in updates { continuation.yield() }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
