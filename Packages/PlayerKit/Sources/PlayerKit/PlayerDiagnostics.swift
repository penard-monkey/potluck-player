// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

/// What an engine can say about the stream it is playing. For the test
/// screen and the engine comparison, not for the app's own screens.
public struct PlayerDiagnostics: Sendable, Equatable {
    public var duration: Duration?
    public var videoCodec: String?
    public var audioCodec: String?
    /// How the picture is decoded: the hardware decoder's name, or "software".
    public var videoDecoder: String?
    public var videoWidth: Int?
    public var videoHeight: Int?
    /// Frames decoded so far, when the engine counts them.
    public var decodedFrames: Int?
    /// Frames the engine dropped or showed late.
    public var droppedFrames: Int?
    /// How the picture is put on screen, in the engine's own words.
    public var videoOutput: String?
    /// Proof that sound is being decoded and played, in the engine's own
    /// words; nil when the engine plays no sound for this stream.
    public var audioOutput: String?

    public init() {}
}

/// A `Player` that can describe what it is playing.
@MainActor
public protocol DiagnosablePlayer: Player {
    var diagnostics: PlayerDiagnostics { get }
}
