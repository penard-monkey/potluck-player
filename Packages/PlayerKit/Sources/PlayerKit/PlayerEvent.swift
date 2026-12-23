// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

/// What a `Player` reports while it plays.
public enum PlayerEvent: Sendable, Equatable {
    /// The stream has opened: its tracks and chapters can be read. Sent once
    /// for each stream given to `play`, before its first position.
    case tracksLoaded

    /// The position moved, through playback or a seek. Sent about once a
    /// second while playing.
    case position(Duration)

    /// Something other than the app stopped the playback where it is: the
    /// system, when headphones are unplugged or a call takes the sound. The
    /// player counts as paused from here on, and `resume()` plays on.
    case paused

    /// Something other than the app made it play again, such as an AirPlay
    /// device's own remote.
    case resumed

    /// The stream played to its end.
    case ended

    /// Playback stopped and cannot carry on from this stream. `position` is
    /// the last one reached, so playback can continue from another copy.
    case failed(PlayerFailure, position: Duration)
}

/// Why playback failed.
public enum PlayerFailure: Error, Sendable, Equatable {
    /// The server stopped responding or the connection dropped.
    case connectionLost

    /// The engine cannot play this stream.
    case unsupportedMedia

    /// Anything else, with the engine's own description.
    case engine(String)
}
