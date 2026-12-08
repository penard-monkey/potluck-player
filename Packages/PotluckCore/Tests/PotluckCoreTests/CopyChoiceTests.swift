// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import HealthChecks
import Merging
import Remotes
import Testing

@Suite struct CopyChoiceTests {
    typealias F = Fixtures

    let copies = [
        Fixtures.copy(Fixtures.a, "a1", "Big Buck Bunny", tmdb: "10378"),
        Fixtures.copy(Fixtures.b, "b1", "Big Buck Bunny", tmdb: "10378"),
        Fixtures.copy(Fixtures.c, "c1", "Big Buck Bunny", tmdb: "10378"),
    ]

    func id(_ remote: RemoteID, _ item: String) -> CopyID {
        CopyID(remoteID: remote, itemID: item)
    }

    @Test func theFastestOnlineRemoteIsNearest() {
        let health: HealthSnapshot = [
            F.a: .online(responseTime: .milliseconds(80)),
            F.b: .online(responseTime: .milliseconds(12)),
            F.c: .online(responseTime: .milliseconds(40)),
        ]
        #expect(CopyChooser.nearest(of: copies, health: health)?.id == id(F.b, "b1"))
        #expect(CopyChooser.ranked(copies, health: health).map(\.remoteID) == [F.b, F.c, F.a])
    }

    @Test func remotesThatCannotPlayAreNeverChosen() {
        let health: HealthSnapshot = [
            F.a: .offline(lastSeen: nil),
            F.b: .needsSignIn,
            // c has not been checked yet.
        ]
        #expect(CopyChooser.nearest(of: copies, health: health) == nil)

        let oneLeft: HealthSnapshot = [
            F.a: .offline(lastSeen: Date()),
            F.b: .needsSignIn,
            F.c: .online(responseTime: .seconds(2)),
        ]
        #expect(CopyChooser.nearest(of: copies, health: oneLeft)?.id == id(F.c, "c1"))
    }

    @Test func aFailedCopyGivesWayToTheNextNearest() {
        let health: HealthSnapshot = [
            F.a: .online(responseTime: .milliseconds(80)),
            F.b: .online(responseTime: .milliseconds(12)),
            F.c: .online(responseTime: .milliseconds(40)),
        ]
        var failed: Set<CopyID> = []

        let first = CopyChooser.nearest(of: copies, health: health, excluding: failed)
        #expect(first?.id == id(F.b, "b1"))
        failed.insert(first!.id)

        let second = CopyChooser.nearest(of: copies, health: health, excluding: failed)
        #expect(second?.id == id(F.c, "c1"))
        failed.insert(second!.id)

        let third = CopyChooser.nearest(of: copies, health: health, excluding: failed)
        #expect(third?.id == id(F.a, "a1"))
        failed.insert(third!.id)

        #expect(CopyChooser.nearest(of: copies, health: health, excluding: failed) == nil)
    }

    @Test func equalResponseTimesGiveAFixedChoice() {
        let health: HealthSnapshot = [
            F.a: .online(responseTime: .milliseconds(20)),
            F.b: .online(responseTime: .milliseconds(20)),
        ]
        #expect(CopyChooser.nearest(of: copies.reversed(), health: health)?.remoteID == F.a)
        #expect(CopyChooser.nearest(of: copies, health: health)?.remoteID == F.a)
    }

    @Test func anEntryIsPlayableWhileAnyCopyIsOnline() {
        let movie = MovieMerger.merge([F.catalog(F.a, [copies[0]]), F.catalog(F.b, [copies[1]])])[0]
        let lastSeen = Date(timeIntervalSince1970: 1000)

        let oneOnline = LibraryEntry(movie: movie, health: [
            F.a: .offline(lastSeen: lastSeen),
            F.b: .online(responseTime: .milliseconds(30)),
        ])
        #expect(oneOnline.isPlayable)
        #expect(oneOnline.nearestCopy?.remoteID == F.b)
        #expect(oneOnline.copies.map(\.copy.remoteID) == [F.b, F.a])

        let noneOnline = LibraryEntry(movie: movie, health: [
            F.a: .offline(lastSeen: lastSeen),
            F.b: .offline(lastSeen: lastSeen.addingTimeInterval(60)),
        ])
        #expect(!noneOnline.isPlayable)
        #expect(noneOnline.nearestCopy == nil)
        #expect(noneOnline.lastSeen == lastSeen.addingTimeInterval(60))
        #expect(noneOnline.copies.count == 2)
    }
}
