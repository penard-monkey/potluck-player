// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if POTLUCK_MPV
import AVFoundation
import ObjectiveC
import os
import Synchronization

/// The volume and night mode of what mpv plays.
///
/// MPVKit's FFmpeg is built with a short list of filters, and none evens
/// out loudness (no `dynaudnorm`, `loudnorm` or `acompressor`); mpv has
/// none of its own. mpv's `volume` works before two seconds of sound that
/// are already queued. So both are done where mpv hands its sound to the
/// system: every block goes through
/// `AVSampleBufferAudioRenderer.enqueue(_:)`, a class only mpv uses in this
/// app, and that method is wrapped. The volume is the renderer's own, which
/// acts at once; night mode changes the samples on their way.
///
/// The settings are the process's, not one player's: a renderer does not
/// say which mpv it belongs to. The app has one sound setting, and at most
/// one player that is heard.
final class MPVSound: Sendable {
    static let shared = MPVSound()

    /// What a block of sound was like as it left, for tests.
    struct Reading: Sendable {
        /// Of all channels together, in dB, with the volume.
        let level: Double
        let duration: Double
        let isNight: Bool
    }

    private struct State {
        var gain: Float = 1
        var isNight = false
        var stages: [WeakStage] = []
        var meter: (@Sendable (Reading) -> Void)?
    }

    /// What goes with one renderer, for as long as it lives. Only touched
    /// on the queue mpv feeds the renderer on, but for the renderer.
    private final class Stage: @unchecked Sendable {
        weak var renderer: AVSampleBufferAudioRenderer?
        var compressor: NightCompressor?
        var saidUnknown = false

        init(_ renderer: AVSampleBufferAudioRenderer) { self.renderer = renderer }
    }

    private struct WeakStage { weak var stage: Stage? }

    private let state = Mutex(State())
    private nonisolated(unsafe) static var stageKey: UInt8 = 0
    private static let logger = Logger(subsystem: "com.penard.potluckplayer", category: "mpv")

    private init() { wrapEnqueue() }

    func setGain(_ gain: Double) {
        let stages = state.withLock { state in
            state.gain = Float(gain)
            state.stages.removeAll { $0.stage == nil }
            return state.stages.compactMap(\.stage)
        }
        for stage in stages { stage.renderer?.volume = Float(gain) }
    }

    func setNightMode(_ isOn: Bool) {
        state.withLock { $0.isNight = isOn }
    }

    /// Hands every block's reading to `meter`, on mpv's queue. For tests.
    func measure(_ meter: (@Sendable (Reading) -> Void)?) {
        state.withLock { $0.meter = meter }
    }

    private func wrapEnqueue() {
        let selector = NSSelectorFromString("enqueueSampleBuffer:")
        guard let method = class_getInstanceMethod(AVSampleBufferAudioRenderer.self, selector) else {
            Self.logger.error("No way to change mpv's sound: volume and night mode do nothing")
            return
        }
        typealias Enqueue = @convention(c) (AnyObject, Selector, CMSampleBuffer) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Enqueue.self)
        let wrapped: @convention(block) (AnyObject, CMSampleBuffer) -> Void = { [self] object, buffer in
            if let renderer = object as? AVSampleBufferAudioRenderer { prepare(buffer, for: renderer) }
            original(object, selector, buffer)
        }
        method_setImplementation(method, imp_implementationWithBlock(wrapped))
    }

    private func prepare(_ buffer: CMSampleBuffer, for renderer: AVSampleBufferAudioRenderer) {
        let known = objc_getAssociatedObject(renderer, &Self.stageKey) as? Stage
        let stage = known ?? Stage(renderer)
        if known == nil { objc_setAssociatedObject(renderer, &Self.stageKey, stage, .OBJC_ASSOCIATION_RETAIN) }
        let (gain, isNight, meter) = state.withLock { state in
            if known == nil { state.stages.append(WeakStage(stage: stage)) }
            return (state.gain, state.isNight, state.meter)
        }
        // Before a new renderer's first sound: nothing is heard too loud.
        if renderer.volume != gain { renderer.volume = gain }
        if !isNight { stage.compressor = nil }
        guard isNight || meter != nil else { return }

        guard let format = buffer.formatDescription?.audioStreamBasicDescription,
              let data = buffer.dataBuffer
        else { return }
        // mpv's block is one piece of memory of its own making, handed over
        // for good, so it is changed where it is.
        var pointer: UnsafeMutablePointer<CChar>?
        var contiguous = 0
        var length = 0
        guard CMBlockBufferGetDataPointer(
            data, atOffset: 0, lengthAtOffsetOut: &contiguous, totalLengthOut: &length, dataPointerOut: &pointer
        ) == noErr, let pointer, contiguous == length, length > 0 else { return }
        let bytes = UnsafeMutableRawBufferPointer(start: pointer, count: length)

        var compressor = stage.compressor ?? NightCompressor()
        var power = 0.0
        let channels = Int(format.mChannelsPerFrame)
        let done = SampleFormat(format)?.withFloats(bytes) { samples in
            if isNight { compressor.process(samples, channels: channels, sampleRate: format.mSampleRate) }
            if meter != nil {
                power = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, samples.count / max(1, channels)))
            }
        }
        guard done != nil else {
            if !stage.saidUnknown {
                stage.saidUnknown = true
                Self.logger.error("Night mode cannot read this sound (\(format.mBitsPerChannel, privacy: .public) bits)")
            }
            return
        }
        if isNight { stage.compressor = compressor }
        meter?(Reading(
            level: 10 * log10(max(power, 1e-12)) + 20 * log10(max(Double(gain), 1e-6)),
            duration: buffer.duration.seconds, isNight: isNight
        ))
    }
}

/// The kinds of samples mpv gives its AVFoundation output, all interleaved.
private enum SampleFormat {
    case float32, float64, int16, int32

    init?(_ format: AudioStreamBasicDescription) {
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & (kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsNonInterleaved) == 0
        else { return nil }
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isSigned = format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
        switch (format.mBitsPerChannel, isFloat, isSigned) {
        case (32, true, _): self = .float32
        case (64, true, _): self = .float64
        case (16, false, true): self = .int16
        case (32, false, true): self = .int32
        default: return nil
        }
    }

    /// Gives `body` the samples as floats, and writes back what it made of
    /// them.
    func withFloats(_ bytes: UnsafeMutableRawBufferPointer, _ body: (UnsafeMutableBufferPointer<Float>) -> Void) {
        switch self {
        case .float32: body(bytes.bindMemory(to: Float.self))
        case .float64: convert(bytes.bindMemory(to: Double.self), body, { Float($0) }, { Double($0) })
        case .int16:
            convert(bytes.bindMemory(to: Int16.self), body, { Float($0) / 32768 }, { Int16(max(-32768, min(32767, ($0 * 32768).rounded()))) })
        case .int32:
            convert(
                bytes.bindMemory(to: Int32.self), body, { Float(Double($0) / 2_147_483_648) },
                { Int32(max(-2_147_483_648, min(2_147_483_647, (Double($0) * 2_147_483_648).rounded()))) }
            )
        }
    }

    private func convert<Sample>(
        _ samples: UnsafeMutableBufferPointer<Sample>, _ body: (UnsafeMutableBufferPointer<Float>) -> Void,
        _ read: (Sample) -> Float, _ write: (Float) -> Sample
    ) {
        var floats = samples.map(read)
        floats.withUnsafeMutableBufferPointer { body($0) }
        for index in samples.indices { samples[index] = write(floats[index]) }
    }
}
#endif
