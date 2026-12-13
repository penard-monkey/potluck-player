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
    }

    /// What a download of this copy at `quality` fetches, from `connection`
    /// (which must be to the copy's remote): the address, which carries the
    /// token and must not be logged, the file's extension, and when the
    /// server will not say, an estimate of its size.
    public func request(at quality: DownloadQuality, from connection: RemoteConnection, playSessionID: String = UUID().uuidString)
        -> (url: URL, fileExtension: String, estimate: Int64?)?
    {
        let itemID = id.itemID
        let sourceID = mediaSourceID ?? itemID
        guard let conversion = quality.resolved(for: video).conversion else {
            guard let url = connection.directStreamURL(itemID: itemID, mediaSourceID: sourceID) else { return nil }
            return (url, Self.fileExtension(of: container), nil)
        }
        let query: [(String, String?)] = [
            ("MediaSourceId", sourceID),
            ("PlaySessionId", playSessionID),
            ("Static", "false"),
            ("VideoCodec", "h264"),
            ("AudioCodec", "aac"),
            ("MaxWidth", String(conversion.maxWidth)),
            ("MaxHeight", String(conversion.maxHeight)),
            ("VideoBitrate", String(conversion.videoBitrate)),
            ("AudioBitrate", String(conversion.audioBitrate)),
            ("MaxAudioChannels", String(conversion.audioChannels)),
            ("AllowVideoStreamCopy", "true"),
            ("AllowAudioStreamCopy", "true"),
        ]
        let container = DownloadQuality.Conversion.container
        guard let url = connection.convertedStreamURL(itemID: itemID, container: container, query: query) else { return nil }
        // The most it can be; the file is never larger than the original.
        var estimate = runtime.map { Int64($0 * Double(conversion.bytesPerSecond)) }
        if let estimate0 = estimate, let sizeInBytes { estimate = min(estimate0, sizeInBytes) }
        return (url, container, estimate)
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
            return CopyChooser.ranked(movie.copies, health: snapshot).map(DownloadCopy.init)
        case let .episode(id, show):
            guard let episode = await library.show(for: show)?.show.episode(for: id) else { return [] }
            let snapshot = await health.check(Array(episode.remoteIDs))
            return CopyChooser.ranked(episode.copies, health: snapshot).map(DownloadCopy.init)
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
