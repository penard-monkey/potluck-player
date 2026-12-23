// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes
import Testing

/// The address an AirPlay receiver is given: the server's converted
/// version as HLS, in a form receivers can play.
@Suite struct AirPlayStreamTests {
    private func connection(host: String = "192.168.1.20") throws -> RemoteConnection {
        let remote = Remote(
            address: RemoteAddress(host: host, port: 8096),
            serverID: "server-a", serverName: "a", userID: "user", username: "viewer", deviceID: "device-1"
        )
        return try RemoteConnection(credential: Credential(remote: remote, token: "token"), identity: ClientIdentity(deviceName: "tests"))
    }

    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    @Test func itIsTheMasterPlaylistAtTheConnectionsAddress() throws {
        let url = try #require(try connection().airPlayStreamURL(itemID: "item-1", mediaSourceID: "source-1", playSessionID: "s"))
        #expect(url.host() == "192.168.1.20")
        #expect(url.port == 8096)
        #expect(url.path() == "/Videos/item-1/master.m3u8")
        let query = query(url)
        #expect(query["MediaSourceId"] == "source-1")
        #expect(query["ApiKey"] == "token")
        #expect(query["DeviceId"] == "device-1")
        #expect(query["PlaySessionId"] == "s")
    }

    @Test func itAsksForWhatEveryReceiverPlays() throws {
        let query = try query(#require(connection().airPlayStreamURL(itemID: "item-1", mediaSourceID: nil)))
        #expect(query["MediaSourceId"] == "item-1")
        #expect(query["VideoCodec"] == "h264")
        #expect(query["AudioCodec"] == "aac")
        #expect(query["SegmentContainer"] == "ts")
        #expect(query["TranscodingMaxAudioChannels"] == "6")
        #expect(query["MaxStreamingBitrate"] == "20000000")
        #expect(query["MaxWidth"] == "1920")
        #expect(query["AllowVideoStreamCopy"] == "true")
    }

    /// MPEG-TS does not carry the shape of a file's pixels.
    @Test func aFileWithPixelsThatAreNotSquareComesInMP4() throws {
        let query = try query(#require(connection().airPlayStreamURL(itemID: "i", mediaSourceID: nil, isAnamorphic: true)))
        #expect(query["SegmentContainer"] == "mp4")
        #expect(query["VideoCodec"] == "h264")
    }

    @Test func eachPlaybackIsItsOwnSessionOnTheServer() throws {
        let connection = try connection()
        let first = try query(#require(connection.airPlayStreamURL(itemID: "i", mediaSourceID: nil)))["PlaySessionId"]
        let second = try query(#require(connection.airPlayStreamURL(itemID: "i", mediaSourceID: nil)))["PlaySessionId"]
        #expect(first != second)
    }
}
