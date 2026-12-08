// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import AVFoundation
import Foundation

/// A stand-in engine on Apple's own player, so the app can be built before
/// the real engines (VLCKit, MPVKit) are merged. It plays what Apple's player
/// plays (MP4, MOV with H.264 or HEVC) and reports anything else as
/// `unsupportedMedia`. To be removed once the app uses the real engines.
@MainActor
public final class AVFoundationPlayer: Player {
    public let events: AsyncStream<PlayerEvent>
    public private(set) var position: Duration = .zero

    let player = AVPlayer()
    private let continuation: AsyncStream<PlayerEvent>.Continuation
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var notifications: [any NSObjectProtocol] = []
    /// Counts streams, so a late report from an earlier one is ignored.
    private var generation = 0
    private var wasReady = false
    private var isOver = false

    public init() {
        (events, continuation) = AsyncStream.makeStream(of: PlayerEvent.self)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.moved(to: time) }
        }
    }

    deinit {
        continuation.finish()
    }

    public func play(_ url: URL, from position: Duration) {
        letGoOfItem()
        generation += 1
        let generation = generation
        wasReady = false
        isOver = false
        self.position = position

        let item = AVPlayerItem(url: url)
        // Keep the buffer short: a film is not downloaded whole ahead of
        // time, so a server that drops is noticed.
        item.preferredForwardBufferDuration = 30

        statusObservation = item.observe(\.status) { [weak self] item, _ in
            let status = item.status
            let error = item.error as NSError?
            Task { @MainActor in self?.statusChanged(to: status, error: error, generation: generation) }
        }
        let center = NotificationCenter.default
        notifications = [
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.ended(generation: generation) }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                MainActor.assumeIsolated { self?.failed(with: error, generation: generation) }
            },
        ]

        player.replaceCurrentItem(with: item)
        if position > .zero {
            player.seek(to: Self.time(position), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.play()
    }

    public func resume() {
        guard player.currentItem != nil, !isOver else { return }
        player.play()
    }

    public func pause() {
        player.pause()
    }

    public func seek(to position: Duration) async {
        guard player.currentItem != nil, !isOver else { return }
        let generation = generation
        await player.seek(to: Self.time(position), toleranceBefore: .zero, toleranceAfter: .zero)
        guard generation == self.generation else { return }
        self.position = position
        continuation.yield(.position(position))
    }

    /// Stops playing and lets go of the stream. `play` can be called again.
    public func stop() {
        generation += 1
        letGoOfItem()
    }

    // MARK: What the player reports

    private func moved(to time: CMTime) {
        guard time.isNumeric, wasReady, !isOver, player.currentItem != nil else { return }
        position = .seconds(max(0, time.seconds))
        continuation.yield(.position(position))
    }

    private func statusChanged(to status: AVPlayerItem.Status, error: NSError?, generation: Int) {
        guard generation == self.generation else { return }
        switch status {
        case .readyToPlay:
            wasReady = true
        case .failed:
            failed(with: error, generation: generation)
        default:
            break
        }
    }

    private func ended(generation: Int) {
        guard generation == self.generation, !isOver else { return }
        isOver = true
        continuation.yield(.ended)
    }

    private func failed(with error: NSError?, generation: Int) {
        guard generation == self.generation, !isOver else { return }
        isOver = true
        let current = player.currentTime()
        if wasReady, current.isNumeric { position = .seconds(max(0, current.seconds)) }
        continuation.yield(.failed(Self.failure(from: error, wasReady: wasReady), position: position))
        letGoOfItem()
    }

    private func letGoOfItem() {
        statusObservation?.invalidate()
        statusObservation = nil
        for observer in notifications { NotificationCenter.default.removeObserver(observer) }
        notifications = []
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    // MARK: Helpers

    private static func time(_ position: Duration) -> CMTime {
        let (seconds, attoseconds) = position.components
        return CMTime(seconds: Double(seconds) + Double(attoseconds) / 1e18, preferredTimescale: 600)
    }

    /// Network errors mean the server went away; a stream that never became
    /// ready is one Apple's player cannot play.
    private static func failure(from error: NSError?, wasReady: Bool) -> PlayerFailure {
        var chain: [NSError] = []
        var next = error
        while let current = next, chain.count < 5 {
            chain.append(current)
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let dropped: Set<Int> = [
            NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
            NSURLErrorNotConnectedToInternet, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
        ]
        if chain.contains(where: { $0.domain == NSURLErrorDomain && dropped.contains($0.code) }) {
            return .connectionLost
        }
        if !wasReady { return .unsupportedMedia }
        return .engine(error?.localizedDescription ?? "Playback failed")
    }
}
