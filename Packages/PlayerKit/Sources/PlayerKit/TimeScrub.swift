// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

/// A drag along the player's time bar, from the finger down to the finger
/// up: where the film will go when it is let go.
///
/// The bar follows its own drag rather than a `Slider`'s: on iPadOS and
/// iOS a SwiftUI `Slider` changes its value while dragged but never says
/// that the drag ended, so the seek that waited for that never came
/// (0.5.0). Every drag that starts ends in `target`.
///
/// Fine control works as in Apple's players: the further the finger moves
/// above or below the bar, the slower the time follows it (`speed`), down
/// to a tenth.
public struct TimeScrub: Equatable, Sendable {
    /// The length of the film, in seconds.
    public let length: Double
    /// The bar's width, in points.
    public let width: Double
    /// Where the film goes when the drag ends, in seconds.
    public private(set) var target: Double
    /// How fast the time follows the finger: 1, ½, ¼ or a tenth.
    public private(set) var speed: Double = 1
    private var lastX: Double

    /// How far from the thumb a touch still takes it where it is.
    public static let grabDistance = 22.0

    /// A drag that starts at `x` along the bar. On the thumb (or near it)
    /// it carries on from `position`; anywhere else on the bar it jumps
    /// there first.
    public init(length: Double, width: Double, position: Double, x: Double) {
        self.length = max(length, 0)
        self.width = max(width, 1)
        let thumbX = self.length > 0 ? min(max(position, 0), self.length) / self.length * self.width : 0
        lastX = x
        if abs(x - thumbX) <= Self.grabDistance {
            target = min(max(position, 0), self.length)
        } else {
            target = min(max(x / self.width, 0), 1) * self.length
        }
    }

    /// The finger moved to `x` along the bar, `distance` points above or
    /// below it.
    public mutating func move(to x: Double, distanceFromBar distance: Double) {
        speed = Self.speed(distanceFromBar: distance)
        target = min(max(target + (x - lastX) / width * length * speed, 0), length)
        lastX = x
    }

    /// Full speed on and near the bar, then half, a quarter and a tenth
    /// every 60 points further away.
    public static func speed(distanceFromBar distance: Double) -> Double {
        switch abs(distance) {
        case ..<60: 1
        case ..<120: 0.5
        case ..<180: 0.25
        default: 0.1
        }
    }
}
