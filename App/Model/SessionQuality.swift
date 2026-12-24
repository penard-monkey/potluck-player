// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import Remotes

/// The quality chosen until the app quits: from a Play button held (its
/// "Play At" menu) or the player's Quality menu, it is what every later
/// playback asks for (another title, the next episode, a playlist, another
/// copy after a server stops), over the setting for the kind of network.
/// It is kept in memory only, so quitting the app, or the system ending
/// it, goes back to the setting; going to the background does not.
/// Downloads choose their own size, and AirPlay fetches its own stream.
extension AppModel {
    static var sessionQualityAtLaunch: QualityChoice {
        #if DEBUG
        forgetSoundOfEarlierRuns()
        if let launchQuality { return .level(launchQuality) }
        #endif
        return PlaybackSettings.audioOnly ? .level(.audioOnly) : .automatic
    }

    /// The setting a file on this server would play at, for the network
    /// it is reached on now.
    func qualitySetting(on remoteID: RemoteID) -> StreamLevel {
        PlaybackSettings.quality(for: address(of: remoteID)?.network ?? .local)
    }
}

/// What a Play button's menu needs of the file it would play: its server,
/// picture and bitrate, to say which sizes it is already lighter than.
struct PlayableFile {
    let remoteID: RemoteID
    let width: Int?
    let height: Int?
    let bitrate: Int?
    /// Its picture, for whether the server's conversion keeps an HDR
    /// film's colours (`AppModel.convertedPicture`).
    let video: VideoInfo?

    init(_ copy: MovieCopy) {
        let source = copy.sources.first
        self.init(remoteID: copy.id.remoteID, video: source?.video, size: source?.sizeInBytes, runtime: copy.runtime)
    }

    init(_ copy: EpisodeCopy) {
        let source = copy.sources.first
        self.init(remoteID: copy.id.remoteID, video: source?.video, size: source?.sizeInBytes, runtime: copy.runtime)
    }

    init?(_ entry: LibraryEntry) {
        guard let copy = entry.nearestCopy else { return nil }
        self.init(copy)
    }

    init?(_ episode: EpisodeEntry) {
        guard let copy = episode.nearestCopy else { return nil }
        self.init(copy)
    }

    private init(remoteID: RemoteID, video: VideoInfo?, size: Int64?, runtime: TimeInterval?) {
        self.remoteID = remoteID
        self.video = video
        width = video?.width
        height = video?.height
        bitrate = Self.bitrate(size: size, runtime: runtime)
    }

    /// A file's average bitrate, in bits a second, from its size and length.
    static func bitrate(size: Int64?, runtime: TimeInterval?) -> Int? {
        guard let size, let runtime, runtime > 0, size > 0 else { return nil }
        return Int(Double(size) * 8 / runtime)
    }
}
