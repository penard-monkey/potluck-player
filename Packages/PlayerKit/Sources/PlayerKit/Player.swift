// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// The small interface every playback engine sits behind, so the engine can
/// change without touching the rest of the app.
///
/// An engine conforms to this protocol and keeps its own library (VLCKit,
/// MPVKit) out of the rest of the app. `PlayerEngine.makePlayer()` creates
/// one, and `PlayerView` shows its picture.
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

    /// Stops playing and lets go of the stream. `play` can be called again.
    func stop()

    /// The subtitles in the current stream. Empty until playback has started.
    var subtitleTracks: [PlayerTrack] { get }

    /// Shows the subtitle track with this `id`, or none when `id` is nil.
    func selectSubtitleTrack(_ id: PlayerTrack.ID?)
}

/// One selectable track in a stream. The `id` is the engine's own and only
/// means something to the player it came from.
public struct PlayerTrack: Sendable, Equatable, Identifiable {
    public let id: Int
    public let name: String
    public let isSelected: Bool

    public init(id: Int, name: String, isSelected: Bool) {
        self.id = id
        self.name = name
        self.isSelected = isSelected
    }
}
