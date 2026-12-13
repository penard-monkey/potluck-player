// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation

/// The size a film or an episode is downloaded at.
///
/// `original` is the file as the server holds it. The others are converted
/// by the server while they are fetched (H.264 and AAC in an MP4), so they
/// are smaller and play anywhere, but keep one sound track and no
/// subtitles.
public enum DownloadQuality: String, Codable, Sendable, CaseIterable, Identifiable {
    case p480 = "480p"
    case p720 = "720p"
    case p1080 = "1080p"
    case original

    /// What a download is made at unless the person picks another.
    public static let standard = DownloadQuality.p1080

    public var id: String { rawValue }

    /// What the conversion is asked for. Nil for the original.
    public var conversion: Conversion? {
        switch self {
        case .p480: Conversion(maxWidth: 854, maxHeight: 480, videoBitrate: 1_500_000, audioBitrate: 128_000, audioChannels: 2)
        case .p720: Conversion(maxWidth: 1280, maxHeight: 720, videoBitrate: 3_500_000, audioBitrate: 192_000, audioChannels: 2)
        case .p1080: Conversion(maxWidth: 1920, maxHeight: 1080, videoBitrate: 8_000_000, audioBitrate: 384_000, audioChannels: 6)
        case .original: nil
        }
    }

    /// What is actually downloaded for a file with this picture: the
    /// original when the size asked for is not smaller than the file
    /// itself, since converting would only lose quality. A file whose size
    /// the server never read is converted.
    public func resolved(for video: VideoInfo?) -> DownloadQuality {
        guard let conversion, let width = video?.width, let height = video?.height, width > 0, height > 0 else {
            return self
        }
        return width <= conversion.maxWidth && height <= conversion.maxHeight ? .original : self
    }

    /// The limits a converted download is made within.
    public struct Conversion: Sendable, Equatable {
        public let maxWidth: Int
        public let maxHeight: Int
        public let videoBitrate: Int
        public let audioBitrate: Int
        public let audioChannels: Int

        /// The most bytes a second of it can take.
        public var bytesPerSecond: Int { (videoBitrate + audioBitrate) / 8 }

        /// The container the server makes. An MP4 made on the fly is
        /// fragmented, which keeps its length readable; a Matroska file made
        /// the same way has none, and players cannot seek in it.
        public static let container = "mp4"
    }
}
