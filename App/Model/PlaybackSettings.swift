// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import PlayerKit
import Remotes

/// The person's languages for sound and subtitles, and when subtitles show.
/// Kept on this device (`UserDefaults`), and applied by `PlaybackModel` when
/// a film or an episode starts.
enum PlaybackSettings {
    /// The languages as tags joined by commas ("en,pt-BR,zh-Hant"). Empty
    /// means the device's own languages, which is the default.
    static let languagesKey = "preferredLanguages"
    static let subtitlesKey = "subtitleMode"

    /// Subtitles show when the sound is not in one of the person's
    /// languages, and forced subtitles always.
    static let defaultSubtitles = TrackPreferences.Subtitles.foreignAudio

    static var trackPreferences: TrackPreferences {
        let defaults = UserDefaults.standard
        return TrackPreferences(
            languages: languages(stored: defaults.string(forKey: languagesKey) ?? ""),
            subtitles: subtitles(stored: defaults.string(forKey: subtitlesKey) ?? "")
        )
    }

    /// The languages a stored value stands for.
    static func languages(stored: String) -> [String] {
        let chosen = TrackLanguage.tags(stored.split(separator: ",").map(String.init))
        return chosen.isEmpty ? TrackPreferences.deviceLanguages() : chosen
    }

    static func stored(_ languages: [String]) -> String {
        languages.joined(separator: ",")
    }

    /// "pt-BR" and "pt-PT" are dubbed and subtitled apart, as are Chinese
    /// in its two scripts, Spanish for Spain and for Latin America, and
    /// French for France and Canada.
    static let variants = [
        "pt-BR", "pt-PT", "zh-Hans", "zh-Hant", "es-ES", "es-419", "fr-FR", "fr-CA", "en-US", "en-GB",
    ]

    static func subtitles(stored: String) -> TrackPreferences.Subtitles {
        TrackPreferences.Subtitles(rawValue: stored) ?? defaultSubtitles
    }

    /// Languages to offer when adding one, by name: every language with a
    /// two-letter code, and the variants subtitles and dubs are most often
    /// made apart in, which sort beside their language.
    static var addableLanguages: [String] {
        let codes = Locale.LanguageCode.isoLanguageCodes.compactMap { $0.identifier(.alpha2) } + variants
        return Array(Set(codes)).sorted {
            TrackLanguage.name(of: $0).localizedStandardCompare(TrackLanguage.name(of: $1)) == .orderedAscending
        }
    }

    // MARK: Quality

    /// The quality a film or an episode starts at, by the kind of network
    /// its server is reached on: at home the file as it is, away a
    /// conversion that fits a phone's connection. The person can change it
    /// while watching, for the rest of the sitting.
    static let qualityAtHomeKey = "qualityAtHome"
    static let qualityAwayKey = "qualityAway"
    static let defaultQualityAtHome = StreamLevel.original
    static let defaultQualityAway = StreamLevel.mbps6

    static func quality(for network: RemoteAddress.Network) -> StreamLevel {
        let defaults = UserDefaults.standard
        switch network {
        case .local:
            return quality(stored: defaults.string(forKey: qualityAtHomeKey) ?? "", default: defaultQualityAtHome)
        case .tailscale, .other:
            return quality(stored: defaults.string(forKey: qualityAwayKey) ?? "", default: defaultQualityAway)
        }
    }

    static func quality(stored: String, default level: StreamLevel) -> StreamLevel {
        StreamLevel(name: stored) ?? level
    }

    // MARK: Volume and night mode

    /// The player's own volume, below the device's, in percent of how loud
    /// the sound seems, and whether night mode evens it out. Changed in the
    /// player or in the servers screen, it is the same setting: it stays for
    /// every title until it is changed again.
    static let volumeKey = "playerVolume"
    static let nightModeKey = "nightMode"

    /// The volumes offered. Each is about half as loud as the one before
    /// it: 10, 20 and 33 dB down (`PlayerVolume`). On the lowest step of an
    /// iPad's own volume, 10% is just there in a silent room.
    static let volumes = [100, 50, 25, 10]

    static var volume: Int {
        let stored = UserDefaults.standard.integer(forKey: volumeKey)
        return volumes.contains(stored) ? stored : 100
    }

    static var nightMode: Bool { UserDefaults.standard.bool(forKey: nightModeKey) }

    /// Whether the sound alone plays, whatever the network: on once chosen
    /// from a Play button or in the player, until another quality is. The
    /// other levels last until the app quits (`AppModel.chooseQuality`).
    static let audioOnlyKey = "playsAudioOnly"

    static var audioOnly: Bool { UserDefaults.standard.bool(forKey: audioOnlyKey) }

    static func volumeTitle(_ volume: Int) -> String { "\(volume)%" }

    static let nightModeExplanation = "Loud scenes come down, voices stay clear"

    // MARK: In the player

    /// The speeds offered in the player.
    static let rates: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    /// The sleep timer's choices, in minutes.
    static let sleepMinutes = [30, 60, 120, 180, 240, 300]

    /// A sleep timer choice: "30 minutes", "60 minutes", "2 hours"; short,
    /// for the TV's cards: "30 min", "2 hr".
    static func sleepTitle(minutes: Int, short: Bool = false) -> String {
        if minutes > 60, minutes % 60 == 0 {
            let hours = minutes / 60
            return short ? "\(hours) hr" : "\(hours) hours"
        }
        return short ? "\(minutes) min" : "\(minutes) minutes"
    }
}

extension StreamLevel {
    /// What the Quality menu and the setting show: "6 Mbps", "Original".
    var title: String {
        pictureLabel.map { "\(label) (\($0))" } ?? label
    }

    /// What the log calls it: "6mbps", "audio only".
    var logName: String {
        self == .audioOnly ? "audio only" : rawValue
    }
}

extension TrackPreferences.Subtitles {
    var title: String {
        switch self {
        case .off: "Off"
        case .forcedOnly: "Forced Only"
        case .foreignAudio: "When the Sound Is Not in My Languages"
        case .always: "Always"
        }
    }

    var explanation: String {
        switch self {
        case .off: "No subtitles, unless you choose some while watching."
        case .forcedOnly: "Only forced subtitles: signs, and lines in another language than the rest."
        case .foreignAudio:
            "Subtitles in your first language that has some when the sound is in none of your languages. Forced subtitles otherwise."
        case .always: "Subtitles in your first language that has some, whatever the sound."
        }
    }
}

extension Double {
    /// A playback speed as the player shows it: "1×", "1.25×".
    var formattedAsRate: String {
        "\(formatted(.number.precision(.fractionLength(0 ... 2))))×"
    }
}

extension Duration {
    /// Time left, rounded up to the second: `14:59`, `60:00`. Past an
    /// hour, in hours and minutes rounded up: `1 hr 52 min`, `5 hr`.
    var formattedAsCountdown: String {
        let (wholeSeconds, attoseconds) = components
        let seconds = max(0, Int(wholeSeconds) + (attoseconds > 0 ? 1 : 0))
        guard seconds > 3600 else { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
        let minutes = (seconds + 59) / 60
        return minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
    }
}
