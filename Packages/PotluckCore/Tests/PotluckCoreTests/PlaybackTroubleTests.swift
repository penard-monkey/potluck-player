// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import HealthChecks
import Merging
import Remotes
import Testing
import WatchHistory

/// Whether a stream whose picture does not move is left. The times are the
/// ones the app measures, given here.
@Suite struct StreamTroubleTests {
    typealias Stream = PlaybackTrouble.Stream

    private func action(
        after seconds: Int, opening: Bool = true, playlist: Bool = true, converted: Bool = false, paused: Bool = false,
        mayPlay: Bool = true, away: Bool = false, data: Int? = nil, server: PlaybackTrouble.Server? = .answers, sends: Bool? = nil
    ) -> Stream.Action {
        Stream(
            inPlaylist: playlist, isOpening: opening, isConverted: converted, isPaused: paused, mayPlay: mayPlay,
            isAway: away, quiet: .seconds(seconds), sinceData: data.map { .seconds($0) }, server: server, sendsData: sends
        ).action
    }

    @Test func theServerIsAskedAfterAWhile() {
        #expect(action(after: 12, server: nil) == .wait)
        #expect(action(after: 13, server: nil) == .askServer)
        #expect(action(after: 15, playlist: false, server: nil) == .wait)
        #expect(action(after: 16, playlist: false, server: nil) == .askServer)
        for playlist in [true, false] {
            #expect(action(after: 6, opening: false, playlist: playlist, server: nil) == .wait)
            #expect(action(after: 7, opening: false, playlist: playlist, server: nil) == .askServer)
        }
    }

    @Test func aSilentServerIsLeft() {
        // Its fifteen seconds first, in a playlist: it may be a blip.
        #expect(action(after: 13, server: .silent) == .wait)
        #expect(action(after: 15, server: .silent) == .leave)
        #expect(action(after: 7, opening: false, server: .silent) == .leave)
        #expect(action(after: 16, playlist: false, server: .silent) == .leave)
        #expect(action(after: 13, server: .answersElsewhere) == .leave)
    }

    @Test func aServerThatSendsNothingIsLeft() {
        #expect(action(after: 13) == .askForData)
        #expect(action(after: 14, sends: false) == .wait)
        #expect(action(after: 15, sends: false) == .leave)
        // The engine opened it and has taken nothing in since.
        #expect(action(after: 15, data: 5) == .leave)
    }

    @Test func slowIsNotDead() {
        #expect(action(after: 15, sends: true) == .wait)
        #expect(action(after: 59, sends: true) == .wait)
        #expect(action(after: 59, data: 1) == .wait)
        #expect(action(after: 60, sends: true) == .leave)
        #expect(action(after: 60, data: 0) == .leave)
        #expect(action(after: 40, opening: false, data: 1) == .wait)
    }

    @Test func aConversionHasLongerToStart() {
        #expect(action(after: 29, converted: true) == .wait)
        #expect(action(after: 30, converted: true) == .leave)
        #expect(action(after: 30, converted: true, data: 1) == .wait)
        #expect(action(after: 19, converted: true, away: true) == .wait)
        #expect(action(after: 20, converted: true, away: true) == .leave)
        // Not once its picture has shown.
        #expect(action(after: 15, opening: false, converted: true) == .leave)
    }

    @Test func aStreamThatStoppedPartwayIsLeft() {
        #expect(action(after: 14, opening: false, data: 10) == .wait)
        #expect(action(after: 15, opening: false, data: 10) == .leave)
        #expect(action(after: 15, opening: false) == .askForData)
        #expect(action(after: 17, opening: false, sends: false) == .leave)
    }

    @Test func outsideAPlaylistAServerThatAnswersIsWaitedFor() {
        #expect(action(after: 600, playlist: false) == .wait)
        #expect(action(after: 600, opening: false, playlist: false) == .wait)
    }

    @Test func aPauseIsNoStall() {
        for server in [nil, PlaybackTrouble.Server.silent, .answers, .answersElsewhere] {
            #expect(action(after: 600, paused: true, server: server) == .wait)
            #expect(action(after: 600, mayPlay: false, server: server) == .wait)
        }
    }
}

/// What becomes of a title no copy of which plays.
@Suite struct StuckTests {
    typealias Stuck = PlaybackTrouble.Stuck

    private func action(
        waited: Int, started: Bool = false, playlist: Bool = true, byHand: Bool = false, paused: Bool = false,
        mayPlay: Bool = true, away: Bool = false, sleeps: Bool = false, mayComeBack: Bool = true, answers: Bool = false,
        next: Bool = true
    ) -> Stuck.Action {
        Stuck(
            inPlaylist: playlist, hasStarted: started, isByHand: byHand, isPaused: paused, mayPlay: mayPlay, isAway: away,
            sleepsAfterThis: sleeps, mayComeBack: mayComeBack, serverAnswers: answers, waited: .seconds(waited), hasNext: next
        ).action
    }

    @Test func neverStarted() {
        #expect(action(waited: 14) == .wait)
        #expect(action(waited: 15) == .goOn)
        // A file that cannot be played is known at once.
        #expect(action(waited: 0, mayComeBack: false) == .goOn)
    }

    @Test func stoppedPartway() {
        #expect(action(waited: 29, started: true) == .wait)
        #expect(action(waited: 30, started: true) == .goOn)
        #expect(action(waited: 14, started: true, away: true) == .wait)
        #expect(action(waited: 15, started: true, away: true) == .goOn)
        #expect(action(waited: 30, started: true, answers: true) == .goOn)
    }

    @Test func askedForByHand() {
        #expect(action(waited: 14, byHand: true) == .wait)
        #expect(action(waited: 15, byHand: true) == .stop)
        #expect(action(waited: 0, byHand: true, mayComeBack: false) == .stop)
        // Once it has started it is like any other.
        #expect(action(waited: 30, started: true, byHand: true) == .goOn)
        // Nobody would see the message.
        #expect(action(waited: 15, byHand: true, away: true) == .goOn)
    }

    @Test func nothingLeft() {
        #expect(action(waited: 15, next: false) == .stopAtTheEnd)
        #expect(action(waited: 0, mayComeBack: false, next: false) == .stopAtTheEnd)
        // Its place is waited for as long as its server is away.
        #expect(action(waited: 600, started: true, next: false) == .wait)
        #expect(action(waited: 30, started: true, answers: true, next: false) == .stopAtTheEnd)
    }

    @Test func theSleepTimerIsKept() {
        #expect(action(waited: 14, sleeps: true) == .wait)
        #expect(action(waited: 15, sleeps: true) == .stop)
        #expect(action(waited: 30, started: true, sleeps: true) == .stop)
        #expect(action(waited: 15, away: true, sleeps: true) == .stop)
    }

    @Test func pausedNothingIsSkipped() {
        for started in [true, false] {
            #expect(action(waited: 600, started: started, paused: true) == .wait)
            #expect(action(waited: 600, started: started, mayPlay: false) == .wait)
            #expect(action(waited: 600, started: started, paused: true, mayComeBack: false) == .wait)
        }
    }

    @Test func outsideAPlaylistNothingChanges() {
        #expect(action(waited: 600, playlist: false) == .wait)
        #expect(action(waited: 600, started: true, playlist: false, away: true) == .wait)
        #expect(action(waited: 0, playlist: false, mayComeBack: false) == .stop)
        #expect(action(waited: 0, playlist: false, away: true, mayComeBack: false) == .goOn)
    }
}

@Suite struct SkipRunTests {
    typealias F = Fixtures

    @Test func oneNoteWhateverTheNumber() {
        var run = SkipRun()
        #expect(run.note == nil)
        #expect(!run.wantsReady)
        run.skip("“One”", because: "the file could not be played")
        #expect(run.note == "“One” was skipped: the file could not be played.")
        #expect(!run.wantsReady)
        run.skip("“Two”", because: "no server holding it is answering", silent: [F.a])
        run.pass(over: 2)
        #expect(run.count == 4)
        #expect(run.note == "4 titles were skipped: they could not be played now.")
        #expect(run.wantsReady)
        #expect(run.silent == [F.a])
    }

    private func film(_ remote: RemoteID, _ item: String, health: HealthSnapshot, downloaded: Bool = false) -> PlaylistEntry {
        let movie = MovieMerger.merge([F.catalog(remote, [F.copy(remote, item, item, tmdb: item)])])[0]
        return .film(LibraryEntry(movie: movie, health: health, downloaded: downloaded ? [movie.id] : []))
    }

    /// After a server fell silent, its titles are passed over, those of the
    /// 45 seconds' grace too, down to a download.
    @Test func theRunReachesWhatIsReady() {
        let health: HealthSnapshot = [
            F.a: .reconnecting(since: .now, lastResponseTime: .milliseconds(10)), F.b: F.online(20), F.c: F.online(30),
        ]
        let entries = [
            film(F.a, "1", health: health), film(F.a, "2", health: health), film(F.c, "3", health: health),
            film(F.a, "4", health: health, downloaded: true), film(F.b, "5", health: health),
        ]
        #expect(entries.map(\.isPlayable) == [true, true, true, true, true])
        #expect(entries.map { $0.isReady() } == [false, false, true, true, true])
        // c was found silent since that check.
        let step = PlaybackQueue(entries: entries).step(after: 0) { $0.isReady(without: [F.a, F.c]) ? $0 : nil }
        #expect(step.next == 3)
        #expect(step.skipped.count == 2)
    }
}

/// A title that never shows a picture leaves no trace.
@Suite struct UnstartedHistoryTests {
    typealias F = Fixtures

    private func setUp() -> (MergedMovie, PlaybackSession, WatchHistoryStore) {
        let movie = MovieMerger.merge([F.catalog(F.a, [F.copy(F.a, "x", "X", tmdb: "1", runtime: 1000)])])[0]
        let history = WatchHistoryStore(file: nil)
        return (movie, PlaybackSession(movie: movie, copy: movie.copies[0], connection: nil, history: history), history)
    }

    @Test func nothingIsSavedWithoutAPicture() async {
        let (movie, session, history) = setUp()
        await session.started(at: .zero, savesPlace: false)
        await session.stopped(at: .zero, savesPlace: false)
        #expect(await history.entry(for: movie) == nil)
    }

    @Test func aSavedPlaceIsNotTouched() async {
        let (movie, session, history) = setUp()
        await history.record(position: 300, duration: 1000, for: movie.id)
        let before = await history.entry(for: movie)
        await session.started(at: .seconds(300), savesPlace: false)
        await session.stopped(at: .seconds(300), savesPlace: false)
        #expect(await history.entry(for: movie) == before)
    }

    @Test func theFirstPictureSavesThePlace() async {
        let (movie, session, history) = setUp()
        await session.started(at: .seconds(300), savesPlace: false)
        await session.progressed(to: .seconds(301))
        #expect(await history.entry(for: movie)?.position == 301)
        // Stopped partway: its real place, and not watched.
        await session.stopped(at: .seconds(420))
        let entry = await history.entry(for: movie)
        #expect(entry?.position == 420)
        #expect(entry?.isPlayed == false)
    }
}
