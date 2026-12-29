// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if POTLUCK_MPV
import AVFoundation
import Foundation
import Synchronization

/// Which of the clocks the system tells of is one player's.
///
/// The system tells of every engine's clock, and a clock does not say whose
/// it is. The one of the entry before stops up to two seconds into the next
/// entry, and must not pause it. But a clock is left out only when it is
/// known to be another's: a start may be missed, or be told of before the
/// clock's rate says so, and a stop by the system must count all the same.
struct ClockOwner {
    /// The clocks heard of before this player was made: never its own, since
    /// mpv makes one only once it plays.
    private let others: [WeakClock]
    /// The last clock heard to start while this player was to play.
    private weak var own: AnyObject?

    init(others: [WeakClock]) { self.others = others }

    mutating func started(_ clock: AnyObject) {
        guard !isAnothers(clock) else { return }
        own = clock
    }

    /// Whether a stop of `clock` may be this player's. `isRunning` tells of
    /// the clock known to be its own: while that one runs, the sound has not
    /// stopped, whatever another does.
    func heeds(_ clock: AnyObject, isRunning: (AnyObject) -> Bool) -> Bool {
        guard !isAnothers(clock) else { return false }
        guard let own, own !== clock else { return true }
        return !isRunning(own)
    }

    private func isAnothers(_ clock: AnyObject) -> Bool {
        others.contains { $0.clock === clock }
    }
}

struct WeakClock: @unchecked Sendable {
    weak var clock: AnyObject?
}

/// Every clock heard of in this process, whatever was said of it.
final class ClocksHeard: Sendable {
    static let shared = ClocksHeard()

    private let clocks = Mutex<[WeakClock]>([])

    var all: [WeakClock] { clocks.withLock { $0.filter { $0.clock != nil } } }

    private init() {
        // Never taken away: this object lives as long as the process.
        _ = NotificationCenter.default.addObserver(
            forName: AVSampleBufferRenderSynchronizer.rateDidChangeNotification, object: nil, queue: nil
        ) { [self] note in
            guard let clock = note.object as? AVSampleBufferRenderSynchronizer else { return }
            let heard = WeakClock(clock: clock)
            clocks.withLock { clocks in
                clocks.removeAll { $0.clock == nil }
                if !clocks.contains(where: { $0.clock === heard.clock }) { clocks.append(heard) }
            }
        }
    }
}
#endif
