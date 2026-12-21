// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// A converted stream's media playlist, as Jellyfin writes it: the whole
/// list of segments up front (a VOD list), an initialisation segment
/// (`EXT-X-MAP`) and fragmented MP4 segments, each a few seconds long.
///
/// The addresses carry the token: never log one.
public struct HLSMediaPlaylist: Sendable, Equatable {
    public struct Segment: Sendable, Equatable {
        public let url: URL
        public let duration: TimeInterval
    }

    /// The initialisation segment, which every fragment needs before it.
    public let initURL: URL
    public let segments: [Segment]

    public var duration: TimeInterval { segments.reduce(0) { $0 + $1.duration } }

    /// The segments' lengths, which say whether two playlists cut the same
    /// way (the same file at the same level).
    public var durations: [TimeInterval] { segments.map(\.duration) }

    public init(initURL: URL, segments: [Segment]) {
        self.initURL = initURL
        self.segments = segments
    }

    /// Reads a media playlist. Nil when it has no initialisation segment,
    /// no segments, or no end (a list still being written).
    public init?(_ text: String, relativeTo base: URL) {
        var initURL: URL?
        var segments: [Segment] = []
        var pendingDuration: TimeInterval?
        var ended = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-MAP:") {
                guard let uri = Self.attribute("URI", in: line) else { return nil }
                initURL = URL(string: uri, relativeTo: base)?.absoluteURL
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count).split(separator: ",").first ?? ""
                pendingDuration = TimeInterval(value.trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("#EXT-X-ENDLIST") {
                ended = true
            } else if !line.hasPrefix("#") {
                guard let duration = pendingDuration, let url = URL(string: line, relativeTo: base)?.absoluteURL else { return nil }
                segments.append(Segment(url: url, duration: duration))
                pendingDuration = nil
            }
        }
        guard let initURL, !segments.isEmpty, ended else { return nil }
        self.init(initURL: initURL, segments: segments)
    }

    /// The first variant a master playlist lists, as an absolute address.
    public static func variant(inMaster text: String, relativeTo base: URL) -> URL? {
        var sawStream = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                sawStream = true
            } else if sawStream, !line.isEmpty, !line.hasPrefix("#") {
                return URL(string: line, relativeTo: base)?.absoluteURL
            }
        }
        return nil
    }

    private static func attribute(_ name: String, in line: String) -> String? {
        guard let range = line.range(of: "\(name)=\"") else { return nil }
        let rest = line[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }
}

/// A sound or subtitle stream in a copy's file, as the server read it.
public struct SourceStream: Decodable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case audio, subtitle, other
    }

    /// The server's index of the stream in the file, which a converted
    /// stream is asked for by.
    public let index: Int
    public let kind: Kind
    /// The language as the file gives it ("eng"), when it does.
    public let language: String?
    /// The server's name for it ("English - AAC - Stereo - Default").
    public let displayTitle: String?
    public let title: String?
    public let isForced: Bool
    public let isDefault: Bool
    /// The server's name for the stream's format ("subrip", "ass",
    /// "pgssub"), when it says.
    public let codec: String?
    /// A subtitle file beside the video on the server, not inside it: the
    /// file as it is never carries it.
    public let isExternal: Bool
    /// Subtitles as text (SubRip, ASS, WebVTT...), which the server can
    /// hand over as a file of their own. Pictures (PGS, DVD) it cannot.
    public let isTextSubtitle: Bool
    /// How many channels a sound stream has, when the server says.
    public let channels: Int?

    public init(
        index: Int, kind: Kind, language: String?, displayTitle: String?, title: String? = nil, isForced: Bool, isDefault: Bool,
        codec: String? = nil, isExternal: Bool = false, isTextSubtitle: Bool? = nil, channels: Int? = nil
    ) {
        self.channels = channels
        self.index = index
        self.kind = kind
        self.language = language
        self.displayTitle = displayTitle
        self.title = title
        self.isForced = isForced
        self.isDefault = isDefault
        self.codec = codec
        self.isExternal = isExternal
        self.isTextSubtitle = kind == .subtitle && (isTextSubtitle ?? Self.isText(codec: codec))
    }

    private enum CodingKeys: String, CodingKey {
        case Index, `Type`, Language, DisplayTitle, Title, IsForced, IsDefault, Codec, IsExternal, IsTextSubtitleStream, Channels
    }

    /// Subtitle formats made of pictures, which can only be shown from the
    /// file or drawn into a converted stream.
    static let pictureCodecs: Set<String> = [
        "pgssub", "pgs", "hdmv_pgs_subtitle", "sup", "dvdsub", "dvd_subtitle", "vobsub", "dvbsub", "dvb_subtitle",
        "xsub", "dvb_teletext", "idx", "sub",
    ]

    /// Whether a subtitle format is text, when the server does not say.
    /// One it does not name is taken for text, as most are.
    static func isText(codec: String?) -> Bool {
        guard let codec = codec?.lowercased(), !codec.isEmpty else { return true }
        return !pictureCodecs.contains(codec)
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        index = try values.decode(Int.self, forKey: .Index)
        switch try values.decodeIfPresent(String.self, forKey: .Type) {
        case "Audio": kind = .audio
        case "Subtitle": kind = .subtitle
        default: kind = .other
        }
        language = try values.decodeIfPresent(String.self, forKey: .Language)
        displayTitle = try values.decodeIfPresent(String.self, forKey: .DisplayTitle)
        title = try values.decodeIfPresent(String.self, forKey: .Title)
        isForced = try values.decodeIfPresent(Bool.self, forKey: .IsForced) ?? false
        isDefault = try values.decodeIfPresent(Bool.self, forKey: .IsDefault) ?? false
        codec = try values.decodeIfPresent(String.self, forKey: .Codec)
        isExternal = try values.decodeIfPresent(Bool.self, forKey: .IsExternal) ?? false
        let saysText = try values.decodeIfPresent(Bool.self, forKey: .IsTextSubtitleStream)
        isTextSubtitle = kind == .subtitle && (saysText ?? Self.isText(codec: codec))
        channels = try values.decodeIfPresent(Int.self, forKey: .Channels)
    }

    /// The sound track the server's sound-only stream (`/Audio`) carries:
    /// it names none to its converter, which takes its own, as ffmpeg
    /// does: the one marked default, then the most channels, then the
    /// first. Nil when there is no sound.
    public static func serversOwnSound(in streams: [SourceStream]) -> SourceStream? {
        let sound = streams.filter { $0.kind == .audio && !$0.isExternal }
        return sound.max { a, b in
            if a.isDefault != b.isDefault { return !a.isDefault }
            if (a.channels ?? 0) != (b.channels ?? 0) { return (a.channels ?? 0) < (b.channels ?? 0) }
            return a.index > b.index
        }
    }
}
