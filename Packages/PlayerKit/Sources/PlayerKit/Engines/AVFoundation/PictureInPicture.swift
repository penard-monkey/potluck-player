// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if os(iOS)
import AVFoundation
import AVKit
import CoreMedia
import SwiftUI
import UIKit

/// Picture in Picture on the iPhone and iPad.
///
/// mpv and VLC draw into layers of their own, which the system's Picture in
/// Picture cannot take. So the window is a sample-buffer layer, armed under
/// the picture for as long as the player is on screen: the system can open
/// it by itself when the app goes to the background, or the person with
/// the player's button. When it opens, the app hands playback over to an
/// `AirPlayPlayer` made `forPictureInPicture` (AVPlayer), and its frames
/// are copied into the window (`show(_:)`); when it closes, the app hands
/// back to its everyday engine.
///
/// What the window's buttons do (play, pause, skip) goes to the app
/// through the closures; the app says when its state changes with
/// `playbackChanged()`.
@MainActor
public final class PictureInPicture: NSObject {
    /// Whether this device can show Picture in Picture.
    public static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    /// Whether the window is open, or opening.
    public private(set) var isActive = false {
        didSet { if isActive != oldValue { onActiveChange?(isActive) } }
    }

    // What the app says and does.
    public var isPaused: () -> Bool = { false }
    /// The position and the length, for the window's progress.
    public var position: () -> Duration = { .zero }
    public var duration: () -> Duration? = { nil }
    public var setPlaying: (Bool) -> Void = { _ in }
    public var skip: (Duration) -> Void = { _ in }
    /// The window is opening: hand over to an AVPlayer and `show` it.
    public var willStart: () -> Void = {}
    /// The window closed. `restored` is true when the person asked for
    /// the full player back, false when they closed it.
    public var didStop: (_ restored: Bool) -> Void = { _ in }
    /// The window failed to open, with the system's error domain and code.
    public var failedToStart: (String) -> Void = { _ in }
    public var onActiveChange: ((Bool) -> Void)?

    private let anchor = SampleBufferView()
    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var restoring = false
    /// Asked to start before the system said it could.
    private var wantsToStart = false

    // The frames.
    private weak var source: AirPlayPlayer?
    private var output: AVPlayerItemVideoOutput?
    private weak var outputItem: AVPlayerItem?
    private var timer: DispatchSourceTimer?
    private var format: CMVideoFormatDescription?
    /// The layer's clock, kept at the playback's position: the window's
    /// progress reads it.
    private var timebase: CMTimebase?

    override public init() {
        super.init()
        // The window only opens from a layer that shows something, on a
        // clock: a black frame until AVPlayer's come.
        var timebase: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase)
        if let timebase {
            CMTimebaseSetTime(timebase, time: .zero)
            CMTimebaseSetRate(timebase, rate: 0)
            anchor.displayLayer.controlTimebase = timebase
        }
        self.timebase = timebase
        enqueueBlack()
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: anchor.displayLayer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.requiresLinearPlayback = false
        self.controller = controller
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.possibleChanged() } }
        }
    }

    /// The view to put under the picture, full size: what the window opens
    /// from and closes back to.
    public var anchorView: some View { AnchorHost(view: anchor) }

    /// Whether the system opens the window by itself when the app goes to
    /// the background. The app sets it while something plays on screen.
    public var startsAutomatically: Bool {
        get { controller?.canStartPictureInPictureAutomaticallyFromInline ?? false }
        set { controller?.canStartPictureInPictureAutomaticallyFromInline = newValue }
    }

    /// Opens the window, as the player's button does.
    public func start() {
        guard let controller, !isActive else { return }
        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        } else {
            wantsToStart = true
        }
    }

    /// Closes the window, keeping the playback.
    public func stop() {
        wantsToStart = false
        controller?.stopPictureInPicture()
    }

    /// The window's play button and progress follow the app again.
    public func playbackChanged() {
        if let timebase {
            CMTimebaseSetTime(timebase, time: CMTime(seconds: position().inSeconds, preferredTimescale: 600))
            CMTimebaseSetRate(timebase, rate: isPaused() ? 0 : 1)
        }
        controller?.invalidatePlaybackState()
    }

    /// Shows `player`'s picture in the window, from now on, until another
    /// is shown or `stop`.
    public func show(_ player: AirPlayPlayer) {
        // The entry before's player, when the window goes on to the next.
        if source !== player { source?.onItemChange = nil }
        source = player
        player.onItemChange = { [weak self] item in self?.attach(item) }
        attach(player.currentItem)
        startFrames()
    }

    /// Lets go of the AVPlayer's frames: the app is handing back.
    public func release() {
        source?.onItemChange = nil
        source = nil
        attach(nil)
        timer?.cancel()
        timer = nil
        anchor.displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        enqueueBlack()
    }

    /// For when the playback ends.
    public func invalidate() {
        release()
        possibleObservation?.invalidate()
        possibleObservation = nil
        startsAutomatically = false
        if isActive { controller?.stopPictureInPicture() }
        controller = nil
    }

    private func possibleChanged() {
        guard let controller, controller.isPictureInPicturePossible, wantsToStart else { return }
        wantsToStart = false
        controller.startPictureInPicture()
    }

    // MARK: Frames

    private func attach(_ item: AVPlayerItem?) {
        if let output, let outputItem { outputItem.remove(output) }
        output = nil
        outputItem = nil
        format = nil
        guard let item else { return }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
        ])
        item.add(output)
        self.output = output
        outputItem = item
    }

    /// Copies new frames into the window. A timer, not a display link: it
    /// must keep going while the app is in the background.
    private func startFrames() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(4))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.copyFrame() }
        }
        timer.resume()
        self.timer = timer
    }

    /// A small black frame, shown until AVPlayer's first.
    private func enqueueBlack() {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 16, 9, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [String: String]()] as CFDictionary, &buffer)
        guard let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 0, CVPixelBufferGetDataSize(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        enqueue(buffer, at: .zero)
    }

    private func copyFrame() {
        guard let output else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
        else { return }
        enqueue(buffer, at: time)
    }

    private func enqueue(_ buffer: CVPixelBuffer, at time: CMTime) {
        if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: buffer) {
            var description: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &description)
            format = description
        }
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample
        )
        guard let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        let renderer = anchor.displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
    }}

extension PictureInPicture: AVPictureInPictureControllerDelegate {
    public nonisolated func pictureInPictureControllerWillStartPictureInPicture(_: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = true
            restoring = false
            willStart()
        }
    }

    public nonisolated func pictureInPictureController(_: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        let error = error as NSError
        let reason = "\(error.domain) \(error.code)"
        MainActor.assumeIsolated {
            isActive = false
            failedToStart(reason)
        }
    }

    public nonisolated func pictureInPictureController(
        _: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        MainActor.assumeIsolated { restoring = true }
        completionHandler(true)
    }

    public nonisolated func pictureInPictureControllerDidStopPictureInPicture(_: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = false
            didStop(restoring)
            restoring = false
        }
    }
}

extension PictureInPicture: AVPictureInPictureSampleBufferPlaybackDelegate {
    public nonisolated func pictureInPictureController(_: AVPictureInPictureController, setPlaying playing: Bool) {
        MainActor.assumeIsolated {
            setPlaying(playing)
            playbackChanged()
        }
    }

    public nonisolated func pictureInPictureControllerTimeRangeForPlayback(_: AVPictureInPictureController) -> CMTimeRange {
        MainActor.assumeIsolated {
            guard let duration = duration(), duration > .zero else {
                return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
            }
            // In the layer's clock, which follows the position.
            return CMTimeRange(start: .zero, duration: CMTime(seconds: duration.inSeconds, preferredTimescale: 600))
        }
    }

    public nonisolated func pictureInPictureControllerIsPlaybackPaused(_: AVPictureInPictureController) -> Bool {
        MainActor.assumeIsolated { isPaused() }
    }

    public nonisolated func pictureInPictureController(_: AVPictureInPictureController, didTransitionToRenderSize _: CMVideoDimensions) {}

    public nonisolated func pictureInPictureController(
        _: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void
    ) {
        MainActor.assumeIsolated { skip(.seconds(skipInterval.seconds)) }
        completionHandler()
    }
}

extension Duration {
    fileprivate var inSeconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

/// A view whose layer is the window's sample-buffer layer.
private final class SampleBufferView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var displayLayer: AVSampleBufferDisplayLayer {
        // swiftlint:disable:next force_cast
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        displayLayer.videoGravity = .resizeAspect
        backgroundColor = .black
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }
}

private struct AnchorHost: UIViewRepresentable {
    let view: SampleBufferView

    func makeUIView(context _: Context) -> UIView {
        let container = UIView()
        container.isUserInteractionEnabled = false
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(view)
        return container
    }

    func updateUIView(_ container: UIView, context _: Context) {
        guard view.superview !== container else { return }
        view.frame = container.bounds
        container.addSubview(view)
    }
}
#endif
