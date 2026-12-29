// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if DEBUG
import AVFoundation
import Foundation
import Synchronization

/// Stops the sound the way the system does when headphones are unplugged or
/// a call comes in, for a simulator and tests, which have neither: the
/// clock the engine plays on is set to zero from outside, without asking
/// the engine or the app. For mpv that clock is the
/// `AVSampleBufferRenderSynchronizer` it plays its sound through; for
/// AVPlayer, the player itself. Debug builds only.
public final class SystemPauseRehearsal: Sendable {
    public static let shared = SystemPauseRehearsal()

    private struct Clock: @unchecked Sendable {
        weak var synchronizer: AVSampleBufferRenderSynchronizer?
    }

    private let clocks = Mutex<[Clock]>([])
    private let told = Mutex<[String]>([])

    /// What the system told of the clocks since this was last asked, in
    /// order: each clock's number and the rate it had at that moment. For a
    /// test to say when it fails on a machine out of reach.
    public func whatWasTold() -> String {
        told.withLock { told in
            defer { told = [] }
            return told.joined(separator: ", ")
        }
    }

    private init() {}

    /// Starts noting the clocks engines play on. Before anything plays.
    public func prepare() {
        _ = Self.observer
    }

    /// The system tells of every change of a clock's rate, whoever made it.
    private nonisolated(unsafe) static let observer: any NSObjectProtocol =
        NotificationCenter.default.addObserver(
            forName: AVSampleBufferRenderSynchronizer.rateDidChangeNotification, object: nil, queue: nil
        ) { note in
            guard let synchronizer = note.object as? AVSampleBufferRenderSynchronizer else { return }
            let clock = Clock(synchronizer: synchronizer)
            let number = UInt(bitPattern: ObjectIdentifier(synchronizer).hashValue) % 9973
            let rate = synchronizer.rate
            shared.told.withLock { $0.append("clock \(number) at \(rate)") }
            shared.clocks.withLock { clocks in
                clocks.removeAll { $0.synchronizer == nil }
                if !clocks.contains(where: { $0.synchronizer === clock.synchronizer }) { clocks.append(clock) }
            }
        }

    /// Stops whatever plays, on either kind of clock. How many were stopped.
    @MainActor @discardableResult
    public func stopTheSound() -> Int {
        stopClocks() + (stopAVPlayer() ? 1 : 0)
    }

    /// Stops every engine's clock that runs. How many were stopped.
    @MainActor @discardableResult
    public func stopClocks() -> Int {
        let running = clocks.withLock { $0 }.compactMap(\.synchronizer).filter { $0.rate != 0 }
        for clock in running { clock.rate = 0 }
        return running.count
    }

    /// Pauses AVPlayer from outside. False when it was not playing.
    @MainActor @discardableResult
    public func stopAVPlayer() -> Bool {
        #if os(tvOS)
        return false
        #else
        guard AirPlay.shared.player.rate != 0 else { return false }
        AirPlay.shared.player.pause()
        return true
        #endif
    }

    #if !os(tvOS)
    /// Starts AVPlayer from outside, as an AirPlay device's remote does.
    @MainActor
    public func startAVPlayer() {
        AirPlay.shared.player.play()
    }
    #endif
}
#endif
