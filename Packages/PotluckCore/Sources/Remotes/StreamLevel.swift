// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// How heavy a stream is: the file as it is, or the server's conversion at
/// a bitrate. The player's Quality menu offers these, and downloads of a
/// smaller size are made at one of them.
///
/// A converted level is the server's HLS (`master.m3u8`): H.264 and AAC in
/// fragmented MP4 segments of six seconds, within the level's bitrate and
/// picture size.
///
/// `audioOnly` is the sound alone, AAC in the same segments: no picture at
/// all when the server's own choice of sound track is the one wanted,
/// else a tiny picture the player keeps out of sight (see
/// `RemoteConnection.hlsStreamURL`).
public enum StreamLevel: String, Codable, Sendable, CaseIterable, Identifiable {
    case original
    case mbps20 = "20mbps"
    case mbps10 = "10mbps"
    case mbps6 = "6mbps"
    case mbps3 = "3mbps"
    case mbps1_5 = "1.5mbps"
    case kbps720 = "720kbps"
    case audioOnly = "audio"

    public var id: String { rawValue }

    /// The converted levels, heaviest first.
    public static let converted: [StreamLevel] = allCases.filter { $0 != .original }

    /// What a screen shows ("6 Mbps").
    public var label: String {
        switch self {
        case .original: "Original"
        case .mbps20: "20 Mbps"
        case .mbps10: "10 Mbps"
        case .mbps6: "6 Mbps"
        case .mbps3: "3 Mbps"
        case .mbps1_5: "1.5 Mbps"
        case .kbps720: "720 kbps"
        case .audioOnly: "Audio Only"
        }
    }

    /// The largest picture, for a screen ("1080p").
    public var pictureLabel: String? {
        guard let conversion, !conversion.isAudioOnly else { return nil }
        return "\(conversion.maxHeight)p"
    }

    /// The sound alone, with no picture to show.
    public var isAudioOnly: Bool { self == .audioOnly }

    /// What the server is asked to make. Nil for the original.
    public var conversion: Conversion? {
        switch self {
        case .original: nil
        case .mbps20: Conversion(bitrate: 20_000_000, maxWidth: 1920, maxHeight: 1080, audioBitrate: 256_000, audioChannels: 6)
        case .mbps10: Conversion(bitrate: 10_000_000, maxWidth: 1920, maxHeight: 1080, audioBitrate: 256_000, audioChannels: 6)
        case .mbps6: Conversion(bitrate: 6_000_000, maxWidth: 1920, maxHeight: 1080, audioBitrate: 192_000, audioChannels: 2)
        case .mbps3: Conversion(bitrate: 3_000_000, maxWidth: 1280, maxHeight: 720, audioBitrate: 160_000, audioChannels: 2)
        case .mbps1_5: Conversion(bitrate: 1_500_000, maxWidth: 854, maxHeight: 480, audioBitrate: 128_000, audioChannels: 2)
        case .kbps720: Conversion(bitrate: 720_000, maxWidth: 640, maxHeight: 360, audioBitrate: 96_000, audioChannels: 2)
        case .audioOnly: Conversion.audioOnly
        }
    }

    /// What is actually played or downloaded for a file with this picture
    /// and average bitrate (bits a second): the original when it is no
    /// heavier than the level, in picture and in bitrate, since converting
    /// would only lose quality. A file whose size or bitrate the server
    /// never gave is converted. Audio only is always converted: the file
    /// as it is has its picture.
    public func resolved(width: Int?, height: Int?, bitrate: Int?) -> StreamLevel {
        guard let conversion, !conversion.isAudioOnly, let width, let height, let bitrate, width > 0, height > 0, bitrate > 0 else { return self }
        let fits = width <= conversion.maxWidth && height <= conversion.maxHeight && bitrate <= conversion.bitrate
        return fits ? .original : self
    }

    /// The level a launch request or a setting names: "original", "6mbps",
    /// "1.5mbps", "720kbps", "audio" (or "audioonly"), in any case, with
    /// or without spaces.
    public init?(name: String) {
        let folded = name.lowercased().replacingOccurrences(of: " ", with: "")
        if folded == "audioonly" || folded == "audio-only" {
            self = .audioOnly
            return
        }
        guard let level = StreamLevel(rawValue: folded) else { return nil }
        self = level
    }

    /// The limits a conversion is made within.
    public struct Conversion: Sendable, Equatable {
        /// Picture and sound together, in bits a second.
        public let bitrate: Int
        public let maxWidth: Int
        public let maxHeight: Int
        public let audioBitrate: Int
        public let audioChannels: Int
        /// The sound alone: what the picture limits give is only the
        /// tiny picture a stream carries when the server cannot leave it
        /// out (another sound track than its own choice).
        public var isAudioOnly = false

        /// Audio only: stereo AAC at 160 kbps, and when a picture cannot
        /// be left out, 160 by 90 at 40 kbps (measured on the dev
        /// servers: about a fifth more bytes than the sound alone).
        public static let audioOnly = Conversion(
            bitrate: 200_000, maxWidth: 160, maxHeight: 90, audioBitrate: 160_000, audioChannels: 2, isAudioOnly: true
        )

        public var videoBitrate: Int { bitrate - audioBitrate }

        /// The most bytes a second of it can take.
        public var bytesPerSecond: Int { bitrate / 8 }
    }
}
