// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CoreGraphics
import Testing
@testable import WatchHistory

/// The mini player's place, and what sliding the picture down does.
struct PlayerStageTests {
    private let phone = PlayerStage(window: CGSize(width: 393, height: 852), insets: .init(top: 59, bottom: 83))
    private let phoneOnItsSide = PlayerStage(
        window: CGSize(width: 852, height: 393), insets: .init(leading: 59, bottom: 70, trailing: 59)
    )
    private let pad = PlayerStage(window: CGSize(width: 820, height: 1180), insets: .init(top: 24, bottom: 20))

    @Test func theFilmIsAsLargeAsTheWindowAllows() {
        #expect(pad.picture == CGRect(x: 0, y: (1180 - 461.25) / 2, width: 820, height: 461.25))
        #expect(phoneOnItsSide.picture.height == 393)
        #expect(abs(phoneOnItsSide.picture.midX - 426) < 0.001)
    }

    @Test(arguments: [16.0 / 9, 4.0 / 3, 2.39, 9.0 / 16])
    func theCornerKeepsClearOfTheBarsAndTheFilmItsShape(shape: Double) {
        for stage in [phone, phoneOnItsSide, pad] {
            let stage = PlayerStage(window: stage.window, insets: stage.insets, shape: shape)
            let corner = stage.corner
            #expect(abs(corner.width / corner.height - shape) < 0.001)
            #expect(abs(corner.maxX - (stage.window.width - stage.insets.trailing - 12)) < 0.001)
            #expect(abs(corner.maxY - (stage.window.height - stage.insets.bottom - 12)) < 0.001)
            #expect(corner.height >= PlayerStage.lowest - 0.001)
            #expect(corner.height <= stage.window.height * 0.33 + 0.001)
            #expect(corner.minX >= stage.insets.leading)
        }
    }

    @Test func theCornerFollowsTheWindowsWidth() {
        #expect(phone.corner.width == 176)
        #expect(pad.corner.width == 320)
        let third = PlayerStage(window: CGSize(width: 320, height: 1180))
        #expect(third.corner.width == 176)
    }

    @Test func aKeyboardPushesItUpButNeverOut() {
        let typing = PlayerStage(window: phoneOnItsSide.window, insets: .init(top: 10, bottom: 330))
        #expect(typing.corner.minY == 10)
    }

    @Test func aShapeThatMakesNoSenseIsSixteenByNine() {
        for shape in [nil, 0, -1, Double.nan, .infinity] as [Double?] {
            #expect(PlayerStage(window: pad.window, shape: shape).shape == 16.0 / 9)
        }
    }

    @Test func onlyADragDownwardsSlides() {
        #expect(PlayerStage.isSlideDown(CGSize(width: 2, height: 12)))
        #expect(!PlayerStage.isSlideDown(CGSize(width: 12, height: 8)))
        #expect(!PlayerStage.isSlideDown(CGSize(width: -11, height: 11)))
        #expect(!PlayerStage.isSlideDown(CGSize(width: 0, height: -12)))
    }

    @Test func thePictureFollowsTheFinger() {
        let start = CGPoint(x: 400, y: 600)
        #expect(pad.frame(slidFrom: start, by: .zero) == pad.picture)
        let way = pad.corner.midY - pad.picture.midY
        for down in [50.0, 200, way, way + 100] {
            let moved = CGSize(width: 30, height: down)
            let frame = pad.frame(slidFrom: start, by: moved)
            #expect(abs(frame.width / frame.height - pad.shape) < 0.001)
            // The place that was touched is still under the finger.
            let across = (start.x - pad.picture.minX) / pad.picture.width
            let below = (start.y - pad.picture.minY) / pad.picture.height
            #expect(abs(frame.minX + across * frame.width - (start.x + 30)) < 0.001)
            #expect(abs(frame.minY + below * frame.height - (start.y + down)) < 0.001)
        }
        #expect(abs(pad.frame(slidFrom: start, by: CGSize(width: 0, height: way)).width - pad.corner.width) < 0.001)
        // Pushed up again past where it began, it stays the full picture.
        #expect(pad.frame(slidFrom: start, by: CGSize(width: 0, height: -40)) == pad.picture)
    }

    @Test func farEnoughOrFlickedItGoesToTheCorner() {
        func lets(_ stage: PlayerStage, _ down: Double, _ predicted: Double) -> Bool {
            stage.minimizes(after: CGSize(width: 0, height: down), predicted: CGSize(width: 0, height: predicted))
        }
        #expect(lets(pad, 170, 170))
        #expect(!lets(pad, 90, 100))
        // A flick.
        #expect(lets(pad, 60, 500))
        #expect(!lets(pad, 15, 500))
        // On its way back up.
        #expect(!lets(pad, 300, 100))
        // A low window needs less.
        #expect(lets(phoneOnItsSide, 90, 95))
        #expect(!lets(phoneOnItsSide, 60, 70))
    }
}
