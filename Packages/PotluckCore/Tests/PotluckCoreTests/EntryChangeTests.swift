// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Testing
import WatchHistory

@Suite struct EntryChangeTests {
    private func change(
        _ place: EntryChange.Place, soundAlone: Bool = false, inWindow: Bool = false, windowCanShow: Bool = false,
        onDevice: Bool = false, deviceCanShow: Bool = false
    ) -> EntryChange {
        EntryChange(
            place: place, soundAlone: soundAlone, inWindow: inWindow, windowCanShow: windowCanShow,
            onDevice: onDevice, deviceCanShow: deviceCanShow
        )
    }

    @Test func inFrontCountsDown() {
        #expect(change(.inFront) == .countdown)
        #expect(change(.inFront, soundAlone: true) == .countdown)
    }

    @Test func soundAloneGoesOnInTheBackground() {
        #expect(change(.background, soundAlone: true) == .atOnce)
        // On its way to being locked: counting, until it is.
        #expect(change(.inactive, soundAlone: true) == .countdown)
    }

    @Test func pictureWaitsForTheApp() {
        #expect(change(.background) == .whenInFront)
        #expect(change(.inactive) == .whenInFront)
    }

    @Test func anAirPlayDeviceGoesOnInTheBackground() {
        #expect(change(.background, onDevice: true, deviceCanShow: true) == .atOnce)
        // A download no server online holds: it plays here only.
        #expect(change(.background, onDevice: true, deviceCanShow: false) == .whenInFront)
    }

    @Test(arguments: [true, false])
    func anAirPlayDeviceCountsDownWhileTheAppIsOnScreen(deviceCanShow: Bool) {
        #expect(change(.inFront, onDevice: true, deviceCanShow: deviceCanShow) == .countdown)
        // On its way to being locked: counting, until it is.
        #expect(change(.inactive, onDevice: true, deviceCanShow: deviceCanShow) == .countdown)
    }

    @Test(arguments: [EntryChange.Place.inFront, .inactive, .background])
    func theWindowGoesOnWhereverTheAppIs(place: EntryChange.Place) {
        #expect(change(place, inWindow: true, windowCanShow: true) == .atOnce)
        #expect(change(place, inWindow: true, windowCanShow: false) == .whenInFront)
        // A download AVPlayer cannot open, after one of sound alone.
        #expect(change(place, soundAlone: true, inWindow: true, windowCanShow: false) == .whenInFront)
    }
}
