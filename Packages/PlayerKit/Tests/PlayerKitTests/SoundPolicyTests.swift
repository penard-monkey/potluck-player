// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import Testing

struct SoundPolicyTests {
    private var policy = SoundPolicy()

    @Test mutating func unpluggedHeadphonesPauseForGood() {
        #expect(policy.action(for: .outputLost, isPlaying: true, mayPlay: true) == .pause)
        #expect(policy.action(for: .interruptionEnded(mayResume: true), isPlaying: false, mayPlay: true) == nil)
    }

    @Test mutating func nothingChangesWhatIsAlreadyPaused() {
        #expect(policy.action(for: .outputLost, isPlaying: false, mayPlay: true) == nil)
        #expect(policy.action(for: .interrupted, isPlaying: false, mayPlay: true) == nil)
        #expect(policy.action(for: .interruptionEnded(mayResume: true), isPlaying: false, mayPlay: true) == nil)
    }

    @Test mutating func anInterruptionPlaysOnWhenTheSystemSaysSo() {
        #expect(policy.action(for: .interrupted, isPlaying: true, mayPlay: true) == .pause)
        #expect(policy.action(for: .interrupted, isPlaying: false, mayPlay: true) == nil)
        #expect(policy.action(for: .interruptionEnded(mayResume: true), isPlaying: false, mayPlay: true) == .resume)
        #expect(policy.action(for: .interruptionEnded(mayResume: true), isPlaying: false, mayPlay: true) == nil)
    }

    @Test(arguments: [(false, true), (true, false)])
    func anInterruptionStaysPaused(mayResume: Bool, mayPlay: Bool) {
        var policy = SoundPolicy()
        #expect(policy.action(for: .interrupted, isPlaying: true, mayPlay: true) == .pause)
        #expect(policy.action(for: .interruptionEnded(mayResume: mayResume), isPlaying: false, mayPlay: mayPlay) == nil)
    }

    @Test mutating func whatThePersonChoseDuringItStands() {
        #expect(policy.action(for: .interrupted, isPlaying: true, mayPlay: true) == .pause)
        policy.personChose()
        #expect(policy.action(for: .interruptionEnded(mayResume: true), isPlaying: false, mayPlay: true) == nil)
    }

    @Test mutating func headphonesPulledDuringAnInterruptionStayPaused() {
        #expect(policy.action(for: .interrupted, isPlaying: true, mayPlay: true) == .pause)
        #expect(policy.action(for: .outputLost, isPlaying: false, mayPlay: true) == nil)
        #expect(policy.action(for: .interruptionEnded(mayResume: true), isPlaying: false, mayPlay: true) == nil)
    }
}
