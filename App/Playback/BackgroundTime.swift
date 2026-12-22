// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if os(iOS)
import UIKit

/// Keeps the app running over the silence between two entries of a list.
/// In the background the app only runs because it plays sound: between the
/// end of one entry and the first sound of the next (a server asked for a
/// stream, which it may have to start converting) the system could suspend
/// it, and the next would never start. So it asks for time to finish
/// something, and gives it back once the next entry plays.
@MainActor
final class BackgroundTime {
    static let shared = BackgroundTime()

    private var task = UIBackgroundTaskIdentifier.invalid

    /// Asks for the time, unless it is already held.
    func begin() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "Next entry") { [weak self] in
            // On the main thread. Held any longer, the system ends the app.
            MainActor.assumeIsolated {
                Log.playback("Out of time in the background before the next entry played")
                self?.end()
            }
        }
    }

    func end() {
        guard task != .invalid else { return }
        let ending = task
        task = .invalid
        UIApplication.shared.endBackgroundTask(ending)
    }
}
#endif
