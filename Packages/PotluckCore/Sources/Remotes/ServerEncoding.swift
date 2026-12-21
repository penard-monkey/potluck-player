// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Get

/// How a server converts video, as its Playback → Transcoding settings say
/// (`/System/Configuration/encoding`, which any signed-in account can
/// read). What decides whether an HDR or Dolby Vision film comes out of a
/// conversion with the right colours: see `VideoInfo.converted(by:)`.
public struct ServerEncoding: Codable, Sendable, Equatable {
    /// `none`, `videotoolbox`, `qsv`, `vaapi`, `nvenc`, `amf`, `rkmpp`,
    /// `v4l2m2m`, as the server says, in lower case.
    public var hardwareAcceleration: String
    /// "Enable tone mapping": the GPU's (Metal on a Mac, OpenCL, CUDA,
    /// Vulkan), which covers every kind of HDR, Dolby Vision 5 included.
    public var toneMapping: Bool
    /// "Enable VideoToolbox tone mapping", a Mac's own. Not for Dolby
    /// Vision without an HDR10 base (profile 5).
    public var videoToolboxToneMapping: Bool
    /// "Enable VPP tone mapping", Intel's. HDR10 and Dolby Vision with an
    /// HDR10 base only.
    public var vppToneMapping: Bool
    /// Hardware encoding is on.
    public var hardwareEncoding: Bool
    /// The codecs the hardware decodes ("hevc", "h264"…), in lower case.
    public var hardwareDecodingCodecs: [String]

    public init(
        hardwareAcceleration: String = "none", toneMapping: Bool = false, videoToolboxToneMapping: Bool = false,
        vppToneMapping: Bool = false, hardwareEncoding: Bool = true, hardwareDecodingCodecs: [String] = []
    ) {
        self.hardwareAcceleration = hardwareAcceleration.lowercased()
        self.toneMapping = toneMapping
        self.videoToolboxToneMapping = videoToolboxToneMapping
        self.vppToneMapping = vppToneMapping
        self.hardwareEncoding = hardwareEncoding
        self.hardwareDecodingCodecs = hardwareDecodingCodecs.map { $0.lowercased() }
    }

    /// The server's answer, with Jellyfin's names. A field it leaves out
    /// is Jellyfin's default.
    struct Answer: Decodable {
        let HardwareAccelerationType: String?
        let EnableTonemapping: Bool?
        let EnableVideoToolboxTonemapping: Bool?
        let EnableVppTonemapping: Bool?
        let EnableHardwareEncoding: Bool?
        let HardwareDecodingCodecs: [String]?

        var encoding: ServerEncoding {
            ServerEncoding(
                hardwareAcceleration: HardwareAccelerationType ?? "none",
                toneMapping: EnableTonemapping ?? false,
                videoToolboxToneMapping: EnableVideoToolboxTonemapping ?? false,
                vppToneMapping: EnableVppTonemapping ?? false,
                hardwareEncoding: EnableHardwareEncoding ?? true,
                hardwareDecodingCodecs: HardwareDecodingCodecs ?? []
            )
        }
    }
}

public extension RemoteConnection {
    /// The server's settings for converting video. Read only; asked only
    /// for a film or episode in HDR, since nothing else depends on them.
    func encoding(timeout: Duration = .seconds(4)) async throws -> ServerEncoding {
        let answer: ServerEncoding.Answer = try await decoded(
            for: Request<Data>(path: "/System/Configuration/encoding"), timeout: timeout
        )
        return answer.encoding
    }
}
