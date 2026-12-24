// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// The player's own volume, below the device's.
public enum PlayerVolume {
    /// What a volume does to the sound, as a factor of its amplitude. The
    /// volume is how loud it seems, 1 being the sound as it is: people hear
    /// 10 dB less as half as loud, so 0.5 is -10 dB, 0.25 is -20 dB and
    /// 0.1 is -33 dB. The engines' own scales are not used: mpv's and VLC's
    /// are cubic, whose 10% is -60 dB, silence in any room.
    public static func gain(_ volume: Double) -> Double {
        pow(min(max(volume, 0), 1), log2(10) / 2)
    }
}

/// Night mode: evens out how loud a film is, so that explosions come down
/// and dialogue stays clear. A compressor that works on the sound as it is
/// handed to the system, a block at a time: every channel gets the same
/// gain, so nothing moves about in the room.
///
/// The level is that of all channels together. Quiet sound is raised by 6
/// dB, dialogue (about -27 dB in a film) by some 2, and what is loud comes
/// down by three quarters of what it is over: -10 dB becomes about -20.
struct NightCompressor {
    /// In dB, from where sound is held down, and how softly that begins.
    static let threshold = -32.0
    static let knee = 12.0
    /// Four dB more in become one dB more out.
    static let slope = 1 - 1.0 / 4
    static let makeup = 6.0
    /// No peak leaves above this (-1 dB).
    static let ceiling: Float = 0.89

    /// The gain is worked out for this many samples of a channel at once.
    static let step = 32
    private static let window = 0.010
    private static let attack = 0.005
    private static let release = 0.400

    /// What the curve gives sound of this level, in dB.
    static func gain(atLevel level: Double) -> Double {
        let over = level - threshold
        if over <= -knee / 2 { return makeup }
        if over >= knee / 2 { return makeup - slope * over }
        return makeup - slope * (over + knee / 2) * (over + knee / 2) / (2 * knee)
    }

    private var power = 0.0
    /// In dB. Starts as if after loud sound: a film that opens with a bang
    /// is not let through.
    private var smoothed = -10.0
    /// The gain the last block ended on.
    private var last: Float?

    /// Evens out interleaved samples in place.
    mutating func process(_ samples: UnsafeMutableBufferPointer<Float>, channels: Int, sampleRate: Double) {
        guard channels > 0, sampleRate > 0 else { return }
        let frames = samples.count / channels
        guard frames > 0 else { return }
        let steps = (frames + Self.step - 1) / Self.step
        var gains = [Float](repeating: 1, count: steps)
        for index in 0 ..< steps {
            let first = index * Self.step
            let count = min(Self.step, frames - first)
            var sum: Float = 0
            var peak: Float = 0
            for sample in samples[first * channels ..< (first + count) * channels] {
                sum += sample * sample
                peak = max(peak, abs(sample))
            }
            let time = Double(count) / sampleRate
            power += (Double(sum) / Double(count) - power) * (1 - exp(-time / Self.window))
            let wanted = Self.gain(atLevel: 10 * log10(max(power, 1e-12)))
            smoothed += (wanted - smoothed) * (1 - exp(-time / (wanted < smoothed ? Self.attack : Self.release)))
            var gain = Float(pow(10, smoothed / 20))
            if peak * gain > Self.ceiling { gain = Self.ceiling / peak }
            gains[index] = gain
        }
        // Each step slides from the gain before it to its own, and is down
        // in time for a peak in the next one.
        var gain = last ?? gains[0]
        for index in 0 ..< steps {
            let first = index * Self.step
            let count = min(Self.step, frames - first)
            let target = index + 1 < steps ? min(gains[index], gains[index + 1]) : gains[index]
            let slide = (target - gain) / Float(count)
            for frame in first ..< first + count {
                gain += slide
                for channel in 0 ..< channels {
                    let sample = samples[frame * channels + channel] * gain
                    samples[frame * channels + channel] = min(max(sample, -1), 1)
                }
            }
            gain = target
        }
        last = gain
    }
}
