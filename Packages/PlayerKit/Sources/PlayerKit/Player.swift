// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// The small interface every playback engine sits behind, so the engine can
/// change without touching the rest of the app.
///
/// An engine conforms to this protocol and keeps its own library (VLCKit,
/// MPVKit) out of the rest of the app. `PlayerEngine.makePlayer()` creates
/// one, and `PlayerView` shows its picture.
@MainActor
public protocol Player: AnyObject {
    /// Position reports and the ended and failed events, in order.
    ///
    /// The stream has one consumer. It finishes when the player is torn down.
    var events: AsyncStream<PlayerEvent> { get }

    /// The last known position in the current stream.
    var position: Duration { get }

    /// Starts playing `url` from `position`, replacing whatever was playing.
    func play(_ url: URL, from position: Duration)

    /// The same, with subtitle files of the stream's own beside it: once
    /// the stream opens they are among its `subtitleTracks`, none of them
    /// shown until chosen. An engine that cannot take them plays the
    /// stream without them.
    func play(_ url: URL, from position: Duration, subtitles: [ExternalSubtitle])

    /// The same, with the shape to show the picture in (width over
    /// height), for a stream that may not give it to the engine: a server's
    /// conversion of a file whose pixels are not square. Nil leaves it to
    /// the stream. An engine that finds the shape by itself ignores it.
    func play(_ url: URL, from position: Duration, subtitles: [ExternalSubtitle], shape: Double?)

    /// Carries on after `pause()`. Does nothing when nothing is loaded.
    func resume()

    func pause()

    /// Moves to `position`. Returns once the engine has accepted the seek; the
    /// new position then arrives as a `PlayerEvent.position`.
    func seek(to position: Duration) async

    /// Stops playing and lets go of the stream. `play` can be called again.
    func stop()

    /// The subtitles in the current stream. Empty until the stream has
    /// opened (`PlayerEvent.tracksLoaded`).
    var subtitleTracks: [PlayerTrack] { get }

    /// Shows the subtitle track with this `id`, or none when `id` is nil.
    func selectSubtitleTrack(_ id: PlayerTrack.ID?)

    /// The sound tracks in the current stream. Empty until the stream has
    /// opened.
    var audioTracks: [PlayerTrack] { get }

    /// Plays the sound track with this `id`.
    func selectAudioTrack(_ id: PlayerTrack.ID)

    /// The stream's own chapters, in order. Empty when it has none, and
    /// until the stream has opened.
    var chapters: [PlayerChapter] { get }

    /// The playback speed, 1 being normal. It stays as set when the player
    /// moves to another stream.
    var rate: Double { get }

    /// Plays at this speed, keeping the pitch of voices.
    func setRate(_ rate: Double)

    /// The player's own volume, below the device's: how loud it seems, 1
    /// being the sound as it is (`PlayerVolume`). It stays as set when the
    /// player moves to another stream.
    var volume: Double { get }

    /// Plays at this volume, from 0 to 1.
    func setVolume(_ volume: Double)

    /// Whether the engine can even out loudness (`nightMode`).
    var offersNightMode: Bool { get }

    /// Whether loudness is evened out: loud scenes come down, quiet ones
    /// come up a little. It stays as set, like the volume.
    var nightMode: Bool { get }

    func setNightMode(_ isOn: Bool)

    /// A number that changes whenever the engine takes in more of the
    /// stream, to tell a slow server from a dead one. It means nothing by
    /// itself. Nil while the engine cannot say: before the stream has
    /// opened, or never.
    func intake() async -> Double?
}

/// What an engine that cannot do these gets: one sound track it does not
/// list, no chapters, normal speed only, and the sound as it is. The screens then leave the
/// choices out. mpv and VLC give their own.
extension Player {
    public func play(_ url: URL, from position: Duration, subtitles _: [ExternalSubtitle]) {
        play(url, from: position)
    }

    public func play(_ url: URL, from position: Duration, subtitles: [ExternalSubtitle], shape _: Double?) {
        play(url, from: position, subtitles: subtitles)
    }

    public var audioTracks: [PlayerTrack] { [] }
    public func selectAudioTrack(_: PlayerTrack.ID) {}
    public var chapters: [PlayerChapter] { [] }
    public var rate: Double { 1 }
    public func setRate(_: Double) {}
    public var volume: Double { 1 }
    public func setVolume(_: Double) {}
    public var offersNightMode: Bool { false }
    public var nightMode: Bool { false }
    public func setNightMode(_: Bool) {}
    public func intake() async -> Double? { nil }
}

/// A subtitle file on the device that goes with a stream: one the server
/// keeps beside the video, or one taken out of it for a download. What the
/// file does not say of itself comes with it.
public struct ExternalSubtitle: Sendable, Equatable {
    /// A file on the device.
    public let url: URL
    /// The stream's own title, when it has one.
    public let title: String?
    /// The language as the server gives it ("eng", "pt-br"), when it does.
    public let language: String?
    public let isForced: Bool
    public let isDefault: Bool
    /// For the hard of hearing (SDH, CC): the sounds are written too.
    public let isHearingImpaired: Bool

    public init(
        url: URL, title: String? = nil, language: String? = nil, isForced: Bool = false, isDefault: Bool = false,
        isHearingImpaired: Bool = false
    ) {
        self.url = url
        self.title = title
        self.language = language
        self.isForced = isForced
        self.isDefault = isDefault
        self.isHearingImpaired = isHearingImpaired
    }
}

/// One selectable track in a stream. The `id` is the engine's own and only
/// means something to the player it came from.
public struct PlayerTrack: Sendable, Equatable, Identifiable {
    public let id: Int
    /// What a screen shows: the language and the track's own title.
    public let name: String
    /// The track's language as a two-letter code where there is one ("en"),
    /// else the stream's own code. Nil when the stream does not say.
    public let language: String?
    /// The language with the script and region the stream gives
    /// ("pt-BR", "zh-Hant"), else the same as `language`.
    public let languageTag: String?
    /// A forced track only has what must be read whatever the language,
    /// such as signs and dialogue in another language than the rest.
    public let isForced: Bool
    /// The stream marks it as the one to play when nothing else is chosen.
    public let isDefault: Bool
    public let isSelected: Bool
    /// Subtitles for the hard of hearing (SDH, CC), which write the sounds
    /// too.
    public let isHearingImpaired: Bool

    public init(
        id: Int, name: String, language: String? = nil, isForced: Bool = false, isDefault: Bool = false,
        isSelected: Bool, languageTag: String? = nil, isHearingImpaired: Bool = false
    ) {
        self.id = id
        self.name = name
        self.language = TrackLanguage.code(languageTag) ?? language
        self.languageTag = languageTag ?? language
        self.isForced = isForced
        self.isDefault = isDefault
        self.isSelected = isSelected
        self.isHearingImpaired = isHearingImpaired
    }

    /// A track as an engine describes it: the name is made from the
    /// language and title, and the language code is made the same for
    /// every engine and stream.
    public init(
        id: Int, title: String?, languageCode: String?, isForced: Bool, isDefault: Bool, isSelected: Bool,
        isHearingImpaired: Bool = false, fallbackName: String
    ) {
        let tag = TrackLanguage.tag(languageCode)
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        // Many files say "Forced" or "SDH" only in the title.
        let isForced = isForced || title?.localizedCaseInsensitiveContains("forced") == true
        let isHearingImpaired = isHearingImpaired || title.map(Self.saysHearingImpaired) == true
        self.init(
            id: id,
            name: TrackLanguage.trackName(title: title, language: tag, isForced: isForced, isHearingImpaired: isHearingImpaired)
                ?? fallbackName,
            language: TrackLanguage.code(tag), isForced: isForced, isDefault: isDefault, isSelected: isSelected,
            languageTag: tag, isHearingImpaired: isHearingImpaired
        )
    }

    /// Whether a title marks subtitles for the hard of hearing: "SDH",
    /// "CC", "HI" as words of their own, or "hearing impaired".
    static func saysHearingImpaired(_ title: String) -> Bool {
        let words = title.uppercased().split { !$0.isLetter }
        return words.contains { ["SDH", "CC", "HOH"].contains($0) } || (words.count == 1 && words[0] == "HI")
            || title.localizedCaseInsensitiveContains("hearing impaired")
    }

    /// The same track, selected or not.
    public func selected(_ isSelected: Bool) -> PlayerTrack {
        PlayerTrack(
            id: id, name: name, language: language, isForced: isForced, isDefault: isDefault, isSelected: isSelected,
            languageTag: languageTag, isHearingImpaired: isHearingImpaired
        )
    }
}

extension [PlayerTrack] {
    /// The same tracks, with a number after names that would otherwise be
    /// the same ("English", "English 2").
    public func numberingDuplicates() -> [PlayerTrack] {
        var seen: [String: Int] = [:]
        return map { track in
            let count = (seen[track.name] ?? 0) + 1
            seen[track.name] = count
            guard count > 1 else { return track }
            return PlayerTrack(
                id: track.id, name: "\(track.name) \(count)", language: track.language,
                isForced: track.isForced, isDefault: track.isDefault, isSelected: track.isSelected,
                languageTag: track.languageTag, isHearingImpaired: track.isHearingImpaired
            )
        }
    }
}

/// A chapter of a stream: where it starts and its name, if it has one.
public struct PlayerChapter: Sendable, Equatable {
    public let start: Duration
    public let title: String?

    public init(start: Duration, title: String?) {
        self.start = start
        self.title = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }
}

extension [PlayerChapter] {
    /// The index of the chapter that `position` is in, if any.
    public func index(at position: Duration) -> Int? {
        lastIndex { $0.start <= position }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// A player that can save the frame on screen as a PNG, with the subtitles
/// drawn on it as the engine draws them: for checking how scripts render
/// where nothing can take a picture of the screen (the Mac). VLC can; this
/// build of mpv has no image encoder to save one.
public protocol FrameSavingPlayer: Player {
    /// Writes the frame to `url`; false when the engine could not.
    func saveFrame(to url: URL) async -> Bool
}
