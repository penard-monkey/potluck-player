// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// The person's languages, and when to show subtitles. Applied by
/// `choose(audio:subtitles:keeping:)` when a stream opens, whatever the
/// engine.
public struct TrackPreferences: Codable, Sendable, Equatable {
    public enum Subtitles: String, Codable, Sendable, CaseIterable {
        /// No subtitles, not even forced ones.
        case off
        /// Only a forced track: signs, and lines in another language.
        case forcedOnly
        /// Full subtitles in one of the person's languages when the sound is
        /// in none of them; forced ones otherwise.
        case foreignAudio
        /// Full subtitles in one of the person's languages whenever there
        /// are some.
        case always
    }

    /// Two-letter codes where there is one ("en"), most wanted first.
    public var languages: [String]
    public var subtitles: Subtitles

    public init(languages: [String], subtitles: Subtitles = .foreignAudio) {
        self.languages = TrackLanguage.codes(languages)
        self.subtitles = subtitles
    }

    /// The languages of this device, in the order of its settings.
    public static func deviceLanguages(_ preferred: [String] = Locale.preferredLanguages) -> [String] {
        TrackLanguage.codes(preferred)
    }
}

/// The tracks to play: one sound track, and a subtitle track or none.
public struct TrackChoice: Sendable, Equatable {
    public var audio: PlayerTrack.ID?
    public var subtitle: PlayerTrack.ID?

    public init(audio: PlayerTrack.ID?, subtitle: PlayerTrack.ID?) {
        self.audio = audio
        self.subtitle = subtitle
    }
}

/// What the person chose by hand while watching. It is kept for the rest of
/// the sitting: on another copy of the same film after a server stops, and
/// in the next episode.
public struct TrackOverride: Sendable, Equatable {
    public enum Subtitle: Sendable, Equatable {
        case off
        case track(language: String?, isForced: Bool)
    }

    public var audioLanguage: String?
    public var subtitle: Subtitle?

    public init(audioLanguage: String? = nil, subtitle: Subtitle? = nil) {
        self.audioLanguage = audioLanguage
        self.subtitle = subtitle
    }
}

extension TrackPreferences {
    /// The tracks to play from these. `override` comes first where the
    /// stream has what it asks for.
    public func choose(
        audio: [PlayerTrack], subtitles: [PlayerTrack], keeping override: TrackOverride = TrackOverride()
    ) -> TrackChoice {
        let sound = chooseAudio(audio, override: override.audioLanguage)
        return TrackChoice(audio: sound?.id, subtitle: chooseSubtitle(subtitles, audioLanguage: sound?.language, override: override.subtitle)?.id)
    }

    private func chooseAudio(_ tracks: [PlayerTrack], override: String?) -> PlayerTrack? {
        for language in [override].compactMap(\.self) + languages {
            if let track = best(tracks.filter { $0.language == language }) { return track }
        }
        // None in the person's languages: what the stream would play itself.
        return tracks.first(where: \.isDefault) ?? tracks.first(where: \.isSelected) ?? tracks.first
    }

    private func chooseSubtitle(
        _ tracks: [PlayerTrack], audioLanguage: String?, override: TrackOverride.Subtitle?
    ) -> PlayerTrack? {
        switch override {
        case .off:
            return nil
        case let .track(language, isForced):
            let same = tracks.filter { $0.language == language }
            if let track = best(same.filter { $0.isForced == isForced }) ?? best(same) { return track }
        case nil:
            break
        }

        // Sound with no language said is taken to be in the person's.
        let soundIsTheirs = audioLanguage.map(languages.contains) ?? true
        switch subtitles {
        case .off:
            return nil
        case .forcedOnly:
            return forced(in: tracks, audioLanguage: audioLanguage)
        case .foreignAudio:
            return soundIsTheirs ? forced(in: tracks, audioLanguage: audioLanguage) : full(in: tracks)
        case .always:
            return full(in: tracks) ?? forced(in: tracks, audioLanguage: audioLanguage)
        }
    }

    /// Full subtitles in the first of the person's languages that has some.
    private func full(in tracks: [PlayerTrack]) -> PlayerTrack? {
        for language in languages {
            if let track = best(tracks.filter { $0.language == language && !$0.isForced }) { return track }
        }
        return nil
    }

    /// A forced track goes with the sound in its own language: it holds the
    /// lines of that version that are in another language, or signs. An
    /// English one over the Spanish dub would be the wrong lines. With no
    /// language said for the sound, the person's first that has one.
    private func forced(in tracks: [PlayerTrack], audioLanguage: String?) -> PlayerTrack? {
        let forced = tracks.filter(\.isForced)
        for language in audioLanguage.map { [$0] } ?? languages {
            if let track = best(forced.filter { $0.language == language }) { return track }
        }
        return nil
    }

    /// Of tracks that would do as well as each other, the stream's default,
    /// else the first.
    private func best(_ tracks: [PlayerTrack]) -> PlayerTrack? {
        tracks.first(where: \.isDefault) ?? tracks.first
    }
}

/// Language codes as streams give them, made the same everywhere.
public enum TrackLanguage {
    /// A two-letter code where there is one, else the stream's own code in
    /// lower case. Nil for "undetermined" and the like, and for nothing.
    ///
    /// Takes "en", "eng", "en-US", and the older bibliographic codes some
    /// files carry ("fre", "ger").
    public static func code(_ raw: String?) -> String? {
        guard var raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return nil
        }
        raw = bibliographic[raw] ?? raw
        if ["und", "mul", "zxx", "mis", "unknown", "none"].contains(raw) { return nil }
        // Reserved for local use, with no meaning between files.
        if raw.count == 3, raw >= "qaa", raw <= "qtz" { return nil }
        // VLC gives a language's name ("English"), not its code.
        if raw.count > 3, let code = byName[raw] { return code }
        if let code = Locale.Language(identifier: raw).languageCode, code.isISOLanguage {
            return code.identifier(.alpha2) ?? code.identifier
        }
        return raw
    }

    /// Two-letter codes by a language's name in lower case: in English, in
    /// the person's language and in the language itself ("spanish",
    /// "español").
    private static let byName: [String: String] = {
        var names: [String: String] = [:]
        let english = Locale(identifier: "en")
        for code in Locale.LanguageCode.isoLanguageCodes {
            guard let alpha2 = code.identifier(.alpha2) else { continue }
            for locale in [english, Locale.current, Locale(identifier: alpha2)] {
                if let name = locale.localizedString(forLanguageCode: alpha2)?.lowercased(), names[name] == nil {
                    names[name] = alpha2
                }
            }
        }
        return names
    }()

    /// Codes for a list of languages, in order, each once.
    public static func codes(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.compactMap(code).filter { seen.insert($0).inserted }
    }

    /// The language's name in the person's own language ("English").
    public static func name(of code: String, in locale: Locale = .current) -> String {
        locale.localizedString(forLanguageCode: code).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? code
    }

    /// A track's name: its language, then its own title when that says
    /// more ("English – Commentary"), and "Forced" when it is.
    static func trackName(title: String?, language: String?, isForced: Bool) -> String? {
        var parts: [String] = []
        if let language { parts.append(name(of: language)) }
        if let title, !parts.contains(where: { $0.caseInsensitiveCompare(title) == .orderedSame }),
           title.caseInsensitiveCompare(language ?? "") != .orderedSame
        {
            parts.append(title)
        }
        guard !parts.isEmpty else { return isForced ? "Forced" : nil }
        let name = parts.joined(separator: " – ")
        let saysForced = name.localizedCaseInsensitiveContains("forced")
        return isForced && !saysForced ? "\(name) (Forced)" : name
    }

    /// ISO 639-2 bibliographic codes and the terminology codes Foundation
    /// knows.
    private static let bibliographic = [
        "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho", "cze": "ces", "dut": "nld",
        "fre": "fra", "geo": "kat", "ger": "deu", "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri",
        "may": "msa", "per": "fas", "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym",
    ]
}
