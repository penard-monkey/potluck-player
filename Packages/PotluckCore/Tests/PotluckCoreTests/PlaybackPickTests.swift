// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

@testable import Downloads
import Foundation
import Merging
import Remotes
import Testing

/// What a playback takes: a downloaded version or a server's stream.
@Suite struct PlaybackPickTests {
    /// A finished version of a 1080p film ten minutes long.
    private static func done(
        _ quality: DownloadQuality, source: (Int, Int)? = (1920, 1080), megabytes: Int64 = 1500
    ) -> Download {
        var download = Download(item: .film(.tmdb("1")), title: "Film", quality: quality, runtime: 600)
        download.resolvedQuality = quality
        download.sourceWidth = source?.0
        download.sourceHeight = source?.1
        download.bytesWritten = megabytes * 1_000_000
        download.finished()
        return download
    }

    private static let audio = done(.audio), p480 = done(.p480), p720 = done(.p720), p1080 = done(.p1080), original = done(.original)

    @Test func automaticIsTheBestDownloadAndNeverAStreamWithOne() {
        for canStream in [true, false] {
            #expect([Self.p480, Self.p1080, Self.audio].source(picking: nil, canStream: canStream) == .download(Self.p1080))
            #expect([Self.audio].source(picking: nil, canStream: canStream) == .download(Self.audio))
            #expect([Download]().source(picking: nil, canStream: canStream) == .stream)
        }
    }

    @Test func theDownloadOfTheSizePickedPlays() {
        let all = [Self.original, Self.p1080, Self.p720, Self.p480, Self.audio]
        for canStream in [true, false] {
            for (level, version) in [
                (StreamLevel.original, Self.original), (.mbps6, Self.p1080), (.mbps3, Self.p720), (.mbps1_5, Self.p480), (.audioOnly, Self.audio),
            ] {
                #expect(all.source(picking: level, canStream: canStream) == .download(version))
            }
        }
    }

    @Test func anotherSizeStreamsWhileAServerIsThere() {
        #expect([Self.p1080, Self.p720, Self.audio].source(picking: .mbps1_5, canStream: true) == .stream)
        #expect([Self.p1080].source(picking: .original, canStream: true) == .stream)
        #expect([Self.p1080].source(picking: .mbps10, canStream: true) == .stream)
        #expect([Self.p480].source(picking: .kbps720, canStream: true) == .stream)
        #expect([Self.audio].source(picking: .mbps1_5, canStream: true) == .stream)
    }

    @Test func anOriginalLighterThanTheSizePickedIsThatSize() {
        // 640 by 360 at about 0.7 Mbps: what a stream at 1.5 would play too.
        let light = Self.done(.original, source: (640, 360), megabytes: 50)
        #expect([light, Self.audio].source(picking: .mbps1_5, canStream: true) == .download(light))
        #expect([light].source(picking: .mbps20, canStream: true) == .download(light))
        #expect([light].source(picking: .kbps720, canStream: true) == .download(light))
        // Never measured: nobody knows, so it streams.
        let unknown = Self.done(.original, source: nil, megabytes: 50)
        #expect([unknown].source(picking: .mbps1_5, canStream: true) == .stream)
        // Small picture, heavy file.
        #expect([Self.done(.original, source: (640, 360))].source(picking: .mbps1_5, canStream: true) == .stream)
    }

    @Test func theClosestPlaysWithNoServer() {
        #expect([Self.p1080, Self.p720, Self.audio].source(picking: .mbps1_5, canStream: false) == .download(Self.p720))
        #expect([Self.p480, Self.p1080].source(picking: .original, canStream: false) == .download(Self.p1080))
        #expect([Self.p480, Self.p720].source(picking: .kbps720, canStream: false) == .download(Self.p480))
        // As near on either side: the better one.
        #expect([Self.p480, Self.p1080].source(picking: .mbps3, canStream: false) == .download(Self.p1080))
        // An original counts by its picture.
        let large = Self.done(.original, source: (3840, 2160))
        #expect([large, Self.p480].source(picking: .mbps3, canStream: false) == .download(Self.p480))
        #expect([Self.original, Self.p720].source(picking: .mbps6, canStream: false) == .download(Self.original))
    }

    @Test func soundAloneIsForAPicturePickOnlyWhenItIsAllThereIs() {
        #expect([Self.audio, Self.original].source(picking: .kbps720, canStream: false) == .download(Self.original))
        #expect([Self.audio].source(picking: .mbps1_5, canStream: false) == .download(Self.audio))
    }

    @Test func audioOnlyNeverStreamsWithSomethingHere() {
        #expect([Self.p480, Self.p1080].source(picking: .audioOnly, canStream: true) == .download(Self.p1080))
        #expect([Self.p480, Self.audio].source(picking: .audioOnly, canStream: true) == .download(Self.audio))
        #expect([Download]().source(picking: .audioOnly, canStream: true) == .stream)
    }

    @Test func onlyAFinishedVersionCounts() {
        var coming = Self.p480
        coming.state = .downloading
        #expect([coming].source(picking: .mbps1_5, canStream: false) == .stream)
        #expect([coming, Self.p1080].source(picking: .mbps1_5, canStream: true) == .stream)
        #expect([coming, Self.p1080].source(picking: .mbps1_5, canStream: false) == .download(Self.p1080))
    }

    @Test func whatDoesForASizeKeptBesideAnother() {
        #expect(Self.audio.meets(.audio) && !Self.p480.meets(.audio) && !Self.audio.meets(.p480))
        #expect(Self.p1080.meets(.p480) && !Self.p480.meets(.p1080) && Self.original.meets(.p1080))
        #expect(!Self.p1080.meets(.original))
        // The file as it is has all the picture there is.
        #expect(Self.done(.original, source: (640, 360)).meets(.p1080))
        #expect(Self.done(.original, source: nil).meets(.original))
    }
}
