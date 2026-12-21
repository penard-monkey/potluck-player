// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes
import Testing

/// What a server's conversion does to a picture, by kind of picture and
/// the server's Transcoding settings, as Jellyfin 12.4 decides it.
@Suite struct ConvertedPictureTests {
    private let sdr = VideoInfo(width: 1920, height: 800, range: "SDR", rangeType: "SDR")
    private let hdr10 = VideoInfo(width: 3840, height: 1600, range: "HDR", rangeType: "HDR10")
    private let hlg = VideoInfo(width: 3840, height: 2160, range: "HDR", rangeType: "HLG")
    private let dolbyVision5 = VideoInfo(width: 3840, height: 1600, range: "HDR", rangeType: "DOVI")
    private let dolbyVision81 = VideoInfo(width: 3840, height: 1600, range: "HDR", rangeType: "DOVIWithHDR10Plus")
    private let dolbyVisionSDR = VideoInfo(width: 1920, height: 1080, range: "HDR", rangeType: "DOVIWithSDR")

    private let stock = ServerEncoding()
    private let mac = ServerEncoding(hardwareAcceleration: "videotoolbox", hardwareDecodingCodecs: ["h264", "hevc"])

    @Test func sdrIsNeverTouched() {
        for server in [stock, mac, ServerEncoding(hardwareAcceleration: "nvenc")] {
            #expect(sdr.converted(by: server) == .sdr)
            #expect(VideoInfo().converted(by: server) == .sdr)
            #expect(dolbyVisionSDR.converted(by: server) == .sdr)
        }
    }

    @Test func softwareConversionToneMapsEveryKindOfHDR() {
        for video in [hdr10, hlg, dolbyVision5, dolbyVision81] {
            #expect(video.converted(by: stock) == .toneMapped)
            #expect(video.converted(by: ServerEncoding(hardwareAcceleration: "")) == .toneMapped)
        }
    }

    @Test func aMacWithoutToneMappingTurnsDolbyVision5PurpleAndFadesTheRest() {
        #expect(dolbyVision5.converted(by: mac) == .wrongColours)
        #expect(hdr10.converted(by: mac) == .faded)
        #expect(hlg.converted(by: mac) == .faded)
        #expect(dolbyVision81.converted(by: mac) == .faded)
        #expect(ConvertedPicture.wrongColours.isOff && ConvertedPicture.faded.isOff)
        #expect(!ConvertedPicture.toneMapped.isOff && !ConvertedPicture.sdr.isOff)
    }

    @Test func videoToolboxToneMappingLeavesOutDolbyVision5() {
        var server = mac
        server.videoToolboxToneMapping = true
        #expect(hdr10.converted(by: server) == .toneMapped)
        #expect(hlg.converted(by: server) == .toneMapped)
        #expect(dolbyVision81.converted(by: server) == .toneMapped)
        #expect(dolbyVision5.converted(by: server) == .wrongColours)
        server.toneMapping = true
        #expect(dolbyVision5.converted(by: server) == .toneMapped)
    }

    @Test func aMacUsingNoHardwareConvertsInSoftware() {
        let server = ServerEncoding(hardwareAcceleration: "videotoolbox", hardwareEncoding: false, hardwareDecodingCodecs: [])
        #expect(dolbyVision5.converted(by: server) == .toneMapped)
    }

    @Test func intelsVPPToneMappingNeedsAnHDR10Base() {
        let server = ServerEncoding(hardwareAcceleration: "qsv", vppToneMapping: true)
        #expect(hdr10.converted(by: server) == .toneMapped)
        #expect(dolbyVision81.converted(by: server) == .toneMapped)
        #expect(dolbyVision5.converted(by: server) == .wrongColours)
        #expect(hlg.converted(by: server) == .faded)
    }

    @Test func otherHardwareToneMapsOnlyWhenAskedTo() {
        #expect(dolbyVision5.converted(by: ServerEncoding(hardwareAcceleration: "nvenc")) == .wrongColours)
        #expect(dolbyVision5.converted(by: ServerEncoding(hardwareAcceleration: "nvenc", toneMapping: true)) == .toneMapped)
    }

    @Test func dolbyVisionKinds() {
        #expect(dolbyVision5.isDolbyVisionOnly && !dolbyVision5.hasHDR10Base)
        #expect(dolbyVision81.hasHDR10Base && !dolbyVision81.isDolbyVisionOnly)
        #expect(VideoInfo(rangeType: "DOVIWithEL").hasHDR10Base)
        #expect(!hdr10.isDolbyVisionOnly)
    }

    @Test func theSettingsAreReadFromTheServerWithJellyfinsDefaults() async throws {
        let server = StubServer("encoding-settings") { key, _ in
            key.hasSuffix("/System/Configuration/encoding")
                ? .ok(#"{"HardwareAccelerationType":"VideoToolbox","EnableTonemapping":false,"EnableVideoToolboxTonemapping":true,"HardwareDecodingCodecs":["HEVC"],"TonemappingAlgorithm":"bt2390"}"#)
                : .json(404, "")
        }
        let remote = Remote(address: server.address(), serverID: "s", serverName: "", userID: "u", username: "", deviceID: "d")
        let connection = try RemoteConnection(credential: Credential(remote: remote, token: "t"), identity: ClientIdentity(deviceName: "tests"))
        let encoding = try await connection.encoding()
        #expect(encoding == ServerEncoding(
            hardwareAcceleration: "videotoolbox", videoToolboxToneMapping: true, hardwareEncoding: true, hardwareDecodingCodecs: ["hevc"]
        ))
    }
}
