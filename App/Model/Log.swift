// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Merging
import os

/// The app's log. Read it with
/// `log stream --predicate 'subsystem == "com.penard.potluckplayer"'`.
///
/// Messages are public in the log, and the developers read them when a
/// person sends a bug report (`Feedback.swift`), so they must never hold a
/// token, a password, a stream address (which carries the token), a
/// username or a title. Name a film, show or episode with `labels`, a server
/// with `AppModel.logName`. `scripts/check-log-titles` looks for slips.
enum Log {
    /// Films, shows and episodes as the log names them, salted once per
    /// launch.
    static let labels = LogLabels.random()

    private static let appLog = Logger(subsystem: "com.penard.potluckplayer", category: "app")
    private static let playbackLog = Logger(subsystem: "com.penard.potluckplayer", category: "playback")
    private static let syncLog = Logger(subsystem: "com.penard.potluckplayer", category: "sync")

    static func app(_ message: String) { write(message, to: appLog, "app") }
    static func playback(_ message: String) { write(message, to: playbackLog, "playback") }
    static func sync(_ message: String) { write(message, to: syncLog, "sync") }

    private static func write(_ message: String, to logger: Logger, _ category: String) {
        logger.notice("\(message, privacy: .public)")
        #if DEBUG
        // Also on standard output, for a debug build started from a terminal.
        print("[\(category)] \(message)")
        fflush(stdout)
        #endif
    }
}
