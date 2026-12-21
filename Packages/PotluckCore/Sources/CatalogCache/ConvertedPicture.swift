// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes

/// What the server's conversion (any level below Original, and downloads
/// at a smaller size) does to a file's picture.
///
/// A Jellyfin conversion is always SDR H.264: an HDR or Dolby Vision
/// source is tone-mapped to SDR, never kept in HDR. Whether that works
/// depends on the server's settings, which no request can change:
///
/// - With no hardware acceleration, Jellyfin's own software filter
///   (`tonemapx`) always tone-maps, Dolby Vision 5 included, which it
///   reshapes with the file's metadata. Right colours.
/// - With hardware acceleration, only the tone mapping switched on in the
///   server's Transcoding settings runs. With none of them, the picture is
///   passed through as it is and labelled SDR: HDR10, HLG and Dolby Vision
///   with an HDR10 base look faded, and Dolby Vision 5 (IPT, with no base
///   any player can read without its metadata) turns purple and green.
///   On a Mac (VideoToolbox), "VideoToolbox tone mapping" leaves out Dolby
///   Vision 5; only "Enable tone mapping" (Metal) covers it.
///
/// This mirrors Jellyfin 12.4's `EncodingHelper`; see AGENTS.md, "HDR and
/// Dolby Vision".
public enum ConvertedPicture: String, Sendable, Equatable {
    /// SDR to begin with: converted as it is.
    case sdr
    /// HDR tone-mapped to SDR by the server: right colours.
    case toneMapped
    /// HDR passed through untouched: right hues, but faded and flat.
    case faded
    /// Dolby Vision 5 passed through untouched: purple and green.
    case wrongColours

    /// Colours a person would notice are off.
    public var isOff: Bool { self == .faded || self == .wrongColours }
}

public extension VideoInfo {
    /// Dolby Vision with nothing else under it (profile 5): only a player
    /// that reads its metadata shows the right colours.
    var isDolbyVisionOnly: Bool {
        rangeType?.uppercased() == "DOVI"
    }

    /// Dolby Vision whose base is HDR10 (profiles 7 and 8.1), which a
    /// server's tone mapping for HDR10 handles.
    var hasHDR10Base: Bool {
        guard let type = rangeType?.uppercased() else { return false }
        return type.hasPrefix("DOVIWITHHDR10") || type.hasPrefix("DOVIWITHEL")
    }

    /// What a server with these settings makes of this picture when it
    /// converts it.
    func converted(by server: ServerEncoding) -> ConvertedPicture {
        guard isHDR else { return .sdr }
        if rangeType?.uppercased() == "DOVIWITHSDR" { return .sdr }
        let type = rangeType?.uppercased() ?? ""
        let hdr10Like = type == "HDR10" || type == "HDR10PLUS" || hasHDR10Base
        let mapped: Bool
        switch server.hardwareAcceleration {
        case "", "none":
            mapped = true
        case "videotoolbox":
            // With neither hardware encoding nor decoding in use, Jellyfin
            // takes its software way, which tone-maps.
            let usesHardware = server.hardwareEncoding || !server.hardwareDecodingCodecs.isEmpty
            let videoToolbox = server.videoToolboxToneMapping && (hdr10Like || type == "HLG" || type == "DOVIINVALID")
            mapped = !usesHardware || videoToolbox || server.toneMapping
        case "qsv", "vaapi":
            mapped = (server.vppToneMapping && hdr10Like) || server.toneMapping
        default:
            mapped = server.toneMapping
        }
        if mapped { return .toneMapped }
        return isDolbyVisionOnly ? .wrongColours : .faded
    }
}
