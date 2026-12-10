// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import Search
import Testing

@Suite struct RelatedTests {
    typealias S = SearchFixtures

    func titles(_ id: LibraryItem.ID, in index: LibraryIndex = S.library.index) -> [String] {
        index.related(to: id).map(\.title)
    }

    @Test func sharedGenresFirstThenTheSameKind() {
        // Spider-Man shares Action and is a film; the show shares Science
        // Fiction. Nothing else shares anything.
        #expect(titles(.movie(.tmdb("603"))) == ["Spider-Man", "Example Show"])
        #expect(titles(.movie(.tmdb("194"))) == ["Keanu", "Other Show"])
        #expect(titles(.show(.tmdb("1"))) == ["The Matrix"])
    }

    @Test func theTitleItselfIsLeftOut() {
        #expect(!titles(.movie(.tmdb("603"))).contains("The Matrix"))
        #expect(titles(.movie(.tmdb("999"))).isEmpty)
    }

    @Test func peopleAndCollectionsComeAfterGenres() {
        // Two films with Action: one shares the collection and an actor too.
        let sequel = MovieCopy(
            remoteID: Fixtures.a, itemID: "reloaded", title: "The Matrix Reloaded", year: 2003, tmdbID: "604",
            tmdbCollectionID: "2344",
            metadata: CatalogMetadata(genres: ["Action"], people: [PersonCredit(name: "Keanu Reeves", kind: .actor)])
        )
        // No genre in common, only the director.
        let other = MovieCopy(
            remoteID: Fixtures.a, itemID: "bound", title: "Bound", year: 1996, tmdbID: "9303",
            metadata: CatalogMetadata(genres: ["Crime"], people: [PersonCredit(name: "Lana Wachowski", kind: .director)])
        )
        let index = S.index(movies: [S.matrix, S.spiderMan, sequel, other], collections: [S.collection])
        #expect(titles(.movie(.tmdb("603")), in: index) == ["The Matrix Reloaded", "Spider-Man", "Bound"])
    }

    @Test func aLimitIsKept() {
        #expect(S.library.index.related(to: .movie(.tmdb("603")), limit: 1).map(\.title) == ["Spider-Man"])
    }
}
