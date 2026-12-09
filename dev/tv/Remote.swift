// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import XCTest

/// Presses the Apple TV remote's buttons in the simulator, so the TV app's
/// screens can be walked through and pictured from a terminal. Not a test of
/// anything: it is run by `scripts/tv-remote`, which explains the steps.
final class Remote: XCTestCase {
    @MainActor
    func testPresses() throws {
        let environment = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        // Everything else named POTLUCK_ is for the app: its launch requests.
        for (name, value) in environment where name.hasPrefix("POTLUCK_") && !name.hasPrefix("POTLUCK_TV_") {
            app.launchEnvironment[name] = value
        }
        app.launchArguments = (environment["POTLUCK_TV_ARGUMENTS"] ?? "").split(separator: " ").map(String.init)
        app.launch()

        let buttons: [String: XCUIRemote.Button] = [
            "up": .up, "down": .down, "left": .left, "right": .right,
            "select": .select, "menu": .menu, "playpause": .playPause,
        ]
        for step in (environment["POTLUCK_TV_PRESSES"] ?? "").split(separator: ",").map(String.init) {
            if let button = buttons[step] {
                XCUIRemote.shared.press(button)
                Thread.sleep(forTimeInterval: 0.6)
            } else if step.hasPrefix("hold:"), let button = buttons[String(step.dropFirst(5))] {
                XCUIRemote.shared.press(button, forDuration: 1.5)
                Thread.sleep(forTimeInterval: 0.8)
            } else if step.hasPrefix("wait:"), let seconds = Double(step.dropFirst(5)) {
                Thread.sleep(forTimeInterval: seconds)
            } else if step.hasPrefix("type:") {
                app.typeText(String(step.dropFirst(5)))
            } else if step.hasPrefix("shot:"), let folder = environment["POTLUCK_TV_SHOTS"] {
                let file = URL(fileURLWithPath: folder).appendingPathComponent("\(step.dropFirst(5)).png")
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
            } else {
                XCTFail("Cannot read the step \"\(step)\"")
            }
        }
    }
}
