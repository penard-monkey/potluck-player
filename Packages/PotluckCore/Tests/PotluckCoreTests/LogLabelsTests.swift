// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Merging
import Remotes
import Testing

/// The log goes into bug reports: a film is named by its kind of ID and a
/// salted hash, never by its title or its ID.
struct LogLabelsTests {
    let labels = LogLabels(salt: 42)

    @Test func filmLabelHoldsNeitherTitleNorID() {
        let id = MovieID.tmdb("10378")
        let label = labels.film(id)
        #expect(label.hasPrefix("film tmdb-"))
        #expect(!label.contains("10378"))
        #expect(label.count == "film tmdb-".count + 6)
    }

    @Test func episodeLabelKeepsTheNumberAndHidesTheShow() {
        let label = labels.episode(EpisodeNumber(season: 1, episode: 3), of: .tvdb("121361"))
        #expect(label.hasPrefix("episode s1e3 of show tvdb-"))
        #expect(!label.contains("121361"))
        #expect(labels.episode(nil, of: .tmdb("1")).hasPrefix("episode with no number of show tmdb-"))
    }

    @Test func sameSaltSameLabelOtherSaltOtherLabel() {
        let id = MovieID.imdb("tt1254207")
        #expect(labels.film(id) == LogLabels(salt: 42).film(id))
        #expect(labels.film(id) != LogLabels(salt: 43).film(id))
        #expect(labels.film(id) != labels.film(.imdb("tt1727587")))
    }

    @Test func unmatchedFilmHidesItsServerAndItem() {
        let id = MovieID.unmatched(CopyID(remoteID: RemoteID(rawValue: "server-a-user"), itemID: "abc123"))
        let label = labels.film(id)
        #expect(label.hasPrefix("film copy-"))
        #expect(!label.contains("abc123"))
    }
}
