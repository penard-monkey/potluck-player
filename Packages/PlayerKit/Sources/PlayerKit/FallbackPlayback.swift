// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// Plays the first of several versions of a film that the engine can play.
///
/// The app gives the file as it is on the server first and the server's
/// converted version second, so converting only happens when the engine
/// cannot play the file. A lost connection is not a reason to convert: it is
/// passed on, and the app carries on from another server's copy instead.
@MainActor
public final class FallbackPlayback {
    /// The player's events, without the failures that were answered by
    /// moving to the next version.
    public let events: AsyncStream<PlayerEvent>

    /// Which of the versions given to `play` is playing. Above zero means
    /// the engine could not play the file as it is.
    public private(set) var versionInUse = 0

    private let player: any Player
    private var versions: [URL] = []
    private var relay: Task<Void, Never>?

    public init(player: any Player) {
        self.player = player
        let (events, continuation) = AsyncStream<PlayerEvent>.makeStream()
        self.events = events
        let source = player.events
        relay = Task { [weak self] in
            for await event in source {
                guard let self else { break }
                if !self.movedToNextVersion(after: event) {
                    continuation.yield(event)
                }
            }
            continuation.finish()
        }
    }

    deinit {
        relay?.cancel()
    }

    /// Starts with the first of `versions`, from `position`.
    public func play(_ versions: [URL], from position: Duration) {
        guard let first = versions.first else { return }
        self.versions = versions
        versionInUse = 0
        player.play(first, from: position)
    }

    private func movedToNextVersion(after event: PlayerEvent) -> Bool {
        guard case let .failed(failure, position) = event,
              failure != .connectionLost,
              versionInUse + 1 < versions.count
        else { return false }
        versionInUse += 1
        player.play(versions[versionInUse], from: position)
        return true
    }
}
