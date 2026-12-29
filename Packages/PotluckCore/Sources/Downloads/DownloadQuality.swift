// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes

/// The size a film or an episode is downloaded at.
///
/// `original` is the file as the server holds it. The others are the
/// server's conversion at a streaming level (`StreamLevel`), fetched as
/// HLS segments and joined into one MP4 on the device: smaller, playable
/// anywhere, with one sound track and none of the file's subtitles: its
/// text subtitles are kept beside it as files of their own. `audio` is
/// the sound alone (`StreamLevel.audioOnly`), joined the same way.
public enum DownloadQuality: String, Codable, Sendable, CaseIterable, Identifiable {
    case p480 = "480p"
    case p720 = "720p"
    case p1080 = "1080p"
    case original
    case audio

    /// What a download is made at unless the person picks another.
    public static let standard = DownloadQuality.p1080

    /// The file as it is, then the conversions by size, then sound alone.
    public static let bestFirst: [DownloadQuality] = [.original, .p1080, .p720, .p480, .audio]

    /// The more, the larger: sound alone is 0.
    var rank: Int { Self.bestFirst.count - 1 - Self.bestFirst.firstIndex(of: self)! }

    /// Sizes in the order they are fetched in, the lighter first, each once.
    public static func lighterFirst(_ sizes: [DownloadQuality]) -> [DownloadQuality] {
        bestFirst.reversed().filter(sizes.contains)
    }

    public var id: String { rawValue }

    /// The streaming level a size is made at.
    public var level: StreamLevel {
        switch self {
        case .p480: .mbps1_5
        case .p720: .mbps3
        case .p1080: .mbps6
        case .original: .original
        case .audio: .audioOnly
        }
    }

    /// What the conversion is asked for. Nil for the original.
    public var conversion: StreamLevel.Conversion? { level.conversion }

    /// What is actually downloaded for a file with this picture, size and
    /// length: the original when it is no heavier than the size asked for,
    /// in picture and in bitrate, since converting would only lose quality.
    /// A file the server never measured is converted. Audio only is
    /// always converted.
    public func resolved(for video: VideoInfo?, sizeInBytes: Int64? = nil, runtime: TimeInterval? = nil) -> DownloadQuality {
        level.resolved(width: video?.width, height: video?.height, bitrate: Self.bitrate(sizeInBytes: sizeInBytes, runtime: runtime))
            == .original ? .original : self
    }

    /// A file's average bitrate, in bits a second, from its size and length.
    public static func bitrate(sizeInBytes: Int64?, runtime: TimeInterval?) -> Int? {
        guard let sizeInBytes, let runtime, runtime > 0, sizeInBytes > 0 else { return nil }
        return Int(Double(sizeInBytes) * 8 / runtime)
    }
}
