// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes

/// How fast one attempt at a download is coming in, from the bytes as they
/// arrive: an original's as the session writes them, a conversion's from
/// every segment on its way, not only once a segment is whole.
///
/// The speed is over the last few seconds (`window`), not since the start,
/// so a slowdown or a stall shows at once. It is live state only: never
/// saved with the list. The times are given by the caller, so tests set
/// the clock instead of waiting.
public struct TransferMeter: Sendable {
    /// The speed is the bytes that arrived over this long.
    public static let window: Duration = .seconds(8)
    /// No bytes for this long and the download counts as stalled.
    public static let stallAfter: Duration = .seconds(15)
    /// Arrivals closer than this share one sample.
    static let resolution: Duration = .milliseconds(250)

    public let startedAt: ContinuousClock.Instant
    /// Every byte this attempt received.
    public private(set) var received: Int64 = 0
    /// When the last bytes came; nil before the first.
    public private(set) var lastArrival: ContinuousClock.Instant?
    private var samples: [(at: ContinuousClock.Instant, bytes: Int64)] = []

    public init(startedAt: ContinuousClock.Instant) {
        self.startedAt = startedAt
    }

    /// Bytes arrived at `now`.
    public mutating func add(_ bytes: Int64, at now: ContinuousClock.Instant) {
        guard bytes > 0 else { return }
        received += bytes
        lastArrival = now
        if let last = samples.last, now - last.at < Self.resolution {
            samples[samples.count - 1].bytes += bytes
        } else {
            samples.append((now, bytes))
        }
        let oldest = now - Self.window
        if let first = samples.firstIndex(where: { $0.at > oldest }), first > 0 {
            samples.removeFirst(first)
        }
    }

    /// Bytes a second over the last `window`, or since the start when that
    /// is shorter. Nil in the first second, too soon to say.
    public func bytesPerSecond(at now: ContinuousClock.Instant) -> Double? {
        let span = min(Self.window, now - startedAt)
        guard span >= .seconds(1) else { return nil }
        let oldest = now - Self.window
        let bytes = samples.reduce(Int64(0)) { $0 + ($1.at > oldest ? $1.bytes : 0) }
        return Double(bytes) / span.seconds
    }

    /// How long since bytes last came, or since the start when none have.
    public func quietFor(at now: ContinuousClock.Instant) -> Duration {
        max(now - (lastArrival ?? startedAt), .zero)
    }

    /// True when nothing has come for `stallAfter`.
    public func isStalled(at now: ContinuousClock.Instant) -> Bool {
        quietFor(at: now) >= Self.stallAfter
    }

    /// Bytes a second since the start, for the log.
    public func average(at now: ContinuousClock.Instant) -> Double {
        Double(received) / max((now - startedAt).seconds, 0.001)
    }

    /// Where the meter stands at `now`, for the screens.
    public func speed(at now: ContinuousClock.Instant) -> DownloadSpeed {
        let quiet = quietFor(at: now)
        return DownloadSpeed(
            bytesPerSecond: bytesPerSecond(at: now),
            stalledFor: quiet >= Self.stallAfter ? quiet : nil
        )
    }
}

/// A download's speed as the screens show it.
public struct DownloadSpeed: Sendable, Equatable {
    /// Bytes a second over the last few seconds; nil when too soon to say.
    public var bytesPerSecond: Double?
    /// How long nothing has come, once that is long enough to count as
    /// stalled; nil while bytes are coming.
    public var stalledFor: Duration?

    public init(bytesPerSecond: Double?, stalledFor: Duration? = nil) {
        self.bytesPerSecond = bytesPerSecond
        self.stalledFor = stalledFor
    }

    public var isStalled: Bool { stalledFor != nil }

    /// The seconds `download` still needs at this speed: what is left of
    /// its size (an estimate for a conversion) over the speed. Nil when
    /// stalled, too slow to say, or the size is not known.
    public func secondsLeft(for download: Download) -> TimeInterval? {
        guard !isStalled, let rate = bytesPerSecond, rate >= 1,
              let expected = download.expectedBytes, expected > 0
        else { return nil }
        let left = max(expected - download.bytesWritten, 0)
        return Double(left) / rate
    }

    /// The speeds of several downloads together: the sum of those known.
    public static func total(_ speeds: some Sequence<DownloadSpeed>) -> Double? {
        let known = speeds.compactMap(\.bytesPerSecond)
        return known.isEmpty ? nil : known.reduce(0, +)
    }
}
