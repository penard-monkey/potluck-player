// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Remotes

/// Where a title plays from: one of its downloaded versions, or a server.
public enum PlaybackSource: Sendable, Equatable {
    case download(Download)
    /// A server's copy, at the size picked.
    case stream

    /// The version, when it is one.
    public var download: Download? {
        if case let .download(download) = self { download } else { nil }
    }
}

extension Sequence<Download> {
    /// Of one title's versions, what a playback takes: the one rule, asked
    /// wherever a playback is chosen.
    ///
    /// `pick` is the size the person picked (a Play button's "Play At", the
    /// player's Quality menu), nil for automatic. `canStream` is whether a
    /// server holding the title answers and has not failed this playback.
    ///
    /// - Automatic: the best version (`versionToPlay`), else a stream.
    /// - A size: the version of that size, else a stream at it, else the
    ///   closest version.
    /// - Audio only: the version of sound alone, else the best, whose picture
    ///   the player leaves out. No stream while something is on the device.
    ///
    /// With nothing finished it is a stream, whatever `canStream` says: only
    /// a server can have it.
    public func source(picking pick: StreamLevel?, canStream: Bool, languages: [String] = []) -> PlaybackSource {
        let finished = filter(\.isDone)
        guard let best = finished.versionToPlay(languages: languages) else { return .stream }
        guard let pick else { return .download(best) }
        if let exact = finished.filter({ $0.isAt(pick) }).versionToPlay(languages: languages) { return .download(exact) }
        if pick.isAudioOnly { return .download(best) }
        if canStream { return .stream }
        // Sound alone only when it is all there is.
        let pictures = finished.filter { $0.effectiveQuality != .audio }
        guard let nearest = pictures.map({ $0.distance(from: pick) }).min() else { return .download(best) }
        return .download(pictures.filter { $0.distance(from: pick) == nearest }.versionToPlay(languages: languages) ?? best)
    }
}

extension Download {
    /// Whether this version is what picking `level` asks for: made at it,
    /// or the file as it is when a stream at that level would be too
    /// (`StreamLevel.resolved`).
    public func isAt(_ level: StreamLevel) -> Bool {
        if effectiveQuality.level == level { return true }
        guard effectiveQuality == .original else { return false }
        return level.playsAsItIs(
            width: sourceWidth, height: sourceHeight, bitrate: DownloadQuality.bitrate(sizeInBytes: bytesWritten, runtime: runtime)
        )
    }

    /// How many sizes of picture lie between this version and `level`.
    fileprivate func distance(from level: StreamLevel) -> Int {
        let steps = [360, 480, 720, 1080, 2160]
        func step(_ lines: Int) -> Int { steps.firstIndex { $0 >= lines } ?? steps.count - 1 }
        return abs(step(pictureClass) - step(level.conversion?.maxHeight ?? 2160))
    }
}
