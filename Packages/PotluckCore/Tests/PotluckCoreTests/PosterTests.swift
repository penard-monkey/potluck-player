// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import Remotes
import Testing

@Suite struct PosterTests {
    let remote = Remote(
        address: RemoteAddress(host: "192.0.2.7", port: 8196),
        serverID: "server", serverName: "Server", userID: "user", username: "viewer", deviceID: "device"
    )

    @Test func thePosterAddressPointsAtTheCopysOwnServer() throws {
        let copy = MovieCopy(remoteID: remote.id, itemID: "abc", title: "Big Buck Bunny", posterTag: "tag1")
        let url = try #require(copy.posterURL(on: remote, maxHeight: 540))
        #expect(url.absoluteString == "http://192.0.2.7:8196/Items/abc/Images/Primary?tag=tag1&quality=90&maxHeight=540")
        // No token in it.
        #expect(!url.absoluteString.lowercased().contains("api_key"))
    }

    @Test func thereIsNoAddressWithoutAPosterOrOnAnotherRemote() {
        let bare = MovieCopy(remoteID: remote.id, itemID: "abc", title: "Big Buck Bunny")
        #expect(bare.posterURL(on: remote) == nil)

        let elsewhere = MovieCopy(remoteID: Fixtures.b, itemID: "abc", title: "Big Buck Bunny", posterTag: "tag1")
        #expect(elsewhere.posterURL(on: remote) == nil)
    }

    @Test func showsAndEpisodesHaveImageAddressesToo() throws {
        let show = ShowCopy(remoteID: remote.id, itemID: "series", title: "A Show", posterTag: "tag2")
        #expect(
            show.posterURL(on: remote)?.absoluteString
                == "http://192.0.2.7:8196/Items/series/Images/Primary?tag=tag2&quality=90"
        )
        let episode = EpisodeCopy(
            remoteID: remote.id, itemID: "ep", title: "Pilot", season: 1, episode: 1, imageTag: "tag3"
        )
        #expect(
            episode.imageURL(on: remote, maxHeight: 200)?.absoluteString
                == "http://192.0.2.7:8196/Items/ep/Images/Primary?tag=tag3&quality=90&maxHeight=200"
        )
        let bare = EpisodeCopy(remoteID: remote.id, itemID: "ep", title: "Pilot", season: 1, episode: 1)
        #expect(bare.imageURL(on: remote) == nil)
        let elsewhere = ShowCopy(remoteID: Fixtures.b, itemID: "series", title: "A Show", posterTag: "tag2")
        #expect(elsewhere.posterURL(on: remote) == nil)
    }

    @Test func peopleAndCollectionsHavePictureAddresses() {
        let person = PersonCopy(remoteID: remote.id, personID: "p1", imageTag: "tag4")
        #expect(
            person.imageURL(on: remote, maxHeight: 300)?.absoluteString
                == "http://192.0.2.7:8196/Items/p1/Images/Primary?tag=tag4&quality=90&maxHeight=300"
        )
        #expect(PersonCopy(remoteID: remote.id, personID: "p1", imageTag: nil).imageURL(on: remote) == nil)
        #expect(PersonCopy(remoteID: Fixtures.b, personID: "p1", imageTag: "tag4").imageURL(on: remote) == nil)
        let collection = CollectionCopy(remoteID: remote.id, itemID: "box", name: "Saga", posterTag: "tag5")
        #expect(
            collection.posterURL(on: remote)?.absoluteString
                == "http://192.0.2.7:8196/Items/box/Images/Primary?tag=tag5&quality=90"
        )
    }
}
