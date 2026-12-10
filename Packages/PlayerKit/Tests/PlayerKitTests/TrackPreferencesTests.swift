// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import PlayerKit
import Testing

@Suite struct TrackPreferencesTests {
    private func track(
        _ id: Int, _ language: String?, forced: Bool = false, isDefault: Bool = false, title: String? = nil
    ) -> PlayerTrack {
        PlayerTrack(
            id: id, title: title, languageCode: language, isForced: forced, isDefault: isDefault,
            isSelected: false, fallbackName: "Track \(id)"
        )
    }

    // A film in English, dubbed in Spanish and French, with full and
    // forced subtitles.
    private var audio: [PlayerTrack] {
        [track(1, "eng", isDefault: true), track(2, "spa"), track(3, "fre")]
    }

    private var subtitles: [PlayerTrack] {
        [
            track(10, "eng"), track(11, "eng", forced: true), track(12, "spa"),
            track(13, "spa", title: "Forced"), track(14, "fra"),
        ]
    }

    private func choice(_ languages: [String], _ mode: TrackPreferences.Subtitles, override: TrackOverride = .init())
        -> TrackChoice
    {
        TrackPreferences(languages: languages, subtitles: mode).choose(audio: audio, subtitles: subtitles, keeping: override)
    }

    @Test func soundInTheFirstOfTheLanguagesThatTheStreamHas() {
        #expect(choice(["es", "en"], .off).audio == 2)
        #expect(choice(["de", "fr"], .off).audio == 3)
        // None of them: the stream's default.
        #expect(choice(["de"], .off).audio == 1)
    }

    @Test func subtitlesWhenTheSoundIsNotInTheirLanguage() {
        // Spanish speaker, English as a second language: Spanish sound, and
        // Spanish forced subtitles go with it.
        #expect(choice(["es", "en"], .foreignAudio) == TrackChoice(audio: 2, subtitle: 13))
        // English only: English sound, English forced subtitles.
        #expect(choice(["en"], .foreignAudio) == TrackChoice(audio: 1, subtitle: 11))
        // German and French: French sound is theirs, and has no forced track.
        #expect(choice(["de", "fr"], .foreignAudio) == TrackChoice(audio: 3, subtitle: nil))
        // German and Portuguese: nothing to hear, so English sound (the
        // default), and no subtitles they can read either.
        #expect(choice(["de", "pt"], .foreignAudio) == TrackChoice(audio: 1, subtitle: nil))
    }

    @Test func forcedSubtitlesOnlyGoWithTheirOwnSound() {
        // Spanish dub, and only an English forced track: it is for the
        // English version, so nothing is shown.
        let preferences = TrackPreferences(languages: ["es", "en"], subtitles: .foreignAudio)
        let choice = preferences.choose(audio: audio, subtitles: [track(11, "eng", forced: true)])
        #expect(choice == TrackChoice(audio: 2, subtitle: nil))
    }

    @Test func foreignSoundGetsFullSubtitles() {
        let preferences = TrackPreferences(languages: ["es"], subtitles: .foreignAudio)
        let choice = preferences.choose(audio: [track(1, "eng")], subtitles: subtitles)
        #expect(choice == TrackChoice(audio: 1, subtitle: 12))
    }

    @Test func soundWithNoLanguageCountsAsTheirs() {
        let preferences = TrackPreferences(languages: ["es"], subtitles: .foreignAudio)
        let choice = preferences.choose(audio: [track(1, "und")], subtitles: subtitles)
        #expect(choice == TrackChoice(audio: 1, subtitle: 13))
    }

    @Test func eachSubtitleMode() {
        #expect(choice(["en"], .off).subtitle == nil)
        #expect(choice(["en"], .forcedOnly).subtitle == 11)
        #expect(choice(["en"], .always).subtitle == 10)
        #expect(choice(["fr", "en"], .always).subtitle == 14)
        // Only forced subtitles exist in their language: "always" shows them.
        let preferences = TrackPreferences(languages: ["en"], subtitles: .always)
        #expect(preferences.choose(audio: audio, subtitles: [track(11, "eng", forced: true)]).subtitle == 11)
    }

    @Test func whatThePersonChoseComesFirst() {
        let override = TrackOverride(audioLanguage: "fr", subtitle: .track(language: "es", isForced: false))
        #expect(choice(["en"], .off, override: override) == TrackChoice(audio: 3, subtitle: 12))
        // Subtitles turned off by hand stay off.
        #expect(choice(["en"], .always, override: TrackOverride(subtitle: .off)).subtitle == nil)
        // Asked for what this stream lacks: the preferences decide.
        let missing = TrackOverride(audioLanguage: "ja", subtitle: .track(language: "ja", isForced: false))
        #expect(choice(["en"], .always, override: missing) == TrackChoice(audio: 1, subtitle: 10))
    }

    @Test func noTracksNoChoice() {
        let choice = TrackPreferences(languages: ["en"], subtitles: .always).choose(audio: [], subtitles: [])
        #expect(choice == TrackChoice(audio: nil, subtitle: nil))
    }

    @Test func languageCodesFromStreams() {
        #expect(TrackLanguage.code("eng") == "en")
        #expect(TrackLanguage.code("EN-us") == "en")
        #expect(TrackLanguage.code("fre") == "fr")
        #expect(TrackLanguage.code("ger") == "de")
        #expect(TrackLanguage.code("chi") == "zh")
        #expect(TrackLanguage.code("pt-BR") == "pt")
        // VLC's names for languages.
        #expect(TrackLanguage.code("English") == "en")
        #expect(TrackLanguage.code("Spanish") == "es")
        #expect(TrackLanguage.code("Español") == "es")
        #expect(TrackLanguage.code("und") == nil)
        #expect(TrackLanguage.code("qaa") == nil)
        #expect(TrackLanguage.code("  ") == nil)
        #expect(TrackLanguage.code(nil) == nil)
        #expect(TrackLanguage.codes(["en-US", "es-CO", "en-GB", "und"]) == ["en", "es"])
    }

    @Test func trackNames() {
        let english = Locale(identifier: "en")
        #expect(TrackLanguage.name(of: "es", in: english) == "Spanish")
        let forced = track(1, "eng", forced: true)
        #expect(forced.isForced && forced.name.hasSuffix("(Forced)"))
        // A title saying "Forced" is enough, and is not said twice.
        let titled = track(2, "spa", title: "Forced")
        #expect(titled.isForced && !titled.name.hasSuffix("(Forced)"))
        #expect(track(3, nil).name == "Track 3")
        #expect(track(4, nil, title: "Commentary").name == "Commentary")
        let twins = [track(5, "eng"), track(6, "eng")].numberingDuplicates()
        #expect(twins[0].name != twins[1].name)
    }

    @Test func chapterAtAPosition() {
        let chapters = [PlayerChapter(start: .zero, title: "One"), PlayerChapter(start: .seconds(60), title: " ")]
        #expect(chapters[1].title == nil)
        #expect(chapters.index(at: .seconds(59)) == 0)
        #expect(chapters.index(at: .seconds(60)) == 1)
        #expect([PlayerChapter(start: .seconds(5), title: nil)].index(at: .seconds(1)) == nil)
    }
}
