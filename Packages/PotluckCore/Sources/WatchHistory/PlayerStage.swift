// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CoreGraphics

/// Where the player's picture is in the app's window: filling it, small in
/// the bottom right corner (the mini player), or on its way between the two
/// under a finger. Everything is in the window's own points, from its top
/// left.
public struct PlayerStage: Sendable, Equatable {
    /// What the corner keeps clear of: the bars, the home indicator, the
    /// keyboard.
    public struct Insets: Sendable, Equatable {
        public var top, leading, bottom, trailing: Double

        public init(top: Double = 0, leading: Double = 0, bottom: Double = 0, trailing: Double = 0) {
            self.top = top
            self.leading = leading
            self.bottom = bottom
            self.trailing = trailing
        }
    }

    public let window: CGSize
    public let insets: Insets
    /// The film's width over its height.
    public let shape: Double

    /// Between the small picture and what it keeps clear of.
    public static let margin = 12.0
    static let lowest = 88.0

    /// `shape` is 16:9 when the film's is not known.
    public init(window: CGSize, insets: Insets = Insets(), shape: Double? = nil) {
        self.window = window
        self.insets = insets
        let known = shape.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 16 / 9
        self.shape = min(max(known, 0.5), 3)
    }

    /// The film itself in the full player: as large as the window allows,
    /// in its middle.
    public var picture: CGRect {
        let width = min(window.width, window.height * shape)
        let size = CGSize(width: width, height: width / shape)
        return CGRect(
            x: (window.width - size.width) / 2, y: (window.height - size.height) / 2, width: size.width, height: size.height
        )
    }

    /// The mini player, in the film's own shape: some two fifths of a
    /// narrow window's width, and 320 points at most.
    public var corner: CGRect {
        var width = min(max(window.width * 0.42, 176), 320)
        // Not much of a low window (an iPhone on its side), and never too
        // low for its buttons, two of them one above the other.
        let height = min(max(width / shape, Self.lowest), max(window.height * 0.33, Self.lowest))
        width = min(height * shape, max(window.width - insets.leading - insets.trailing - 2 * Self.margin, 1))
        let size = CGSize(width: width, height: width / shape)
        return CGRect(
            x: window.width - insets.trailing - Self.margin - size.width,
            // With the keyboard up in a low window, over it rather than out
            // of the window.
            y: max(window.height - insets.bottom - Self.margin - size.height, insets.top),
            width: size.width, height: size.height
        )
    }

    // MARK: Sliding it down

    /// How far down a slide always minimizes, whatever the window's height.
    static let farEnough = 160.0

    /// Whether a drag that has just begun slides the picture down: mostly
    /// downwards. Any other is left alone to its end.
    public static func isSlideDown(_ translation: CGSize) -> Bool {
        translation.height > 0 && translation.height > abs(translation.width) * 1.2
    }

    /// How far on its way to the corner the picture is: 0 full, 1 there.
    public func progress(of translation: CGSize) -> Double {
        let way = max(corner.midY - picture.midY, 1)
        return min(max(translation.height / way, 0), 1)
    }

    /// The film while a finger that came down at `start` has moved by
    /// `translation`: smaller the further down, with the place that was
    /// touched still under the finger.
    public func frame(slidFrom start: CGPoint, by translation: CGSize) -> CGRect {
        let progress = progress(of: translation)
        let from = picture, to = corner
        let width = from.width + (to.width - from.width) * progress
        let size = CGSize(width: width, height: width / shape)
        // A touch on the black beside the film holds its nearest edge.
        let held = CGPoint(x: min(max(start.x, from.minX), from.maxX), y: min(max(start.y, from.minY), from.maxY))
        let across = from.width > 0 ? (held.x - from.minX) / from.width : 0.5
        let down = from.height > 0 ? (held.y - from.minY) / from.height : 0.5
        return CGRect(
            x: held.x + translation.width - across * size.width,
            y: held.y + max(translation.height, 0) - down * size.height,
            width: size.width, height: size.height
        )
    }

    /// Whether letting go sends the picture to the corner: far enough down,
    /// or flicked. `predicted` is where the finger's speed would have taken
    /// it. A finger on its way back up again springs back.
    public func minimizes(after translation: CGSize, predicted: CGSize) -> Bool {
        if predicted.height < translation.height * 0.6 { return false }
        if translation.height >= min(window.height * 0.22, Self.farEnough) { return true }
        return translation.height > 30 && predicted.height >= min(window.height * 0.5, 2 * Self.farEnough)
    }
}
