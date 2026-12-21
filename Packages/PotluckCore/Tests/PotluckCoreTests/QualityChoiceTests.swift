// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Remotes
import Testing

/// The quality chosen until the app quits, over the setting per network.
@Suite struct QualityChoiceTests {
    @Test func automaticFollowsTheSetting() {
        #expect(QualityChoice.automatic.wanted(setting: .mbps6) == .mbps6)
        #expect(QualityChoice.automatic.wanted(setting: .original) == .original)
        #expect(QualityChoice(nil) == .automatic)
        #expect(QualityChoice.automatic.level == nil)
    }

    @Test func aChosenLevelWinsOverTheSetting() {
        let choice = QualityChoice(.mbps1_5)
        #expect(choice == .level(.mbps1_5))
        #expect(choice.wanted(setting: .original) == .mbps1_5)
        #expect(choice.wanted(setting: .mbps6) == .mbps1_5)
        #expect(QualityChoice.level(.audioOnly).wanted(setting: .original) == .audioOnly)
    }

    @Test func aLighterFilePlaysAsItIs() {
        // A 720p file at 2 Mbps is lighter than 6 Mbps, not than 1.5 Mbps.
        let away = QualityChoice.automatic.decide(setting: .mbps6, width: 1280, height: 720, bitrate: 2_000_000)
        #expect(away == .init(wanted: .mbps6, played: .original, isChosen: false))
        #expect(away.playsAsItIs)

        let chosen = QualityChoice.level(.mbps1_5).decide(setting: .original, width: 1280, height: 720, bitrate: 2_000_000)
        #expect(chosen == .init(wanted: .mbps1_5, played: .mbps1_5, isChosen: true))
        #expect(!chosen.playsAsItIs)

        let original = QualityChoice.level(.original).decide(setting: .mbps6, width: 1280, height: 720, bitrate: 2_000_000)
        #expect(original.played == .original)
        #expect(!original.playsAsItIs)
    }

    @Test func audioOnlyAndUnknownFilesAreConverted() {
        #expect(!StreamLevel.audioOnly.playsAsItIs(width: 320, height: 180, bitrate: 100_000))
        #expect(!StreamLevel.mbps20.playsAsItIs(width: nil, height: nil, bitrate: nil))
        #expect(StreamLevel.mbps20.playsAsItIs(width: 1920, height: 1080, bitrate: 8_000_000))
        #expect(!StreamLevel.original.playsAsItIs(width: 1920, height: 1080, bitrate: 8_000_000))
    }

    @Test func namesFromALaunchRequest() {
        #expect(QualityChoice(name: "Automatic") == .automatic)
        #expect(QualityChoice(name: "auto") == .automatic)
        #expect(QualityChoice(name: "1.5mbps") == .level(.mbps1_5))
        #expect(QualityChoice(name: "audio") == .level(.audioOnly))
        #expect(QualityChoice(name: "fast") == nil)
    }
}
