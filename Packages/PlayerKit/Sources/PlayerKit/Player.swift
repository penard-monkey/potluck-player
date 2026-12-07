// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// The small interface every playback engine sits behind, so the engine can
/// change without touching the rest of the app.
///
/// There is no engine yet. An engine conforms to this protocol and keeps its
/// own library (VLCKit, MPVKit) out of the rest of the app.
@MainActor
public protocol Player: AnyObject {
    /// Position reports and the ended and failed events, in order.
    ///
    /// The stream has one consumer. It finishes when the player is torn down.
    var events: AsyncStream<PlayerEvent> { get }

    /// The last known position in the current stream.
    var position: Duration { get }

    /// Starts playing `url` from `position`, replacing whatever was playing.
    func play(_ url: URL, from position: Duration)

    /// Carries on after `pause()`. Does nothing when nothing is loaded.
    func resume()

    func pause()

    /// Moves to `position`. Returns once the engine has accepted the seek; the
    /// new position then arrives as a `PlayerEvent.position`.
    func seek(to position: Duration) async
}
