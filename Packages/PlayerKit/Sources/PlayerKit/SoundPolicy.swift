// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

/// What the system says of the sound while something plays.
public enum SoundEvent: Sendable, Equatable {
    /// What the sound went to is gone: headphones unplugged, or out of
    /// reach. Not said of an AirPlay device, which has its own hand-back.
    case outputLost
    /// Something else took the sound: a call, Siri, an alarm, another app.
    case interrupted
    /// It gave the sound back. `mayResume`: the system says to play on.
    case interruptionEnded(mayResume: Bool)
}

/// What playback does about a `SoundEvent`. It pauses when the sound is
/// lost or taken, and plays on by itself only after an interruption that
/// paused it, when the system says so and the person has not used play or
/// pause since. Unplugged headphones never play on by themselves.
public struct SoundPolicy: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case pause
        case resume
    }

    private var resumesAfterInterruption = false

    public init() {}

    /// `isPlaying`: whether it plays, or is about to. `mayPlay`: whether it
    /// may start where the app is now (not a picture in the background).
    public mutating func action(for event: SoundEvent, isPlaying: Bool, mayPlay: Bool) -> Action? {
        switch event {
        case .outputLost:
            resumesAfterInterruption = false
            return isPlaying ? .pause : nil
        case .interrupted:
            // Said twice, the second finds it paused by the first.
            if isPlaying { resumesAfterInterruption = true }
            return isPlaying ? .pause : nil
        case let .interruptionEnded(mayResume):
            defer { resumesAfterInterruption = false }
            return resumesAfterInterruption && mayResume && mayPlay && !isPlaying ? .resume : nil
        }
    }

    /// The person played or paused by hand: that stands.
    public mutating func personChose() {
        resumesAfterInterruption = false
    }
}
