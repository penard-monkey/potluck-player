// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import Remotes
import Testing

@Suite struct MergingTests {
    typealias F = Fixtures

    @Test func copiesSharingATMDBIDBecomeOneFilm() {
        let merged = MovieMerger.merge([
            F.catalog(F.a, [F.copy(F.a, "a1", "Big Buck Bunny", year: 2008, tmdb: "10378", imdb: "tt1254207")]),
            F.catalog(F.b, [F.copy(F.b, "b1", "Big Buck Bunny", year: 2008, tmdb: "10378", imdb: "tt1254207")]),
        ])
        #expect(merged.count == 1)
        #expect(merged[0].id == .tmdb("10378"))
        #expect(merged[0].allIDs == [.tmdb("10378"), .imdb("tt1254207")])
        #expect(merged[0].copies.map(\.id) == [CopyID(remoteID: F.a, itemID: "a1"), CopyID(remoteID: F.b, itemID: "b1")])
        #expect(merged[0].remoteIDs == [F.a, F.b])
    }

    @Test func oneSharedIDIsEnough() {
        // One server only knows the TMDB ID, the other only the IMDb ID, and
        // a third knows both: all three are the same film.
        let merged = MovieMerger.merge([
            F.catalog(F.a, [F.copy(F.a, "a1", "Tears of Steel", tmdb: "133701")]),
            F.catalog(F.b, [F.copy(F.b, "b1", "Tears of Steel", imdb: "tt2285752")]),
            F.catalog(F.c, [F.copy(F.c, "c1", "Tears of Steel", tmdb: "133701", imdb: "TT2285752")]),
        ])
        #expect(merged.count == 1)
        #expect(merged[0].copies.count == 3)
        #expect(merged[0].id == .tmdb("133701"))
        #expect(merged[0].allIDs.contains(.imdb("tt2285752")))
    }

    @Test func imdbIDIsUsedWhenNoCopyHasATMDBID() {
        let merged = MovieMerger.merge([
            F.catalog(F.a, [F.copy(F.a, "a1", "Elephants Dream", imdb: "tt0807840")]),
            F.catalog(F.b, [F.copy(F.b, "b1", "Elephants Dream", imdb: "tt0807840")]),
        ])
        #expect(merged.count == 1)
        #expect(merged[0].id == .imdb("tt0807840"))
    }

    @Test func filmsWithNoIDsAreNeverMerged() {
        // Same title and year on two remotes, and no IDs: two entries.
        let merged = MovieMerger.merge([
            F.catalog(F.a, [F.copy(F.a, "a1", "Potluck Test Pattern", year: 2026)]),
            F.catalog(F.b, [F.copy(F.b, "b1", "Potluck Test Pattern", year: 2026)]),
        ])
        #expect(merged.count == 2)
        #expect(merged.allSatisfy { $0.copies.count == 1 })
        #expect(merged.allSatisfy { !$0.id.isShared })
        #expect(merged[0].id == .unmatched(CopyID(remoteID: F.a, itemID: "a1")))
        #expect(Set(merged.map(\.id)).count == 2)
    }

    @Test func emptyIDsCountAsMissing() {
        let merged = MovieMerger.merge([
            F.catalog(F.a, [F.copy(F.a, "a1", "Untitled", tmdb: "", imdb: "  ")]),
            F.catalog(F.b, [F.copy(F.b, "b1", "Untitled", tmdb: "")]),
        ])
        #expect(merged.count == 2)
    }

    @Test func differentFilmsStayApart() {
        let merged = MovieMerger.merge([
            F.catalog(F.a, [
                F.copy(F.a, "a1", "Big Buck Bunny", tmdb: "10378"),
                F.copy(F.a, "a2", "Tears of Steel", tmdb: "133701"),
            ]),
            F.catalog(F.b, [
                F.copy(F.b, "b1", "Big Buck Bunny", tmdb: "10378"),
                F.copy(F.b, "b2", "Elephants Dream", tmdb: "9761"),
                F.copy(F.b, "b3", "Potluck Test Pattern"),
            ]),
        ])
        #expect(merged.map(\.title) == ["Big Buck Bunny", "Elephants Dream", "Potluck Test Pattern", "Tears of Steel"])
        #expect(merged.map(\.copies.count) == [2, 1, 1, 1])
    }

    @Test func detailsMissingFromTheFirstCopyComeFromAnother() {
        let merged = MovieMerger.merge([
            F.catalog(F.a, [F.copy(F.a, "a1", "Big Buck Bunny", tmdb: "10378")]),
            F.catalog(F.b, [F.copy(F.b, "b1", "Big Buck Bunny (360p)", year: 2008, tmdb: "10378", runtime: 596)]),
        ])
        #expect(merged[0].title == "Big Buck Bunny")
        #expect(merged[0].year == 2008)
        #expect(merged[0].runtime == 596)
    }

    @Test func theResultDoesNotDependOnTheOrderOfCatalogs() {
        let catalogs = [
            F.catalog(F.a, [F.copy(F.a, "a1", "Big Buck Bunny", tmdb: "10378"), F.copy(F.a, "a2", "No IDs")]),
            F.catalog(F.b, [F.copy(F.b, "b1", "Big Buck Bunny", tmdb: "10378", imdb: "tt1254207")]),
            F.catalog(F.c, [F.copy(F.c, "c1", "Big Buck Bunny", imdb: "tt1254207")]),
        ]
        #expect(MovieMerger.merge(catalogs) == MovieMerger.merge(catalogs.reversed()))
    }

    @Test func numericIDsSortByValue() {
        #expect(MovieID.tmdb("999") < MovieID.tmdb("1000"))
    }
}
