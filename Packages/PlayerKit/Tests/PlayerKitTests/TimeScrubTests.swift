// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import Testing

/// The time bar's drag. In 0.5.0 a drag on iPadOS moved the bar and never
/// seeked: the SwiftUI slider never said the drag had ended.
struct TimeScrubTests {
    // A ten-minute film on a bar 600 points wide: a second a point.

    @Test func aDragFromTheThumbCarriesOnFromThePosition() {
        var scrub = TimeScrub(length: 600, width: 600, position: 100, x: 110)
        #expect(scrub.target == 100)
        scrub.move(to: 400, distanceFromBar: 0)
        #expect(scrub.target == 390)
    }

    @Test func aTouchOffTheThumbJumpsThere() {
        var scrub = TimeScrub(length: 600, width: 600, position: 100, x: 300)
        #expect(scrub.target == 300)
        scrub.move(to: 310, distanceFromBar: 10)
        #expect(scrub.target == 310)
    }

    @Test func aTapWithNoMovementStillHasATarget() {
        let scrub = TimeScrub(length: 600, width: 600, position: 100, x: 450)
        #expect(scrub.target == 450)
    }

    @Test func movingAwayFromTheBarSlowsTheTimeDown() {
        var scrub = TimeScrub(length: 600, width: 600, position: 100, x: 100)
        scrub.move(to: 200, distanceFromBar: -80)
        #expect(scrub.speed == 0.5)
        #expect(scrub.target == 150)
        scrub.move(to: 300, distanceFromBar: 130)
        #expect(scrub.speed == 0.25)
        #expect(scrub.target == 175)
        scrub.move(to: 400, distanceFromBar: 400)
        #expect(scrub.speed == 0.1)
        #expect(scrub.target == 185)
        // Back on the bar, full speed again from where it got to.
        scrub.move(to: 410, distanceFromBar: 0)
        #expect(scrub.speed == 1)
        #expect(scrub.target == 195)
    }

    @Test func theTargetStaysInTheFilm() {
        var scrub = TimeScrub(length: 600, width: 600, position: 590, x: 590)
        scrub.move(to: 900, distanceFromBar: 0)
        #expect(scrub.target == 600)
        scrub.move(to: -900, distanceFromBar: 0)
        #expect(scrub.target == 0)
        #expect(TimeScrub(length: 600, width: 600, position: 0, x: -50).target == 0)
    }

    @Test func aFilmWithNoLengthGoesNowhere() {
        var scrub = TimeScrub(length: 0, width: 600, position: 0, x: 300)
        scrub.move(to: 500, distanceFromBar: 0)
        #expect(scrub.target == 0)
    }
}
