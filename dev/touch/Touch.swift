// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import XCTest

/// Touches the iPad or iPhone app in the simulator, so gestures that launch
/// requests cannot make (a drag on the player's time bar) can be tried and
/// pictured from a terminal. Not a test of anything: it is run by
/// `scripts/touch`, which explains the steps.
final class Touch: XCTestCase {
    @MainActor
    func testTouches() throws {
        let environment = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        // Everything else named POTLUCK_ is for the app: its launch requests.
        for (name, value) in environment where name.hasPrefix("POTLUCK_") && !name.hasPrefix("POTLUCK_TOUCH_") {
            app.launchEnvironment[name] = value
        }
        app.launchArguments = (environment["POTLUCK_TOUCH_ARGUMENTS"] ?? "").split(separator: " ").map(String.init)
        app.launch()

        let window = app.windows.firstMatch
        func point(_ text: Substring) -> XCUICoordinate? {
            let parts = text.split(separator: ":").compactMap { Double($0) }
            guard parts.count == 2 else { return nil }
            return window.coordinate(withNormalizedOffset: CGVector(dx: parts[0], dy: parts[1]))
        }
        /// A point on the time bar, at a fraction of its length, or a point
        /// in the window (x:y) when the bar is not found by accessibility.
        func onBar(_ fraction: Substring) -> XCUICoordinate? {
            if fraction.contains(":") { return point(fraction) }
            let bar = app.sliders.firstMatch
            guard bar.waitForExistence(timeout: 5) else { return nil }
            // "thumb": where the bar's thumb is now, read from its value
            // ("1:35 of 9:56").
            if fraction == "thumb" {
                func seconds(_ time: Substring) -> Double {
                    time.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
                }
                let times = ((bar.value as? String) ?? "").components(separatedBy: " of ")
                guard times.count == 2 else { return nil }
                let length = seconds(Substring(times[1]))
                let at = length > 0 ? seconds(Substring(times[0])) / length : 0
                return bar.coordinate(withNormalizedOffset: CGVector(dx: at, dy: 0.5))
            }
            guard let fraction = Double(fraction) else { return nil }
            return bar.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
        }

        for step in (environment["POTLUCK_TOUCH_STEPS"] ?? "").split(separator: ",") {
            let (name, value) = step.firstIndex(of: "=").map { (step[..<$0], step[step.index(after: $0)...]) } ?? (step, "")
            switch name {
            case "tap":
                guard let at = point(value) else { return XCTFail("Cannot read \"\(step)\"") }
                at.tap()
                Thread.sleep(forTimeInterval: 0.6)
            case "scrub", "hold":
                // scrub=0.2>0.7 drags the time bar from 20% to 70% (or from
                // "thumb", where it is) and lets
                // go; hold=0.2>0.7 drags and keeps the finger down while the
                // next steps run (a picture of the drag), up to 4 seconds.
                let ends = value.split(separator: ">")
                guard ends.count == 2, let from = onBar(ends[0]), let to = onBar(ends[1]) else {
                    return XCTFail("Cannot read \"\(step)\"")
                }
                if name == "scrub" {
                    from.press(forDuration: 0.2, thenDragTo: to, withVelocity: 300, thenHoldForDuration: 0.2)
                    Thread.sleep(forTimeInterval: 0.6)
                } else {
                    let folder = environment["POTLUCK_TOUCH_SHOTS"]
                    let screen = XCUIScreen.main
                    nonisolated(unsafe) let unsafeScreen = screen
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2.2) {
                        guard let folder else { return }
                        let file = URL(fileURLWithPath: folder).appendingPathComponent("dragging.png")
                        try? unsafeScreen.screenshot().pngRepresentation.write(to: file)
                    }
                    from.press(forDuration: 0.2, thenDragTo: to, withVelocity: 300, thenHoldForDuration: 3)
                    Thread.sleep(forTimeInterval: 0.6)
                }
            case "button":
                // button=Picture in Picture taps the button of that name.
                let button = app.buttons[String(value)].firstMatch
                guard button.waitForExistence(timeout: 5) else { return XCTFail("No button \"\(value)\"") }
                button.tap()
                Thread.sleep(forTimeInterval: 0.6)
            case "press":
                // press=Play holds the first button whose name starts so
                // ("Play", "Resume from 11:05"), as a long press does: its
                // context menu opens.
                let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", String(value))).firstMatch
                guard button.waitForExistence(timeout: 5) else { return XCTFail("No button \"\(value)\"") }
                button.press(forDuration: 1.2)
                Thread.sleep(forTimeInterval: 1)
            case "relaunch":
                // The app quits for good and starts again, with the same
                // launch requests.
                app.terminate()
                app.launch()
                Thread.sleep(forTimeInterval: 1)
            case "home":
                // The home gesture: the app goes to the background.
                XCUIDevice.shared.press(.home)
                Thread.sleep(forTimeInterval: 1)
            case "activate":
                // Back to the app, as tapping its icon does.
                app.activate()
                Thread.sleep(forTimeInterval: 1)
            case "wait":
                Thread.sleep(forTimeInterval: Double(value) ?? 1)
            case "shot":
                guard let folder = environment["POTLUCK_TOUCH_SHOTS"] else { continue }
                let file = URL(fileURLWithPath: folder).appendingPathComponent("\(value).png")
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
            case "tree":
                // What accessibility sees, in <folder>/tree.txt.
                guard let folder = environment["POTLUCK_TOUCH_SHOTS"] else { continue }
                try app.debugDescription.write(
                    to: URL(fileURLWithPath: folder).appendingPathComponent("tree.txt"), atomically: true, encoding: .utf8
                )
            case "value":
                // The time bar's value, in the test's log.
                print("Time bar: \(app.sliders.firstMatch.value ?? "none")")
            default:
                XCTFail("Cannot read the step \"\(step)\"")
            }
        }
    }
}
