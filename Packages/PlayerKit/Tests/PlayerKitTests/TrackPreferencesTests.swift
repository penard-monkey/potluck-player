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
        _ id: Int, _ language: String?, forced: Bool = false, isDefault: Bool = false, title: String? = nil,
        sdh: Bool = false
    ) -> PlayerTrack {
        PlayerTrack(
            id: id, title: title, languageCode: language, isForced: forced, isDefault: isDefault,
            isSelected: false, isHearingImpaired: sdh, fallbackName: "Track \(id)"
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
        #expect(titled.isForced && titled.name.components(separatedBy: "Forced").count == 2)
        #expect(track(3, nil).name == "Track 3")
        #expect(track(4, nil, title: "Commentary").name == "Commentary")
        let twins = [track(5, "eng"), track(6, "eng")].numberingDuplicates()
        #expect(twins[0].name != twins[1].name)
    }

    // Subtitles as Jellyfin lists the files beside a film: three-letter
    // codes, lower-case regions and scripts, and a name for one.
    @Test func tagsKeepTheRegionAndScript() {
        #expect(TrackLanguage.tag("pt-br") == "pt-BR")
        #expect(TrackLanguage.tag("zh-hant") == "zh-Hant")
        #expect(TrackLanguage.tag("zh_Hant_TW") == "zh-Hant-TW")
        #expect(TrackLanguage.tag("es-419") == "es-419")
        #expect(TrackLanguage.tag("por") == "pt")
        #expect(TrackLanguage.tag("fre") == "fr")
        #expect(TrackLanguage.tag("und") == nil)
        #expect(TrackLanguage.code("zh-hans") == "zh")
        #expect(TrackLanguage.code("Greek, Modern (1453-)") == "el")
        #expect(TrackLanguage.tags(["en-US", "pt-BR", "en-US", "zh-Hant-TW"]) == ["en-US", "pt-BR", "zh-Hant-TW"])
        #expect(track(1, "pt-br").language == "pt")
        #expect(track(1, "pt-br").languageTag == "pt-BR")
    }

    @Test func closenessOfVariants() {
        #expect(TrackLanguage.closeness(of: "pt-BR", to: "pt") == 0)
        #expect(TrackLanguage.closeness(of: "pt-PT", to: "pt") == 0)
        #expect(TrackLanguage.closeness(of: "pt-BR", to: "pt-BR") == 0)
        #expect(TrackLanguage.closeness(of: "pt", to: "pt-BR") == 2)
        #expect(TrackLanguage.closeness(of: "pt-PT", to: "pt-BR") == 3)
        #expect(TrackLanguage.closeness(of: "zh-Hant", to: "zh-Hant-TW") == 1)
        // A region stands for its script.
        #expect(TrackLanguage.closeness(of: "zh-TW", to: "zh-Hant") == 0)
        #expect(TrackLanguage.closeness(of: "zh-Hans", to: "zh-Hant") == 4)
        #expect(TrackLanguage.closeness(of: "es", to: "pt") == nil)
        // Latin American Spanish for a person in Colombia, before Spain's.
        #expect(TrackLanguage.closeness(of: "es-419", to: "es-CO") == 1)
        #expect(TrackLanguage.closeness(of: "es-ES", to: "es-CO") == 3)
    }

    @Test func regionsAndScriptsInThePersonsLanguages() {
        let subtitles = [track(1, "pt-pt"), track(2, "zh-hans"), track(3, "pt-br"), track(4, "zho"), track(5, "zh-hant")]
        func pick(_ languages: [String]) -> PlayerTrack.ID? {
            TrackPreferences(languages: languages, subtitles: .always).choose(audio: [], subtitles: subtitles).subtitle
        }
        // Portuguese with no region takes either; the first listed.
        #expect(pick(["pt"]) == 1)
        #expect(pick(["pt-BR"]) == 3)
        #expect(pick(["pt-PT"]) == 1)
        // Traditional Chinese, as a device in Taiwan says it.
        #expect(pick(["zh-Hant-TW"]) == 5)
        #expect(pick(["zh-Hans"]) == 2)
        // Plain Chinese takes the first; with only Simplified and plain
        // ones, a Traditional reader gets the plain one first.
        #expect(pick(["zh"]) == 2)
        let fewer = [track(2, "zh-hans"), track(4, "zho")]
        #expect(TrackPreferences(languages: ["zh-Hant"], subtitles: .always).choose(audio: [], subtitles: fewer).subtitle == 4)
        // The language list comes first, the variant only within it.
        #expect(pick(["de", "pt-BR", "zh"]) == 3)
    }

    @Test func hearingImpairedSubtitles() {
        let subtitles = [track(1, "eng", sdh: true), track(2, "eng"), track(3, "eng", title: "SDH")]
        #expect(subtitles[0].isHearingImpaired && !subtitles[1].isHearingImpaired && subtitles[2].isHearingImpaired)
        let preferences = TrackPreferences(languages: ["en"], subtitles: .always)
        // Plain subtitles before those for the hard of hearing...
        #expect(preferences.choose(audio: [], subtitles: subtitles).subtitle == 2)
        // ...unless that is what the person picked.
        let picked = TrackOverride(subtitle: .track(language: "en", isForced: false, isHearingImpaired: true))
        #expect(preferences.choose(audio: [], subtitles: subtitles, keeping: picked).subtitle == 1)
        // Only SDH: it does.
        #expect(preferences.choose(audio: [], subtitles: [subtitles[0]]).subtitle == 1)
    }

    @Test func subtitlesWithNoLanguage() {
        let subtitles = [track(1, nil), track(2, "fra")]
        // Full subtitles wanted and none in the person's languages: the
        // file that says no language.
        #expect(TrackPreferences(languages: ["en"], subtitles: .always).choose(audio: [], subtitles: subtitles).subtitle == 1)
        #expect(TrackPreferences(languages: ["fr", "en"], subtitles: .always).choose(audio: [], subtitles: subtitles).subtitle == 2)
        // Never as forced subtitles.
        #expect(TrackPreferences(languages: ["en"], subtitles: .forcedOnly).choose(audio: [], subtitles: subtitles).subtitle == nil)
        let english = [track(9, "eng", isDefault: true)]
        #expect(TrackPreferences(languages: ["en"], subtitles: .foreignAudio)
            .choose(audio: english, subtitles: subtitles).subtitle == nil)
        // Picked by hand, it is picked again.
        let picked = TrackOverride(subtitle: .track(language: nil, isForced: false))
        #expect(TrackPreferences(languages: ["fr"], subtitles: .always)
            .choose(audio: [], subtitles: subtitles, keeping: picked).subtitle == 1)
    }

    @Test func namesOfVariantsAndFlags() {
        let english = Locale(identifier: "en")
        #expect(TrackLanguage.name(of: "pt-BR", in: english) == "Portuguese (Brazil)")
        #expect(TrackLanguage.name(of: "zh-Hant", in: english).contains("Traditional"))
        #expect(TrackLanguage.name(of: "es-419", in: english) == "Spanish (Latin America)")
        #expect(TrackLanguage.trackName(title: nil, language: "en", isForced: false, isHearingImpaired: true)
            == "\(TrackLanguage.name(of: "en")) SDH")
        #expect(TrackLanguage.trackName(title: "SDH", language: "en", isForced: false, isHearingImpaired: true)
            == "\(TrackLanguage.name(of: "en")) SDH")
        #expect(TrackLanguage.trackName(title: "KOI8-R", language: "ru", isForced: false)
            == "\(TrackLanguage.name(of: "ru")) – KOI8-R")
        #expect(TrackLanguage.trackName(title: "Emoji", language: nil, isForced: false) == "Emoji")
        #expect(TrackLanguage.trackName(title: nil, language: nil, isForced: true) == "Forced")
    }

    @Test func chapterAtAPosition() {
        let chapters = [PlayerChapter(start: .zero, title: "One"), PlayerChapter(start: .seconds(60), title: " ")]
        #expect(chapters[1].title == nil)
        #expect(chapters.index(at: .seconds(59)) == 0)
        #expect(chapters.index(at: .seconds(60)) == 1)
        #expect([PlayerChapter(start: .seconds(5), title: nil)].index(at: .seconds(1)) == nil)
    }
}
