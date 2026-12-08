// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The name this device shows under on a server's list of devices.
@MainActor
enum DeviceName {
    static var current: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }
}

/// Keeps the screen on while a film plays.
@MainActor
final class ScreenAwake {
    #if os(macOS)
    private var activity: (any NSObjectProtocol)?
    #endif

    func set(_ awake: Bool) {
        #if os(macOS)
        if awake, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Playing a film"
            )
        } else if !awake, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
        #else
        UIApplication.shared.isIdleTimerDisabled = awake
        #endif
    }
}
