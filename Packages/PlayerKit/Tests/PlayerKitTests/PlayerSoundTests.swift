// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
@testable import PlayerKit
@testable import PlayerKitVLC
import Synchronization
import Testing

/// The volume's steps and what night mode makes of loud and quiet sound.
@Suite struct PlayerSoundTests {
    @Test func volumeIsHowLoudItSeems() {
        func decibels(_ volume: Double) -> Double { 20 * log10(PlayerVolume.gain(volume)) }
        #expect(PlayerVolume.gain(1) == 1)
        #expect(abs(decibels(0.5) + 10) < 0.1)
        #expect(abs(decibels(0.25) + 20) < 0.1)
        #expect(abs(decibels(0.1) + 33.2) < 0.1)
        #expect(PlayerVolume.gain(0) == 0)
        #expect(PlayerVolume.gain(3) == 1)
    }

    @Test func loudComesDownAndQuietComesUp() {
        // Settled levels, in dB of all channels together.
        let quiet = settled(-45), dialogue = settled(-27), loud = settled(-10)
        #expect(abs(quiet + 39) < 0.5)
        #expect(abs(dialogue + 25) < 1)
        #expect(abs(loud + 20.5) < 1)
    }

    @Test(arguments: [1, 2, 6]) func aBangIsHeldDownAtOnce(channels: Int) {
        var compressor = NightCompressor()
        _ = run(&compressor, level: -40, seconds: 3, channels: channels)
        let bang = run(&compressor, level: 0, seconds: 1, channels: channels)
        #expect(bang.map(abs).max()! <= 1)
        // 50 ms in, it is down for good.
        #expect(level(Array(bang[(2400 * channels)...]), channels: channels) < -15)
        // And quiet sound is back within two seconds.
        let after = run(&compressor, level: -40, seconds: 3, channels: channels)
        #expect(level(Array(after[(96000 * channels)...]), channels: channels) > -35)
    }

    @Test func theSizeOfTheBlocksIsNotHeard() {
        var one = NightCompressor(), many = NightCompressor()
        let whole = run(&one, level: -12, seconds: 1, channels: 2, block: 48000)
        let pieces = run(&many, level: -12, seconds: 1, channels: 2, block: 1037)
        #expect(abs(level(whole, channels: 2) - level(pieces, channels: 2)) < 0.2)
        // No clicks between blocks: no jump beyond the tone's own.
        let left = stride(from: 0, to: pieces.count, by: 2).map { pieces[$0] }
        let jump = zip(left.dropFirst(), left).map { abs($0 - $1) }.max()!
        #expect(jump < 0.03)
    }

    @Test func silenceStaysSilent() {
        var compressor = NightCompressor()
        var samples = [Float](repeating: 0, count: 9600)
        samples.withUnsafeMutableBufferPointer { compressor.process($0, channels: 2, sampleRate: 48000) }
        #expect(samples.allSatisfy { $0 == 0 })
    }

    private func settled(_ level: Double) -> Double {
        var compressor = NightCompressor()
        let samples = run(&compressor, level: level, seconds: 4, channels: 2)
        return self.level(Array(samples[(96000 * 2)...]), channels: 2)
    }

    /// A 440 Hz tone at `level` (of all channels together), evened out.
    private func run(
        _ compressor: inout NightCompressor, level: Double, seconds: Double, channels: Int, block: Int = 4800
    ) -> [Float] {
        let amplitude = pow(10, level / 20) * (2 / Double(channels)).squareRoot()
        var samples = [Float]()
        for frame in 0 ..< Int(48000 * seconds) {
            let value = Float(amplitude * sin(2 * .pi * 440 * Double(frame) / 48000))
            for _ in 0 ..< channels { samples.append(max(-1, min(1, value))) }
        }
        samples.withUnsafeMutableBufferPointer { all in
            for start in stride(from: 0, to: all.count, by: block * channels) {
                let part = UnsafeMutableBufferPointer(rebasing: all[start ..< min(all.count, start + block * channels)])
                compressor.process(part, channels: channels, sampleRate: 48000)
            }
        }
        return samples
    }

    private func level(_ samples: [Float], channels: Int) -> Double {
        10 * log10(samples.reduce(0) { $0 + Double($1 * $1) } / Double(samples.count / channels))
    }
}

// Inside EngineTrackTests, so that no other engine plays meanwhile: mpv's
// sound is measured for the whole process.
extension EngineTrackTests {
    /// What mpv hands to the system, and VLC writes to a file, at each
    /// setting: the levels, and that they last through a seek, a change of
    /// track and another stream.
    @MainActor
    @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["POTLUCK_DEV_SERVERS"] != "1"))
    struct SoundTests {
        private let file = Bundle.module.url(forResource: "Resources/languages-and-chapters", withExtension: "mkv")!

        private final class Meter: Sendable {
            private let readings = Mutex<[MPVSound.Reading]>([])
            init() { MPVSound.shared.measure { [self] reading in readings.withLock { $0.append(reading) } } }
            func forget() { readings.withLock { $0 = [] } }
            /// The mean of what was heard since, silence and all.
            var level: Double? {
                let all = readings.withLock { $0 }
                guard !all.isEmpty else { return nil }
                return all.map(\.level).sorted()[all.count / 2]
            }
            var isNight: Bool { readings.withLock { !$0.isEmpty && $0.allSatisfy(\.isNight) } }
        }

        @Test func mpvKeepsVolumeAndNightModeThroughSeeksTracksAndStreams() async throws {
            let player = try #require(PlayerEngine.mpv.makePlayer())
            let meter = Meter()
            defer {
                player.stop()
                player.setVolume(1)
                player.setNightMode(false)
                MPVSound.shared.measure(nil)
            }
            let listener = EventListener(player)
            func heard(_ change: () async -> Void) async throws -> Double {
                listener.forget()
                meter.forget()
                await change()
                #expect(await listener.waits(seconds: 10, for: EventListener.isPosition))
                try await Task.sleep(for: .milliseconds(400))
                return try #require(meter.level)
            }
            let plain = try await heard { player.play(file, from: .zero) }
            player.setVolume(0.25)
            let quiet = try await heard { await player.seek(to: .seconds(1)) }
            #expect(abs(quiet - plain + 20) < 1, "\(plain) then \(quiet)")
            player.setNightMode(true)
            let night = try await heard { await player.seek(to: .zero) }
            #expect(meter.isNight)
            let expected = plain - 20 + NightCompressor.gain(atLevel: plain)
            #expect(abs(night - expected) < 1.5, "\(night), not \(expected)")
            let spanish = try await heard {
                player.selectAudioTrack(player.audioTracks.last!.id)
                await player.seek(to: .seconds(1))
            }
            #expect(meter.isNight)
            #expect(spanish < plain - 15)
            let again = try await heard { player.play(file, from: .zero) }
            #expect(meter.isNight)
            #expect(abs(again - night) < 1.5)
            #expect(player.volume == 0.25)
            #expect(player.nightMode)
        }

        @Test func nightModeIsHeardAtOnceWithoutLosingThePlace() async throws {
            let player = try #require(PlayerEngine.mpv.makePlayer())
            let meter = Meter()
            defer {
                player.stop()
                player.setNightMode(false)
                MPVSound.shared.measure(nil)
            }
            let listener = EventListener(player)
            player.play(file, from: .zero)
            #expect(await listener.waits(seconds: 10, for: EventListener.isPosition))
            try await Task.sleep(for: .milliseconds(500))
            // The whole four-second file is queued by now, or nearly.
            meter.forget()
            let before = player.position
            player.setNightMode(true)
            try await Task.sleep(for: .milliseconds(400))
            #expect(meter.isNight)
            #expect(player.position >= before)
            #expect(player.position < before + .seconds(1))
            #expect(await listener.waits(seconds: 10) { $0 == .ended })
        }

        @Test func vlcKeepsTheVolume() async throws {
            VLCEngine.install()
            let player = try #require(PlayerEngine.vlc.makePlayer())
            defer { player.stop() }
            player.setVolume(0.25)
            let listener = EventListener(player)
            // VLC's scale is cubic: 46% of it is -20 dB.
            for start in [0, 1] {
                listener.forget()
                player.play(file, from: .seconds(start))
                #expect(await listener.waits(seconds: 10, for: EventListener.isPosition))
                await player.seek(to: .seconds(2))
                player.selectAudioTrack(try #require(player.audioTracks.last).id)
                try await Task.sleep(for: .milliseconds(400))
                #expect((player as? VLCPlayer)?.volumeInUse == 46)
            }
            #expect(player.volume == 0.25)
            #expect(!player.offersNightMode)
        }
    }
}
