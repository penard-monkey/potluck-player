// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Merging
import Remotes

/// What to do about a title that does not play: the stream does not start,
/// stops partway, or fails. A playlist skips what will not play; anything
/// else (a lone film, a show or a collection played as itself) waits for its
/// server, or says what is wrong and leaves it to the person. With a
/// downloaded version on the device, that plays before any of it.
///
/// Two questions, each a value made from how things are now: whether to
/// leave the stream in use (`Stream`), and what to do once no other copy is
/// left to try (`Stuck`). The app measures the times and acts on the answers.
public enum PlaybackTrouble {
    /// How long a stream may take to show its first picture.
    public static let firstPicture: Duration = .seconds(15)
    /// The same when the server converts it, which it has to start doing.
    public static let firstConvertedPicture: Duration = .seconds(30)
    /// The same with nobody looking (see `comesBackAway`).
    public static let firstConvertedPictureAway: Duration = .seconds(20)
    /// How long the picture stands still before the server is asked
    /// whether it is there.
    public static let standstill: Duration = .seconds(6)
    /// How long it may stand still on a server that is there.
    public static let stopped: Duration = .seconds(15)
    /// However much is still coming in, a stream with no picture for this
    /// long is left.
    public static let limit: Duration = .seconds(60)
    /// Data this recent means the stream is slow, not dead.
    public static let recentData: Duration = .seconds(5)
    /// How long a title that stopped partway waits for a server.
    public static let comesBack: Duration = .seconds(30)
    /// The same with nobody looking: the system gives an app that has gone
    /// silent in the background about 30 seconds in all.
    public static let comesBackAway: Duration = .seconds(15)
    /// How far a title must get past where it stopped before a new stop
    /// counts as another one: a file damaged at one place stops there again.
    public static let playedOn: Duration = .seconds(10)

    /// What a server said when asked whether it is there.
    public enum Server: Sendable, Equatable {
        case silent
        case answers
        /// It answers at another of its addresses.
        case answersElsewhere
    }

    /// The stream in use, while its picture does not move.
    public struct Stream: Sendable, Equatable {
        public enum Action: Sendable, Equatable {
            case wait
            /// Ask whether the server is there, then decide again.
            case askServer
            /// The engine cannot say whether anything comes in: ask the
            /// server for the start of the stream, then decide again.
            case askForData
            /// Leave it, for another address, another copy or another title.
            case leave
        }

        /// Or a download can take over: a dead stream is left, not waited for.
        public var inPlaylist: Bool
        /// No picture of this stream has shown yet.
        public var isOpening: Bool
        public var isConverted: Bool
        public var isPaused: Bool
        /// Whether it may play where the app is: not a picture in the
        /// background with nothing to show it.
        public var mayPlay: Bool
        /// It plays with nobody looking at the player.
        public var isAway: Bool
        /// Since it was asked for, or since the picture last moved.
        public var quiet: Duration
        /// Since the engine last took anything in; nil when it cannot say.
        public var sinceData: Duration?
        /// Nil until asked.
        public var server: Server?
        /// Whether the server sends the start of the stream; nil until asked.
        public var sendsData: Bool?

        public init(
            inPlaylist: Bool, isOpening: Bool, isConverted: Bool = false, isPaused: Bool = false, mayPlay: Bool = true,
            isAway: Bool = false, quiet: Duration, sinceData: Duration? = nil, server: Server? = nil, sendsData: Bool? = nil
        ) {
            self.inPlaylist = inPlaylist
            self.isOpening = isOpening
            self.isConverted = isConverted
            self.isPaused = isPaused
            self.mayPlay = mayPlay
            self.isAway = isAway
            self.quiet = quiet
            self.sinceData = sinceData
            self.server = server
            self.sendsData = sendsData
        }

        public var action: Action {
            guard !isPaused, mayPlay else { return .wait }
            // Asked a little early in a playlist: a sleeping machine takes
            // three seconds not to answer.
            let asksAfter = !isOpening ? standstill : inPlaylist ? firstPicture - .seconds(3) : firstPicture
            guard quiet > asksAfter else { return .wait }
            switch server {
            case nil: return .askServer
            case .answersElsewhere: return .leave
            case .silent: return inPlaylist && isOpening && quiet < firstPicture ? .wait : .leave
            case .answers: break
            }
            guard inPlaylist else { return .wait }
            guard quiet < limit else { return .leave }
            let conversion = isAway ? firstConvertedPictureAway : firstConvertedPicture
            if quiet < (!isOpening ? stopped : isConverted ? conversion : firstPicture) {
                // Early too, so that the answer is there in time.
                return isOpening && !isConverted && sinceData == nil && sendsData == nil ? .askForData : .wait
            }
            if let sinceData { return sinceData < recentData ? .wait : .leave }
            if isConverted { return .leave }
            switch sendsData {
            case nil: return .askForData
            case true?: return .wait
            case false?: return .leave
            }
        }
    }

    /// A title with no copy left to try now.
    public struct Stuck: Sendable, Equatable {
        public enum Action: Sendable, Equatable {
            /// Wait for a server holding it, looking every few seconds.
            case wait
            /// Go on to the list's next title that can be played.
            case goOn
            /// Say what is wrong and leave it to the person.
            case stop
            /// The same, with nothing left in the list to go on to.
            case stopAtTheEnd
        }

        public var inPlaylist: Bool
        /// Its picture showed, on whichever copy.
        public var hasStarted: Bool
        /// The person asked for this very title: Previous, or Play on one
        /// brought back at launch.
        public var isByHand: Bool
        public var isPaused: Bool
        public var mayPlay: Bool
        /// It plays with nobody looking at the player.
        public var isAway: Bool
        /// The sleep timer is set to the end of this title.
        public var sleepsAfterThis: Bool
        /// It failed for want of a server, not because of its file.
        public var mayComeBack: Bool
        /// The server it was on is there, and still does not play it.
        public var serverAnswers: Bool
        /// Since its last stream was asked for or, once started, since it
        /// stopped.
        public var waited: Duration
        /// Whether the list has a title after it that can be played.
        public var hasNext: Bool

        public init(
            inPlaylist: Bool, hasStarted: Bool, isByHand: Bool = false, isPaused: Bool = false, mayPlay: Bool = true,
            isAway: Bool = false, sleepsAfterThis: Bool = false, mayComeBack: Bool, serverAnswers: Bool = false,
            waited: Duration, hasNext: Bool
        ) {
            self.inPlaylist = inPlaylist
            self.hasStarted = hasStarted
            self.isByHand = isByHand
            self.isPaused = isPaused
            self.mayPlay = mayPlay
            self.isAway = isAway
            self.sleepsAfterThis = sleepsAfterThis
            self.mayComeBack = mayComeBack
            self.serverAnswers = serverAnswers
            self.waited = waited
            self.hasNext = hasNext
        }

        public var action: Action {
            guard inPlaylist else { return mayComeBack ? .wait : isAway && hasNext ? .goOn : .stop }
            guard !isPaused, mayPlay else { return .wait }
            if mayComeBack, waited < (hasStarted ? isAway ? comesBackAway : comesBack : firstPicture) { return .wait }
            if sleepsAfterThis { return .stop }
            if isByHand, !hasStarted, !isAway { return .stop }
            if hasNext { return .goOn }
            // Its place is worth waiting for, unless waiting has shown that
            // the server is there and does not play it.
            if hasStarted, mayComeBack, !serverAnswers { return .wait }
            return .stopAtTheEnd
        }
    }
}

extension PlaylistEntry {
    /// Whether it would play at once: downloaded, or on a server that
    /// answered at the last check. `isPlayable` also counts a server that
    /// has only just stopped answering. `silent` are servers known not to
    /// answer whatever that check said.
    public func isReady(without silent: Set<RemoteID> = []) -> Bool {
        let isDownloaded = switch self {
        case let .film(entry): entry.isDownloaded
        case let .episode(entry, _): entry.isDownloaded
        }
        return isDownloaded || answers(without: silent)
    }

    /// Whether a server holding it answered at the last check, not counting
    /// the `silent` ones.
    public func answers(without silent: Set<RemoteID> = []) -> Bool {
        switch self {
        case let .film(entry): entry.copies.contains { $0.health.isOnline && !silent.contains($0.copy.id.remoteID) }
        case let .episode(entry, _): entry.copies.contains { $0.health.isOnline && !silent.contains($0.copy.id.remoteID) }
        }
    }
}

/// The titles skipped one after another, up to the one tried now. A picture
/// ends the run.
public struct SkipRun: Sendable, Equatable {
    /// How many were skipped, those passed over included.
    public private(set) var count = 0
    /// Servers that did not answer: titles only they hold are passed over
    /// for the rest of the run.
    public private(set) var silent: Set<RemoteID> = []
    /// Whether to go only to what is ready (`PlaylistEntry.isReady`).
    public var wantsReady: Bool { !silent.isEmpty }
    private var first = ""

    public init() {}

    /// One more: `name` for the message, `reason` a clause ("the file could
    /// not be played"), and the server when it did not answer.
    public mutating func skip(_ name: String, because reason: String, silent remotes: Set<RemoteID> = []) {
        if count == 0 { first = "\(name) was skipped: \(reason)." }
        count += 1
        silent.formUnion(remotes)
    }

    /// Titles passed over on the way to the next.
    public mutating func pass(over others: Int) { count += others }

    /// What the player says, whatever the number: one note.
    public var note: String? {
        switch count {
        case 0: nil
        case 1: first
        default: "\(count) titles were skipped: they could not be played now."
        }
    }
}
