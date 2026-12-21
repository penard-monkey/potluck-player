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

    /// Language tags, most wanted first: a two-letter code where there is
    /// one ("en"), with the script or region when the person chose one
    /// ("pt-BR", "zh-Hant").
    public var languages: [String]
    public var subtitles: Subtitles

    public init(languages: [String], subtitles: Subtitles = .foreignAudio) {
        self.languages = TrackLanguage.tags(languages)
        self.subtitles = subtitles
    }

    /// The languages of this device, in the order of its settings, with
    /// their regions and scripts ("en-US", "zh-Hant-TW").
    public static func deviceLanguages(_ preferred: [String] = Locale.preferredLanguages) -> [String] {
        TrackLanguage.tags(preferred)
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
        /// `language` is the track's tag (`PlayerTrack.languageTag`).
        case track(language: String?, isForced: Bool, isHearingImpaired: Bool = false)
    }

    /// The sound track's tag (`PlayerTrack.languageTag`).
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
        return TrackChoice(audio: sound?.id, subtitle: chooseSubtitle(subtitles, audio: sound, override: override.subtitle)?.id)
    }

    private func chooseAudio(_ tracks: [PlayerTrack], override: String?) -> PlayerTrack? {
        for language in [override].compactMap(\.self) + languages {
            if let track = best(tracks, in: language) { return track }
        }
        // None in the person's languages: what the stream would play itself.
        return tracks.first(where: \.isDefault) ?? tracks.first(where: \.isSelected) ?? tracks.first
    }

    private func chooseSubtitle(
        _ tracks: [PlayerTrack], audio: PlayerTrack?, override: TrackOverride.Subtitle?
    ) -> PlayerTrack? {
        switch override {
        case .off:
            return nil
        case let .track(language, isForced, isHearingImpaired):
            if let language {
                let kind = tracks.filter { $0.isForced == isForced && $0.isHearingImpaired == isHearingImpaired }
                if let track = best(kind, in: language) ?? best(tracks.filter { $0.isForced == isForced }, in: language)
                    ?? best(tracks, in: language)
                {
                    return track
                }
            } else if let track = tracks.first(where: { $0.language == nil && $0.isForced == isForced }) {
                return track
            }
        case nil:
            break
        }

        // Sound with no language said is taken to be in the person's.
        let soundIsTheirs = audio?.language.map { language in
            languages.contains { TrackLanguage.code($0) == language }
        } ?? true
        switch subtitles {
        case .off:
            return nil
        case .forcedOnly:
            return forced(in: tracks, audio: audio)
        case .foreignAudio:
            return soundIsTheirs ? forced(in: tracks, audio: audio) : full(in: tracks)
        case .always:
            return full(in: tracks) ?? forced(in: tracks, audio: audio)
        }
    }

    /// Full subtitles in the first of the person's languages that has some.
    /// Failing that, full subtitles that say no language, taken to be in
    /// the person's last: a file such as "Film.srt" beside the video is
    /// most often in the language of whoever put it there.
    private func full(in tracks: [PlayerTrack]) -> PlayerTrack? {
        let full = tracks.filter { !$0.isForced }
        for language in languages {
            if let track = best(full, in: language) { return track }
        }
        return best(full.filter { $0.language == nil })
    }

    /// A forced track goes with the sound in its own language: it holds the
    /// lines of that version that are in another language, or signs. An
    /// English one over the Spanish dub would be the wrong lines. With no
    /// language said for the sound, the person's first that has one.
    private func forced(in tracks: [PlayerTrack], audio: PlayerTrack?) -> PlayerTrack? {
        let forced = tracks.filter(\.isForced)
        for language in audio?.language.map({ [audio?.languageTag ?? $0] }) ?? languages {
            if let track = best(forced, in: language) { return track }
        }
        return nil
    }

    /// Of the tracks in `language` (a tag), those of the closest variant
    /// (`TrackLanguage.closeness`), and of those the best.
    private func best(_ tracks: [PlayerTrack], in language: String) -> PlayerTrack? {
        let ranked = tracks.compactMap { track in
            track.languageTag.flatMap { TrackLanguage.closeness(of: $0, to: language) }.map { (track, $0) }
        }
        guard let closest = ranked.map(\.1).min() else { return nil }
        return best(ranked.filter { $0.1 == closest }.map(\.0))
    }

    /// Of tracks that would do as well as each other, the stream's default,
    /// else the first that is not for the hard of hearing (whose extra
    /// lines describe the sound), else the first.
    private func best(_ tracks: [PlayerTrack]) -> PlayerTrack? {
        tracks.first(where: \.isDefault) ?? tracks.first { !$0.isHearingImpaired } ?? tracks.first
    }
}

/// Language codes as streams give them, made the same everywhere.
public enum TrackLanguage {
    /// A two-letter code where there is one, else the stream's own code in
    /// lower case. Nil for "undetermined" and the like, and for nothing.
    ///
    /// Takes "en", "eng", "en-US", "pt-br", "zh-Hant", the older
    /// bibliographic codes some files carry ("fre", "ger"), and a
    /// language's name, as VLC gives it ("English") and as Jellyfin gives
    /// some ("Greek, Modern (1453-)").
    public static func code(_ raw: String?) -> String? {
        parse(raw)?.language
    }

    /// The language with its script and region when the stream gives them,
    /// written the usual way: "pt-BR", "zh-Hant", "zh-Hant-TW", "es-419",
    /// "en". Nil when `code` is.
    public static func tag(_ raw: String?) -> String? {
        guard let parsed = parse(raw) else { return nil }
        return ([parsed.language] + [parsed.script, parsed.region].compactMap(\.self)).joined(separator: "-")
    }

    private struct Parsed {
        var language: String
        var script: String?
        var region: String?
    }

    private static func parse(_ raw: String?) -> Parsed? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return nil
        }
        // VLC gives a language's name ("English"), not its code, and
        // Jellyfin gives the ISO 639-2 name for a few ("Greek, Modern
        // (1453-)").
        if raw.count > 3, !raw.contains(where: { $0 == "-" || $0 == "_" }) || raw.contains(" ") {
            if let code = byName[raw] { return Parsed(language: code) }
            for cut in ["(", ",", ";"] {
                if let head = raw.split(separator: cut).first?.trimmingCharacters(in: .whitespaces),
                   let code = byName[head]
                {
                    return Parsed(language: code)
                }
            }
        }
        let parts = raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard let first = parts.first, let language = languageCode(first) else { return nil }
        var parsed = Parsed(language: language)
        for part in parts.dropFirst() {
            if part.count == 4, part.allSatisfy(\.isLetter), parsed.script == nil, parsed.region == nil {
                parsed.script = part.prefix(1).uppercased() + part.dropFirst()
            } else if (part.count == 2 && part.allSatisfy(\.isLetter)) || (part.count == 3 && part.allSatisfy(\.isNumber)),
                      parsed.region == nil
            {
                parsed.region = part.uppercased()
            }
        }
        return parsed
    }

    /// The language subtag alone, as a two-letter code where there is one.
    private static func languageCode(_ raw: String) -> String? {
        let raw = bibliographic[raw] ?? raw
        if ["und", "mul", "zxx", "mis", "unknown", "none"].contains(raw) { return nil }
        // Reserved for local use, with no meaning between files.
        if raw.count == 3, raw >= "qaa", raw <= "qtz" { return nil }
        if raw.count > 3, let code = byName[raw] { return code }
        if let code = Locale.Language(identifier: raw).languageCode, code.isISOLanguage {
            return code.identifier(.alpha2) ?? code.identifier
        }
        return raw
    }

    /// How close a track's tag is to a tag the person wants, lower being
    /// closer; nil when they are not the same language. Two tags of the
    /// same language always match, so a person with "pt" gets "pt-BR" and
    /// "pt-PT", and one with "pt-BR" still gets "pt-PT" when that is all
    /// there is:
    ///
    /// 0. the same script and region, or the person gave none of either
    /// 1. the same script, the track giving no region ("zh-Hant" for
    ///    "zh-Hant-TW") or one the person's is in ("es-419", Latin
    ///    America, for "es-CO")
    /// 2. the track saying no more than the language ("zh", "por")
    /// 3. the same script, another region ("pt-PT" for "pt-BR")
    /// 4. another script ("zh-Hans" for "zh-Hant")
    ///
    /// A region stands for its script where the tag gives none: "zh-TW" is
    /// Traditional Chinese, "zh-CN" Simplified.
    public static func closeness(of track: String, to wanted: String) -> Int? {
        guard let track = parse(track), let wanted = parse(wanted), track.language == wanted.language else { return nil }
        if wanted.script == nil, wanted.region == nil { return 0 }
        if track.script == nil, track.region == nil { return 2 }
        guard script(of: track) == script(of: wanted) else { return 4 }
        if wanted.region == nil || track.region == wanted.region { return 0 }
        guard let region = track.region else { return 1 }
        return wanted.region.map { contains(region, $0) } == true ? 1 : 3
    }

    /// Whether region `outer` takes in region `inner`: a continent its
    /// country is on, or Latin America (419) for a country of the Americas
    /// south of the United States, which Foundation does not put in it.
    private static func contains(_ outer: String, _ inner: String) -> Bool {
        var chain: [String] = []
        var region = Locale.Region(inner).containingRegion
        while let current = region {
            chain.append(current.identifier)
            region = current.containingRegion
        }
        if outer == "419" { return chain.contains { ["005", "013", "029"].contains($0) } }
        return chain.contains(outer)
    }

    /// The tag's script, or the one its region implies.
    private static func script(of parsed: Parsed) -> String? {
        if let script = parsed.script { return script }
        guard let region = parsed.region else { return nil }
        return Locale.Language(identifier: "\(parsed.language)-\(region)").script?.identifier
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

    /// Tags for a list of languages, in order, each once.
    public static func tags(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.compactMap(tag).filter { seen.insert($0).inserted }
    }

    /// The language's name in the person's own language, with its script
    /// and region when the tag has them: "English", "Portuguese (Brazil)",
    /// "Chinese, Traditional".
    public static func name(of tag: String, in locale: Locale = .current) -> String {
        let name = locale.localizedString(forIdentifier: tag) ?? locale.localizedString(forLanguageCode: tag)
        return name.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? tag
    }

    /// Titles that only say what the flags already say.
    private static let flagTitles: Set<String> = [
        "forced", "sdh", "cc", "hi", "hoh", "hearing impaired", "closed captions", "default",
    ]

    /// A track's name: its language, "SDH" when it is for the hard of
    /// hearing, then its own title when that says more ("English –
    /// Commentary", "Russian – KOI8-R"), and "Forced" when it is.
    public static func trackName(title: String?, language: String?, isForced: Bool, isHearingImpaired: Bool = false) -> String? {
        var parts: [String] = []
        if let language {
            let named = name(of: language)
            parts.append(isHearingImpaired ? "\(named) SDH" : named)
        } else if isHearingImpaired {
            parts.append("SDH")
        }
        if let title, !flagTitles.contains(title.lowercased()),
           !parts.contains(where: { $0.caseInsensitiveCompare(title) == .orderedSame }),
           title.caseInsensitiveCompare(language ?? "") != .orderedSame,
           title.caseInsensitiveCompare(language.map { name(of: $0) } ?? "") != .orderedSame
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
