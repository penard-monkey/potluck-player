// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

@testable import CatalogCache
import Foundation
import HealthChecks
import Merging
import Remotes
import Testing

/// A short way to describe made-up shows and their episodes.
extension Fixtures {
    static func episode(
        _ remote: RemoteID, _ item: String, _ season: Int?, _ episode: Int?, last: Int? = nil,
        title: String? = nil, runtime: TimeInterval? = 1200
    ) -> EpisodeCopy {
        EpisodeCopy(
            remoteID: remote, itemID: item, title: title ?? "Episode \(episode.map(String.init) ?? "?")",
            season: season, episode: episode, lastEpisode: last, runtime: runtime
        )
    }

    /// A series on `remote` holding the given episodes of one season, with
    /// item IDs made from the series' own.
    static func show(
        _ remote: RemoteID, _ item: String, _ title: String = "Potluck Test Show",
        tmdb: String? = nil, tvdb: String? = nil, imdb: String? = nil,
        season: Int = 1, episodes numbers: [Int] = [], _ more: [EpisodeCopy] = []
    ) -> ShowCopy {
        ShowCopy(
            remoteID: remote, itemID: item, title: title, tmdbID: tmdb, tvdbID: tvdb, imdbID: imdb,
            episodes: numbers.map { episode(remote, "\(item)-s\(season)e\($0)", season, $0) } + more
        )
    }

    static func catalog(_ remote: RemoteID, shows: [ShowCopy]) -> RemoteCatalog {
        RemoteCatalog(remoteID: remote, movies: [], shows: shows, fetchedAt: Date(timeIntervalSince1970: 0))
    }

    static func online(_ milliseconds: Int) -> RemoteHealth {
        .online(responseTime: .milliseconds(milliseconds))
    }

    /// The merged show of the catalogs, with every remote in `health`.
    static func entry(_ catalogs: [RemoteCatalog], health: HealthSnapshot) -> ShowEntry {
        ShowEntry(show: ShowMerger.merge(catalogs)[0], health: health)
    }
}

@Suite struct ShowMergingTests {
    typealias F = Fixtures

    // MARK: Shows

    @Test func seriesSharingAnIDBecomeOneShow() {
        let merged = ShowMerger.merge([
            F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", tvdb: "5001", imdb: "tt0000001", episodes: [1, 2])]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: "1001", tvdb: "5001", imdb: "tt0000001", episodes: [2, 3])]),
        ])
        #expect(merged.count == 1)
        #expect(merged[0].id == .tmdb("1001"))
        #expect(merged[0].allIDs == [.tmdb("1001"), .tvdb("5001"), .imdb("tt0000001")])
        #expect(merged[0].copies.map(\.id) == [CopyID(remoteID: F.a, itemID: "a1"), CopyID(remoteID: F.b, itemID: "b1")])
        #expect(merged[0].remoteIDs == [F.a, F.b])
    }

    @Test func oneSharedIDIsEnoughAndMatchingCarriesThroughAChain() {
        // a and b share only a TVDB ID, b and c only an IMDb ID: one show.
        let merged = ShowMerger.merge([
            F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", tvdb: "5001", episodes: [1])]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", tvdb: "5001", imdb: "TT0000001", episodes: [2])]),
            F.catalog(F.c, shows: [F.show(F.c, "c1", imdb: "tt0000001", episodes: [3])]),
        ])
        #expect(merged.count == 1)
        #expect(merged[0].copies.count == 3)
        #expect(merged[0].id == .tmdb("1001"))
        #expect(merged[0].episodes.compactMap(\.number?.episode) == [1, 2, 3])
    }

    @Test func theTVDBIDIsUsedWhenNoCopyHasATMDBID() {
        let merged = ShowMerger.merge([
            F.catalog(F.a, shows: [F.show(F.a, "a1", tvdb: "5001", imdb: "tt0000001", episodes: [1])]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", imdb: "tt0000001", episodes: [1])]),
        ])
        #expect(merged.count == 1)
        #expect(merged[0].id == .tvdb("5001"))
        #expect(merged[0].episodes[0].id.rawValue == "tvdb:5001/s1e1")
    }

    @Test func showsWithNoIDsAreNeverMerged() {
        // The same title on two remotes, and no IDs: two shows.
        let merged = ShowMerger.merge([
            F.catalog(F.a, shows: [F.show(F.a, "a1", episodes: [1, 2])]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: " ", episodes: [1, 2])]),
        ])
        #expect(merged.count == 2)
        #expect(merged.allSatisfy { !$0.id.isShared && $0.copies.count == 1 })
        #expect(merged[0].id == .unmatched(CopyID(remoteID: F.a, itemID: "a1")))
        // Their episodes have histories of their own.
        #expect(merged[0].episodes[0].id.rawValue == "copy:server-a-user/a1/s1e1")
        #expect(merged[0].episodes[0].id != merged[1].episodes[0].id)
    }

    @Test func differentShowsStayApartAndAShowIDIsNotAFilmID() {
        let merged = ShowMerger.merge([
            F.catalog(F.a, shows: [
                F.show(F.a, "a1", "Alpha", tmdb: "1001", episodes: [1]),
                F.show(F.a, "a2", "Beta", tmdb: "1002", episodes: [1]),
            ]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", "Alpha", tmdb: "1001", episodes: [1])]),
        ])
        #expect(merged.map(\.title) == ["Alpha", "Beta"])
        #expect(merged.map(\.copies.count) == [2, 1])

        // A film and a show with the same TMDB number do not meet: films
        // and shows are merged apart, and an episode's history ID never
        // equals a film's.
        let both = RemoteCatalog(
            remoteID: F.a, movies: [F.copy(F.a, "m1", "A Film", tmdb: "1001")],
            shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [1])], fetchedAt: Date(timeIntervalSince1970: 0)
        )
        #expect(MovieMerger.merge([both]).count == 1)
        #expect(ShowMerger.merge([both]).count == 1)
        #expect(ShowMerger.merge([both])[0].episodes[0].id != MovieMerger.merge([both])[0].id)
    }

    @Test func aSeriesWithNoEpisodesIsNotListed() {
        let merged = ShowMerger.merge([F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001")])])
        #expect(merged.isEmpty)
    }

    @Test func theResultDoesNotDependOnTheOrderOfCatalogs() {
        let catalogs = [
            F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [1, 2]), F.show(F.a, "a2", "No IDs", episodes: [1])]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: "1001", imdb: "tt0000001", episodes: [2, 3])]),
            F.catalog(F.c, shows: [F.show(F.c, "c1", imdb: "tt0000001", season: 2, episodes: [1])]),
        ]
        #expect(ShowMerger.merge(catalogs) == ShowMerger.merge(catalogs.reversed()))
    }

    // MARK: Episodes

    @Test func episodesMatchBySeasonAndEpisodeNumber() throws {
        // The episodes' own item IDs and titles differ; only numbers count.
        let merged = ShowMerger.merge([
            F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [1, 2, 3])]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: "1001", episodes: [], [
                F.episode(F.b, "x", 1, 2, title: "Another name"),
                F.episode(F.b, "y", 1, 4),
                F.episode(F.b, "z", 2, 1),
                F.episode(F.b, "w", 0, 1),
            ])]),
        ])
        let show = merged[0]
        #expect(show.seasons.map(\.number) == [0, 1, 2])
        #expect(show.seasons[0].isSpecials)
        #expect(show.seasons[1].episodes.map(\.number) == (1 ... 4).map { EpisodeNumber(season: 1, episode: $0) })
        #expect(show.episodeCount == 6)

        let second = try #require(show.episode(EpisodeNumber(season: 1, episode: 2)))
        #expect(second.copies.map(\.id) == [CopyID(remoteID: F.a, itemID: "a1-s1e2"), CopyID(remoteID: F.b, itemID: "x")])
        #expect(second.title == "Episode 2")
        // The same number in another season is another episode.
        #expect(show.episode(EpisodeNumber(season: 2, episode: 1))?.copies.map(\.itemID) == ["z"])
        #expect(show.episode(EpisodeNumber(season: 1, episode: 1))?.remoteIDs == [F.a])
    }

    @Test func aFileHoldingSeveralEpisodesIsACopyOfEach() {
        let double = F.episode(F.a, "a-double", 1, 1, last: 2, title: "Parts 1 and 2", runtime: 2400)
        let merged = ShowMerger.merge([
            F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [3], [double])]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: "1001", episodes: [2])]),
        ])
        let show = merged[0]
        #expect(show.episodes.compactMap(\.number?.episode) == [1, 2, 3])

        let first = show.episodes[0], second = show.episodes[1]
        #expect(first.copies == [double])
        #expect(second.copies.map(\.itemID) == ["a-double", "b1-s1e2"])
        // An episode with a file of its own is described by it; one that
        // only exists in a shared file takes the file's title and length.
        #expect(second.title == "Episode 2")
        #expect(second.runtime == 1200)
        #expect(first.title == "Parts 1 and 2")
        #expect(first.runtime == 2400)

        // Playing the shared file counts for both; a file of its own, for one.
        #expect(first.historyIDs(playing: double).map(\.rawValue) == ["tmdb:1001/s1e1", "tmdb:1001/s1e2"])
        #expect(second.historyIDs(playing: double).map(\.rawValue) == ["tmdb:1001/s1e2", "tmdb:1001/s1e1"])
        #expect(second.historyIDs(playing: second.copies[1]).map(\.rawValue) == ["tmdb:1001/s1e2"])
    }

    @Test func aRunOfEpisodesIsReadFromTheLastNumber() {
        #expect(F.episode(F.a, "x", 1, 3).numbers == [EpisodeNumber(season: 1, episode: 3)])
        #expect(F.episode(F.a, "x", 1, 3, last: 5).numbers.map(\.episode) == [3, 4, 5])
        // A last number that is not after the first, or absurdly far, is
        // not believed.
        #expect(F.episode(F.a, "x", 1, 3, last: 3).numbers.map(\.episode) == [3])
        #expect(F.episode(F.a, "x", 1, 3, last: 2).numbers.map(\.episode) == [3])
        #expect(F.episode(F.a, "x", 1, 3, last: 900).numbers.map(\.episode) == [3])
        #expect(F.episode(F.a, "x", nil, 3).numbers.isEmpty)
        #expect(F.episode(F.a, "x", 1, nil).numbers.isEmpty)
    }

    @Test func episodesWithNoNumberAreNeverMatched() {
        let merged = ShowMerger.merge([
            F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [1], [F.episode(F.a, "a-extra", nil, nil, title: "Extra")])]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: "1001", episodes: [], [F.episode(F.b, "b-extra", 1, nil, title: "Extra")])]),
        ])
        let show = merged[0]
        #expect(show.episodes.count == 1)
        #expect(show.unnumbered.count == 2)
        #expect(show.unnumbered.allSatisfy { $0.copies.count == 1 && $0.number == nil })
        #expect(show.unnumbered[0].id == .unmatched(CopyID(remoteID: F.a, itemID: "a-extra")))
        #expect(show.episodeCount == 3)
        #expect(show.episode(for: show.unnumbered[1].id)?.copies.map(\.itemID) == ["b-extra"])
    }

    // MARK: History IDs

    @Test func anEpisodesHistoryIDIsItsShowsIDWithSeasonAndEpisode() {
        let id = MovieID.episode(EpisodeNumber(season: 1, episode: 3), of: .tmdb("1399"))
        #expect(id.rawValue == "tmdb:1399/s1e3")
        #expect(id.episode?.show == .tmdb("1399"))
        #expect(id.episode?.number == EpisodeNumber(season: 1, episode: 3))

        // A show with no IDs: the remote's series, then the number.
        let unmatched = MovieID.episode(EpisodeNumber(season: 12, episode: 104), of: .unmatched(CopyID(remoteID: F.a, itemID: "a1")))
        #expect(unmatched.rawValue == "copy:server-a-user/a1/s12e104")
        #expect(unmatched.episode?.show == .unmatched(CopyID(remoteID: F.a, itemID: "a1")))
        #expect(unmatched.episode?.number == EpisodeNumber(season: 12, episode: 104))

        // Films' IDs are not episodes'.
        #expect(MovieID.tmdb("1399").episode == nil)
        #expect(MovieID.unmatched(CopyID(remoteID: F.a, itemID: "a1")).episode == nil)
        #expect(EpisodeNumber("s0e7") == EpisodeNumber(season: 0, episode: 7))
        #expect(EpisodeNumber("se1") == nil)
        #expect(EpisodeNumber("s1") == nil)
        #expect(EpisodeNumber("1e2") == nil)
    }

    @Test func anEpisodeIsKnownUnderEveryIDOfItsShow() {
        let merged = ShowMerger.merge([
            F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", tvdb: "5001", episodes: [1])]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", tvdb: "5001", imdb: "tt0000001", episodes: [1])]),
        ])
        let episode = merged[0].episodes[0]
        #expect(episode.allIDs.map(\.rawValue) == ["tmdb:1001/s1e1", "tvdb:5001/s1e1", "imdb:tt0000001/s1e1"])
        #expect(merged[0].episode(for: MovieID(rawValue: "imdb:tt0000001/s1e1")) == episode)
        #expect(merged[0].episode(for: MovieID(rawValue: "tmdb:9999/s1e1")) == nil)
    }
}

@Suite struct ShowAvailabilityTests {
    typealias F = Fixtures

    /// Season 1 split across a and b, with episode 2 on both; season 2 on b
    /// only; a special on c.
    let catalogs = [
        F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [1, 2])]),
        F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: "1001", episodes: [2, 3], [F.episode(F.b, "b-s2e1", 2, 1)])]),
        F.catalog(F.c, shows: [F.show(F.c, "c1", tmdb: "1001", season: 0, episodes: [1])]),
    ]

    private func number(_ season: Int, _ episode: Int) -> EpisodeNumber {
        EpisodeNumber(season: season, episode: episode)
    }

    @Test func anEpisodeIsPlayableWhenAnyRemoteHoldingItIsOnline() throws {
        let entry = F.entry(catalogs, health: [F.a: F.online(20), F.b: .offline(lastSeen: nil), F.c: .unknown])
        #expect(try #require(entry.episode(number(1, 1))).isPlayable)
        #expect(try #require(entry.episode(number(1, 2))).isPlayable)
        #expect(try #require(entry.episode(number(1, 2))).nearestCopy?.remoteID == F.a)
        #expect(try #require(entry.episode(number(1, 3))).isPlayable == false)
        #expect(try #require(entry.episode(number(1, 3))).nearestCopy == nil)
        #expect(try #require(entry.episode(number(0, 1))).isPlayable == false)
    }

    @Test func seasonsAndTheShowAreSummarisedFromTheirEpisodes() throws {
        let seen = Date(timeIntervalSince1970: 1_800_000_000)
        let entry = F.entry(catalogs, health: [F.a: F.online(20), F.b: .offline(lastSeen: seen), F.c: .needsSignIn])
        #expect(entry.seasons.map(\.number) == [0, 1, 2])
        #expect(entry.seasons.map(\.isPlayable) == [false, true, false])
        #expect(entry.seasons.map(\.playableCount) == [0, 2, 0])
        #expect(entry.isPlayable)
        #expect(entry.episodeCount == 5)
        #expect(entry.playableCount == 2)
        #expect(entry.lastSeen == seen)

        // With every remote away the show is still listed, greyed out.
        let away = F.entry(catalogs, health: [F.a: .offline(lastSeen: seen - 60), F.b: .offline(lastSeen: seen)])
        #expect(away.isPlayable == false)
        #expect(away.playableCount == 0)
        #expect(away.episodeCount == 5)
        #expect(away.lastSeen == seen)
        #expect(try #require(away.episode(number(1, 1))).lastSeen == seen - 60)
    }

    @Test func theNearestCopyOfAnEpisodeIsOnTheFastestOnlineRemote() throws {
        let entry = F.entry(catalogs, health: [F.a: F.online(80), F.b: F.online(15), F.c: F.online(5)])
        let second = try #require(entry.episode(number(1, 2)))
        #expect(second.nearestCopy?.remoteID == F.b)
        #expect(second.copies.map(\.copy.remoteID) == [F.b, F.a])

        // When that copy fails, the next one is on the other remote, and
        // after both there is none.
        let failed: Set = [try #require(second.nearestCopy).id]
        let health: HealthSnapshot = [F.a: F.online(80), F.b: F.online(15)]
        let next = CopyChooser.nearest(of: second.episode.copies, health: health, excluding: failed)
        #expect(next?.remoteID == F.a)
        #expect(CopyChooser.nearest(of: second.episode.copies, health: health, excluding: failed.union([try #require(next).id])) == nil)
    }

    @Test func aFileOfSeveralEpisodesMakesEachOfThemPlayable() throws {
        let double = F.episode(F.a, "a-double", 1, 1, last: 2)
        let entry = F.entry(
            [
                F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [], [double])]),
                F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: "1001", episodes: [2])]),
            ],
            health: [F.a: F.online(10), F.b: .offline(lastSeen: nil)]
        )
        #expect(entry.episodes.map(\.isPlayable) == [true, true])
        #expect(try #require(entry.episode(number(1, 2))).nearestCopy == double)
    }

    @Test func theEpisodeAfterOneSkipsGapsAndSpecials() throws {
        let entry = F.entry(catalogs, health: [:])
        #expect(entry.episode(after: number(1, 1))?.episode.number == number(1, 2))
        #expect(entry.episode(after: number(1, 3))?.episode.number == number(2, 1))
        #expect(entry.episode(after: number(2, 1)) == nil)
        // Nothing follows a special, and a special follows nothing.
        #expect(entry.episode(after: number(0, 1)) == nil)
        #expect(entry.regularEpisodes.allSatisfy { !$0.episode.isSpecial })
    }

    @Test func playingOnStepsOverEpisodesWithNoCopyOnline() throws {
        // Episode 1 is on a; 2 on a and b; 3 and season 2 on b only.
        let all = F.entry(catalogs, health: [F.a: F.online(20), F.b: F.online(30)])
        #expect(all.playableEpisode(after: number(1, 1)).next?.episode.number == number(1, 2))
        #expect(all.playableEpisode(after: number(1, 1)).skipped.isEmpty)

        // With a away, episode 1 is gone and nothing else changes.
        let more = [
            F.catalog(F.a, shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [1, 2, 3, 5])]),
            F.catalog(F.b, shows: [F.show(F.b, "b1", tmdb: "1001", episodes: [1, 4, 6])]),
        ]
        let withoutB = F.entry(more, health: [F.a: F.online(20), F.b: .offline(lastSeen: nil)])
        let afterThree = withoutB.playableEpisode(after: number(1, 3))
        #expect(afterThree.next?.episode.number == number(1, 5))
        #expect(afterThree.skipped.map(\.episode.number) == [number(1, 4)])

        // Nothing online follows: everything after is named, and none is next.
        let afterFive = withoutB.playableEpisode(after: number(1, 5))
        #expect(afterFive.next == nil)
        #expect(afterFive.skipped.map(\.episode.number) == [number(1, 6)])

        // After the last episode and after a special there is nothing at all.
        #expect(withoutB.playableEpisode(after: number(1, 6)).next == nil)
        #expect(withoutB.playableEpisode(after: number(1, 6)).skipped.isEmpty)
        #expect(all.playableEpisode(after: number(0, 1)).next == nil)
        #expect(all.playableEpisode(after: number(0, 1)).skipped.isEmpty)
    }
}

@Suite struct ShowCatalogTests {
    typealias F = Fixtures

    @Test func showsAreSavedAndServedAfterARelaunch() async throws {
        let directory = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalog = RemoteCatalog(
            remoteID: F.a, movies: [F.copy(F.a, "m1", "Big Buck Bunny")],
            shows: [F.show(F.a, "a1", tmdb: "1001", episodes: [1, 2], [F.episode(F.a, "a-double", 1, 3, last: 4)])],
            fetchedAt: Date(timeIntervalSince1970: 0)
        )
        let first = CatalogCache(directory: directory)
        try await first.save(catalog)
        #expect(await CatalogCache(directory: directory).catalogs == [catalog])

        // A change to the shows alone is announced.
        var updates = await first.updates().makeAsyncIterator()
        _ = await updates.next()
        var changed = catalog
        changed.shows[0].episodes.removeLast()
        try await first.save(changed)
        #expect(await updates.next()?.first?.shows[0].episodes.count == 2)
    }

    @Test func aServersAnswerBecomesShowsWithTheirEpisodes() throws {
        func items(_ json: String) throws -> [ShowItem] {
            try JSONDecoder().decode(ShowItemsPage.self, from: Data(json.utf8)).Items
        }
        let series = try items(#"""
        {"Items":[
          {"Id":"s1","Name":"Potluck Test Show","SortName":"potluck test show","ProductionYear":2026,
           "ProviderIds":{"Tmdb":"1001","Tvdb":"5001","Imdb":"tt0000001","TvRage":""},"ImageTags":{"Primary":"tag"},
           "Genres":["Drama"," ","drama","Mystery"],"Studios":[{"Name":"Studio","Id":"x"}],"Tags":["one"],
           "People":[{"Name":"Ana Example","Id":"p1","Role":"Hero","Type":"Actor","PrimaryImageTag":"pt"},
                     {"Name":" ","Id":"p2","Type":"Actor"},{"Name":"Ben Sample","Id":"p3","Type":"Director"}],
           "OfficialRating":"TV-14","CommunityRating":8.25,"CriticRating":91,
           "DateCreated":"2026-06-01T10:00:00.0000000Z","PremiereDate":"2020-01-15T00:00:00.0000000Z","RunTimeTicks":18000000000},
          {"Id":"s2","Name":"Empty Show","ProviderIds":{}}
        ],"TotalRecordCount":2}
        """#)
        let episodes = try items(#"""
        {"Items":[
          {"Id":"e2","Name":"Two","SeriesId":"s1","SeriesName":"Potluck Test Show","ParentIndexNumber":1,"IndexNumber":2,
           "RunTimeTicks":12000000000,"LocationType":"FileSystem","DateCreated":"2026-07-01T00:00:00Z",
           "MediaSources":[{"Id":"e2","Container":"mkv","Size":1000,"MediaStreams":[
             {"Type":"Audio"},{"Type":"Video","Width":3840,"Height":2160,"VideoRange":"HDR","VideoRangeType":"HDR10",
              "IsAnamorphic":true,"AspectRatio":"2.40:1"}]}]},
          {"Id":"e3","Name":"Three","SeriesId":"s1","ParentIndexNumber":1,"IndexNumber":3,"DateCreated":"2026-05-01T00:00:00Z"},
          {"Id":"e1","Name":"One and a half","SeriesId":"s1","ParentIndexNumber":1,"IndexNumber":1,"IndexNumberEnd":2,
           "ProviderIds":{"Tvdb":"9001"},"UserData":{"Played":true,"PlaybackPositionTicks":0,"LastPlayedDate":"2026-12-07T15:04:05.1234567Z"}},
          {"Id":"e0","Name":"Special","SeriesId":"s1","ParentIndexNumber":0,"IndexNumber":1,
           "UserData":{"Played":false,"PlaybackPositionTicks":3000000000}},
          {"Id":"e9","Name":"Orphan","SeriesId":"s9","SeriesName":"Unlisted Show","ParentIndexNumber":1,"IndexNumber":1,
           "UserData":{"Played":false,"PlaybackPositionTicks":0}},
          {"Id":"ghost","Name":"Not there","SeriesId":"s1","ParentIndexNumber":1,"IndexNumber":4,"LocationType":"Virtual"}
        ],"TotalRecordCount":6}
        """#)
        #expect(episodes.map(\.isVirtual) == [false, false, false, false, false, true])

        let shows = ShowFetcher.assemble(series: series, episodes: episodes.filter { !$0.isVirtual }, on: F.a)
        // The series with no episode is left out; the episode of an
        // unlisted series comes with a show made from its series name.
        #expect(shows.map(\.title) == ["Potluck Test Show", "Unlisted Show"])
        let show = shows[0]
        #expect(show.id == CopyID(remoteID: F.a, itemID: "s1"))
        #expect((show.tmdbID, show.tvdbID, show.imdbID) == ("1001", "5001", "tt0000001"))
        #expect(show.year == 2026)
        #expect(show.posterTag == "tag")
        #expect(show.episodes.map(\.itemID) == ["e0", "e1", "e2", "e3"])
        #expect(show.episodes[1].numbers.map(\.episode) == [1, 2])
        #expect(show.episodes[1].tvdbID == "9001")
        #expect(show.episodes[2].runtime == 1200)
        #expect(show.episodes[2].sources == [MovieCopy.Source(
            id: "e2", container: "mkv", sizeInBytes: 1000,
            // Shown at 2.40:1, its pixels not being square.
            video: VideoInfo(width: 3840, height: 2160, range: "HDR", rangeType: "HDR10", anamorphicAspect: 2.4)
        )])

        // Metadata: names trimmed, blanks and repeats left out.
        let metadata = show.metadata
        #expect(metadata.genres == ["Drama", "Mystery"])
        #expect(metadata.studios == ["Studio"])
        #expect(metadata.tags == ["one"])
        #expect(metadata.people == [
            PersonCredit(name: "Ana Example", kind: .actor, role: "Hero", personID: "p1", imageTag: "pt"),
            PersonCredit(name: "Ben Sample", kind: .director, personID: "p3"),
        ])
        #expect(metadata.officialRating == "TV-14")
        #expect(metadata.communityRating == 8.25)
        #expect(metadata.criticRating == 91)
        #expect(metadata.releaseDate == MovieFetcher.date("2020-01-15T00:00:00Z"))
        #expect(show.runtime == 1800)
        // The first episode here arrived before the series item was made.
        #expect(metadata.dateAdded == MovieFetcher.date("2026-05-01T00:00:00Z"))
        #expect(show.latestEpisodeAdded == MovieFetcher.date("2026-07-01T00:00:00Z"))

        // Only what the account played or stopped partway through.
        let states = ShowFetcher.playStates(series: series, episodes: episodes, on: F.a)
        #expect(states.map(\.copyID.itemID) == ["e1", "e0"])
        #expect(states[0].isPlayed)
        #expect(states[0].showTMDBID == "1001")
        #expect(states[0].showTVDBID == "5001")
        #expect(states[0].showCopyID == CopyID(remoteID: F.a, itemID: "s1"))
        #expect(states[0].numbers.map(\.episode) == [1, 2])
        #expect(states[0].lastPlayedAt != nil)
        #expect(states[1].position == 300)
        #expect(states[1].season == 0)
    }
}
