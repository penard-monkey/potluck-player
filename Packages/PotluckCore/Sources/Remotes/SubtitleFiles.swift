// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// One subtitle stream of a copy, kept as a file of its own on the device:
/// beside a download, or for the stream playing now. What the player needs
/// to list it as a track, and the file's name in its folder, which is the
/// stream's index and its format, never a title.
public struct SubtitleFile: Codable, Sendable, Equatable {
    /// The server's index of the stream in the copy (`SourceStream.index`).
    public let index: Int
    /// The language as the server gives it ("eng"), when it does.
    public let language: String?
    /// The stream's own title, when it has one.
    public let title: String?
    public let isForced: Bool
    public let isDefault: Bool
    /// For the hard of hearing (SDH, CC). Not saved before 0.8.0, so a
    /// download from before reads it as false.
    public let isHearingImpaired: Bool
    public let fileName: String

    public init(
        index: Int, language: String?, title: String?, isForced: Bool, isDefault: Bool, isHearingImpaired: Bool = false,
        fileName: String
    ) {
        self.index = index
        self.language = language
        self.title = title
        self.isForced = isForced
        self.isDefault = isDefault
        self.isHearingImpaired = isHearingImpaired
        self.fileName = fileName
    }

    private enum CodingKeys: String, CodingKey {
        case index, language, title, isForced, isDefault, isHearingImpaired, fileName
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        index = try values.decode(Int.self, forKey: .index)
        language = try values.decodeIfPresent(String.self, forKey: .language)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        isForced = try values.decode(Bool.self, forKey: .isForced)
        isDefault = try values.decode(Bool.self, forKey: .isDefault)
        isHearingImpaired = try values.decodeIfPresent(Bool.self, forKey: .isHearingImpaired) ?? false
        fileName = try values.decode(String.self, forKey: .fileName)
    }
}

extension SourceStream {
    /// The format the server is asked to hand a text subtitle stream over
    /// in: ASS keeps its styling, anything else becomes SubRip, which every
    /// engine reads. Nil for pictures and for streams that are not
    /// subtitles.
    public var subtitleFileFormat: String? {
        guard kind == .subtitle, isTextSubtitle else { return nil }
        switch codec?.lowercased() {
        case "ass", "ssa": return "ass"
        default: return "srt"
        }
    }
}

/// Which subtitle streams of a copy have to come as files of their own.
public enum SubtitleSelection: Sendable {
    /// Those beside the video on the server: the file as it is already
    /// carries the others.
    case external
    /// Every text stream, inside the video or beside it: a converted
    /// stream carries none.
    case allText

    /// The streams of `streams` this selects, in the server's order.
    public func streams(in streams: [SourceStream]) -> [SourceStream] {
        streams.filter { stream in
            guard stream.subtitleFileFormat != nil else { return false }
            switch self {
            case .external: return stream.isExternal
            case .allText: return true
            }
        }
    }
}

extension RemoteConnection {
    /// Fetches subtitle streams of a copy into `folder` (made if missing),
    /// one file each, named by index and format. Gives those it wrote and
    /// whether any could not be fetched. A stream that fails is left out;
    /// the others are kept. Nothing about them is logged here.
    public func fetchSubtitles(
        _ streams: [SourceStream], itemID: String, mediaSourceID: String?, into folder: URL,
        timeout: Duration = .seconds(60)
    ) async throws -> (files: [SubtitleFile], missed: Int) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var files: [SubtitleFile] = []
        var missed = 0
        for stream in streams {
            try Task.checkCancellation()
            guard let format = stream.subtitleFileFormat,
                  let url = subtitleURL(itemID: itemID, mediaSourceID: mediaSourceID, streamIndex: stream.index, format: format)
            else { continue }
            do {
                let data = try await fetch(url, timeout: timeout)
                guard !data.isEmpty else {
                    missed += 1
                    continue
                }
                let name = "\(stream.index).\(format)"
                try data.write(to: folder.appending(path: name), options: .atomic)
                files.append(SubtitleFile(
                    index: stream.index, language: stream.language, title: stream.title,
                    isForced: stream.isForced, isDefault: stream.isDefault, isHearingImpaired: stream.isHearingImpaired,
                    fileName: name
                ))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                missed += 1
            }
        }
        return (files, missed)
    }
}
