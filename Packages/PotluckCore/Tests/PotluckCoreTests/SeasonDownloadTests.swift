// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
@testable import Downloads
import Foundation
import HealthChecks
import Merging
import Remotes
import Testing

/// Downloading a season or a whole show in one go.
@Suite struct SeasonDownloadTests {
    typealias F = Fixtures

    /// A 4K file of 40 MB lasting 20 minutes: heavier than every size.
    private static let fileSize: Int64 = 40_000_000

    private static func episode(
        _ remote: RemoteID, _ season: Int?, _ episode: Int?, last: Int? = nil, size: Int64? = fileSize
    ) -> EpisodeCopy {
        var copy = F.episode(remote, "\(remote)-s\(season ?? -1)e\(episode ?? -1)", season, episode, last: last)
        copy.sources = [MovieCopy.Source(id: "source-\(copy.id.itemID)", container: "mkv", sizeInBytes: size, video: VideoInfo(width: 3840, height: 2160))]
        return copy
    }

    /// Specials, two seasons of three, and one episode with no number.
    private static func show(health: RemoteHealth = F.online(10)) -> ShowEntry {
        let episodes = [episode(F.a, 0, 1)]
            + (1 ... 3).map { episode(F.a, 1, $0) }
            + (1 ... 3).map { episode(F.a, 2, $0) }
            + [episode(F.a, nil, nil)]
        let copy = ShowCopy(remoteID: F.a, itemID: "series", title: "Potluck Test Show", tmdbID: "4242", episodes: episodes)
        return F.entry([F.catalog(F.a, shows: [copy])], health: [F.a: health])
    }

    private static func numbers(_ batch: EpisodeBatch) -> [String] {
        batch.planned.map { $0.episode.episode.number?.description ?? "?" }
    }

    // MARK: Planning

    @Test func aSeasonIsEveryEpisodeOfItInOrder() {
        let show = Self.show()
        let batch = EpisodeBatch(.season(2), of: show, at: .p1080, existing: [])
        #expect(Self.numbers(batch) == ["s2e1", "s2e2", "s2e3"])
        #expect(batch.downloads.allSatisfy { $0.quality == .p1080 && $0.state == .queued && $0.title == "Potluck Test Show" })
        #expect(batch.downloads.map(\.addedAt) == batch.downloads.map(\.addedAt).sorted())
        #expect(batch.alreadyThere == 0)
    }

    @Test func specialsOnlyWhenTheirSeasonIsChosenAndUnnumberedNever() {
        let show = Self.show()
        let all = EpisodeBatch(.all, of: show, at: .p720, existing: [])
        #expect(Self.numbers(all) == ["s1e1", "s1e2", "s1e3", "s2e1", "s2e2", "s2e3"])
        let specials = EpisodeBatch(.season(0), of: show, at: .p720, existing: [])
        #expect(Self.numbers(specials) == ["s0e1"])
    }

    @Test func unwatchedStartsAtTheNextEpisodeAndLeavesWatchedOnesOut() {
        let show = Self.show()
        let watched: Set<String> = ["s1e1", "s2e2"]
        let batch = EpisodeBatch(
            .unwatched, of: show, at: .p1080, existing: [],
            isPlayed: { watched.contains($0.episode.number?.description ?? "") },
            next: EpisodeNumber(season: 1, episode: 3)
        )
        // s1e2 is before the next one, s2e2 is watched.
        #expect(Self.numbers(batch) == ["s1e3", "s2e1", "s2e3"])
        let fromStart = EpisodeBatch(.unwatched, of: show, at: .p1080, existing: [], isPlayed: { _ in false })
        #expect(fromStart.count == 6)
    }

    @Test func episodesDownloadedOrOnTheirWayAreSkipped() {
        let show = Self.show()
        let first = EpisodeBatch(.season(1), of: show, at: .p1080, existing: [])
        var done = first.downloads[0]
        done.state = .done
        let queued = first.downloads[2]
        let again = EpisodeBatch(.season(1), of: show, at: .p480, existing: [done, queued])
        #expect(Self.numbers(again) == ["s1e2"])
        #expect(again.alreadyThere == 2)
    }

    @Test func aFileOfSeveralEpisodesIsDownloadedOnce() {
        let episodes = [Self.episode(F.a, 1, 1, last: 2), Self.episode(F.a, 1, 3)]
        let copy = ShowCopy(remoteID: F.a, itemID: "series", title: "Potluck Test Show", tmdbID: "4242", episodes: episodes)
        let show = F.entry([F.catalog(F.a, shows: [copy])], health: [F.a: F.online(10)])
        #expect(show.season(1)?.episodes.count == 3)

        let batch = EpisodeBatch(.season(1), of: show, at: .p1080, existing: [])
        #expect(Self.numbers(batch) == ["s1e1", "s1e3"])
        #expect(batch.alreadyThere == 1)
        let two = MovieID.episode(EpisodeNumber(season: 1, episode: 2), of: show.id)
        #expect(batch.downloads[0].otherEpisodes == [two])

        // Once that file is there, both of its episodes are.
        var done = batch.downloads[0]
        done.state = .done
        let state = EpisodeDownloadState(of: show.season(1)!.episodes, in: [done])
        #expect(state.downloaded == 2)
        #expect(state.episodes == 3)
    }

    @Test func episodesWithNoCopyOnlineArePlannedAndWait() {
        let show = Self.show(health: .offline(lastSeen: nil))
        let batch = EpisodeBatch(.season(1), of: show, at: .p1080, existing: [])
        #expect(batch.count == 3)
        #expect(batch.waitingCount == 3)
    }

    @Test func theSizeComesFromTheFilesOrTheLevelsBitrate() {
        let show = Self.show()
        // 20 minutes at 6 Mbps: 900 MB, more than the 40 MB file, so the
        // file's size is the most it can be.
        let p1080 = EpisodeBatch(.season(1), of: show, at: .p1080, existing: [])
        #expect(p1080.estimatedBytes == 3 * Self.fileSize)
        let original = EpisodeBatch(.season(1), of: show, at: .original, existing: [])
        #expect(original.estimatedBytes == 3 * Self.fileSize)

        // A file of unknown size: the bitrate over the length.
        let copy = ShowCopy(
            remoteID: F.a, itemID: "series", title: "Potluck Test Show", tmdbID: "4242",
            episodes: [Self.episode(F.a, 1, 1, size: nil)]
        )
        let unsized = F.entry([F.catalog(F.a, shows: [copy])], health: [F.a: F.online(10)])
        let p480 = EpisodeBatch(.season(1), of: unsized, at: .p480, existing: [])
        #expect(p480.estimatedBytes == Int64(1200 * Double(DownloadQuality.p480.conversion!.bytesPerSecond)))
        #expect(p480.unknownSizes == 0)
        let unknown = EpisodeBatch(.season(1), of: unsized, at: .original, existing: [])
        #expect(unknown.unknownSizes == 1)

        #expect(p1080.exceeds(available: Self.fileSize))
        #expect(!p1080.exceeds(available: 10 * Self.fileSize))
        #expect(!p1080.exceeds(available: nil))
    }

    // MARK: State and the list

    @Test func aSeasonSaysHowManyAreDownloadedAndOnTheirWay() {
        let show = Self.show()
        var downloads = EpisodeBatch(.season(1), of: show, at: .p1080, existing: []).downloads
        downloads[0].state = .done
        downloads[1].state = .downloading
        downloads[1].expectedBytes = 100
        downloads[1].bytesWritten = 50
        downloads[2].state = .paused
        let state = EpisodeDownloadState(of: show.season(1)!.episodes, in: downloads)
        #expect(state.episodes == 3)
        #expect(state.downloaded == 1)
        #expect(state.active == 1)
        #expect(state.stopped == 1)
        #expect(state.downloadIDs == Set(downloads.map(\.id)))
        #expect(state.unfinishedIDs == [downloads[1].id, downloads[2].id])
        #expect(state.progress == 0.25)
        #expect(!state.isComplete)
        #expect(EpisodeDownloadState(of: show.season(2)!.episodes, in: downloads).isEmpty)
    }

    @Test func theListGroupsEpisodesUnderTheirShowAndSeason() {
        let show = Self.show()
        let start = Date(timeIntervalSince1970: 1000)
        // Season 2 asked for first, then season 1, then a film.
        let two = EpisodeBatch(.season(2), of: show, at: .p1080, existing: [], now: start).downloads
        let one = EpisodeBatch(.season(1), of: show, at: .p1080, existing: [], now: start + 10).downloads
        let film = Download(item: .film(MovieID(rawValue: "tmdb:10378")), title: "Film", quality: .p1080, addedAt: start + 20)
        let groups = DownloadGroup.grouped(two + one.reversed() + [film])
        #expect(groups.count == 2)
        guard case .film = groups[0], case let .show(shown) = groups[1] else {
            Issue.record("expected the film, then the show")
            return
        }
        #expect(shown.title == "Potluck Test Show")
        #expect(shown.seasons.map(\.number) == [1, 2])
        #expect(shown.seasons[0].downloads.map(\.id) == one.map(\.id))
        #expect(shown.seasons[1].downloads.map(\.id) == two.map(\.id))
    }

    // MARK: Queueing

    @Test func aSeasonIsQueuedInOrderAndEachEpisodeDownloads() async throws {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = Data((0 ..< 50_000).map { UInt8($0 % 251) })
        let server = StubServer("season") { _, _ in .bytes(200, bytes) }
        let sources = StandInSources([F.a: server])
        sources.setOnline([DownloadCopy(
            id: CopyID(remoteID: F.a, itemID: "item"), mediaSourceID: "source", video: VideoInfo(width: 640, height: 360),
            sizeInBytes: Int64(bytes.count), container: "mkv", runtime: 600
        )])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let manager = DownloadManager(
            store: DownloadStore(dataDirectory: folder), sources: sources,
            configuration: configuration, retryDelay: .milliseconds(50), recheckInterval: .seconds(3600)
        )
        await manager.start()

        let show = Self.show()
        let batch = EpisodeBatch(.season(1), of: show, at: .p1080, existing: [])
        let added = await manager.download(batch.downloads)
        #expect(added.map(\.id) == batch.downloads.map(\.id))
        // Asking again adds nothing.
        let again = EpisodeBatch(.season(1), of: show, at: .p1080, existing: await manager.store.all)
        #expect(again.isEmpty)
        #expect(await manager.download(batch.downloads).map(\.id) == batch.downloads.map(\.id))
        #expect(await manager.store.all.count == 3)

        let updates = await manager.store.updates()
        let finished = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await list in updates where list.count == 3 && list.allSatisfy(\.isDone) { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(60))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        #expect(finished)
        let all = await manager.store.all
        #expect(all.map(\.id) == batch.downloads.map(\.id))
        let finishedAt = all.compactMap(\.finishedAt)
        #expect(finishedAt == finishedAt.sorted())
        let ids = Set(show.season(1)!.episodes.map(\.id))
        #expect(await manager.store.downloadedIDs == ids)

        // Removing the season's downloads removes them all.
        await manager.remove(Set(all.map(\.id)))
        #expect(await manager.store.all.isEmpty)
    }

    @Test func aSeasonWithNoServerOnlineWaits() async throws {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sources = StandInSources([:])
        let manager = DownloadManager(
            store: DownloadStore(dataDirectory: folder), sources: sources,
            configuration: .ephemeral, retryDelay: .milliseconds(50), recheckInterval: .seconds(3600)
        )
        await manager.start()
        let batch = EpisodeBatch(.season(1), of: Self.show(health: .offline(lastSeen: nil)), at: .p1080, existing: [])
        await manager.download(batch.downloads)
        let updates = await manager.store.updates()
        let waiting = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await list in updates where list.count == 3 && list.allSatisfy({ $0.state == .waiting }) { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(60))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        #expect(waiting)
    }

    @Test func aFileOfSeveralEpisodesCoversThemOnTheDevice() async throws {
        let folder = F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(dataDirectory: folder)
        let show = ShowID.tmdb("4242")
        let one = MovieID.episode(EpisodeNumber(season: 1, episode: 1), of: show)
        let two = MovieID.episode(EpisodeNumber(season: 1, episode: 2), of: show)
        var download = Download(item: .episode(one, show: show), title: "Show", quality: .original)
        var copy = DownloadCopy(id: CopyID(remoteID: F.a, itemID: "x"), mediaSourceID: nil, video: nil, sizeInBytes: 1, container: "mkv", runtime: 1)
        copy.episodeNumbers = [EpisodeNumber(season: 1, episode: 1), EpisodeNumber(season: 1, episode: 2)]
        download.chose(copy)
        #expect(download.otherEpisodes == [two])
        let added = await store.add(download)
        // Asking for the second episode gives the file that holds it.
        let second = await store.add(Download(item: .episode(two, show: show), title: "Show", quality: .original))
        #expect(second.id == added.id)
        #expect(await store.versions(for: [two]).map(\.id) == [added.id])
        await store.update(added.id) { $0.state = .done }
        #expect(await store.downloadedIDs == [one, two])

        // A list saved before the field existed still reads.
        let json = #"[{"id":"\#(UUID().uuidString)","item":{"film":{"_0":"tmdb:1"}},"title":"Film","quality":"1080p","state":{"queued":{}},"bytesWritten":0,"isEstimate":false,"addedAt":0}]"#
        let old = try JSONDecoder().decode([Download].self, from: Data(json.utf8))
        #expect(old.first?.otherEpisodes == nil)
    }
}
