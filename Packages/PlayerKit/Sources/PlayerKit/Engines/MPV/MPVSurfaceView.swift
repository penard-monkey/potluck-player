// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if POTLUCK_MPV
import QuartzCore

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The Metal layer mpv draws into, with two guards mpv needs on Apple
/// platforms (see https://github.com/mpv-player/mpv/pull/13651).
final class MPVMetalLayer: CAMetalLayer {
    // MoltenVK briefly sets a 1x1 size to flush a frame. Letting that through
    // makes the picture flicker and can leave it stuck at one pixel.
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if newValue.width > 1, newValue.height > 1 {
                super.drawableSize = newValue
            }
        }
    }

    // tvOS has no such switch on a layer: the Apple TV chooses the screen's
    // mode itself.
    #if !os(tvOS)
    // mpv turns HDR output on from its video thread, and the screen only
    // switches when this is set on the main thread. The video thread must
    // not wait for it: the main thread may itself be waiting for mpv, and
    // the two would then wait for each other for ever.
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread {
                setExtendedRange(newValue)
            } else {
                nonisolated(unsafe) let layer = self
                DispatchQueue.main.async { layer.setExtendedRange(newValue) }
            }
        }
    }

    private func setExtendedRange(_ wanted: Bool) {
        super.wantsExtendedDynamicRangeContent = wanted
    }
    #endif
}

#if os(macOS)
/// The view mpv's picture appears in.
final class MPVSurfaceView: NSView {
    let metalLayer = MPVMetalLayer()
    /// Called when the picture has a new size to be drawn for.
    var onResize: (() -> Void)?
    /// The last size given to the layer. Not the layer's own word for it:
    /// MoltenVK sets that too, from mpv's thread, and may see a new size
    /// before the view does.
    private(set) var fittedSize = CGSize.zero

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 640, height: 360))
        metalLayer.backgroundColor = NSColor.black.cgColor
        metalLayer.framebufferOnly = true
        layer = metalLayer
        wantsLayer = true
        fitDrawable()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("not used") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitDrawable()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        fitDrawable()
    }

    private func fitDrawable() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        // Whole pixels, as mpv counts them.
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        metalLayer.drawableSize = size
        guard size != fittedSize else { return }
        fittedSize = size
        onResize?()
    }
}
#else
/// The view mpv's picture appears in.
final class MPVSurfaceView: UIView {
    override class var layerClass: AnyClass { MPVMetalLayer.self }

    var metalLayer: MPVMetalLayer { layer as! MPVMetalLayer }
    /// Called when the picture has a new size to be drawn for.
    var onResize: (() -> Void)?
    /// The last size given to the layer. Not the layer's own word for it:
    /// MoltenVK sets that too, from mpv's thread, and may see a new size
    /// before the view does.
    private(set) var fittedSize = CGSize.zero

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 640, height: 360))
        backgroundColor = .black
        metalLayer.framebufferOnly = true
        fitDrawable()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        fitDrawable()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        fitDrawable()
    }

    private func fitDrawable() {
        let scale = window?.screen.nativeScale ?? traitCollection.displayScale
        contentScaleFactor = scale
        // Whole pixels, as mpv counts them.
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        metalLayer.drawableSize = size
        guard size != fittedSize else { return }
        fittedSize = size
        onResize?()
    }
}
#endif
#endif
