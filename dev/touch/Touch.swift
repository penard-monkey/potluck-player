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
        XCUIDevice.shared.orientation = .portrait
        app.launch()

        // Not its first window, which can be an empty one.
        let window: XCUIElement = app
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

        func keepPicture(_ name: String) {
            guard let folder = environment["POTLUCK_TOUCH_SHOTS"] else { return }
            let file = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
        }

        /// The player's own Play or Pause button, in the middle of the
        /// window: the page behind the player may have a Play button too.
        func middleButton() -> XCUIElement? {
            let named = NSPredicate(format: "label == 'Play' OR label == 'Pause'")
            // The controls hide by themselves: a tap that comes just then
            // hides them again.
            for _ in 0 ..< 4 {
                if !app.sliders.firstMatch.exists { point("0.12:0.2")?.tap() }
                guard app.sliders.firstMatch.waitForExistence(timeout: 2) else { continue }
                let middle = app.frame.midY
                if let button = app.buttons.matching(named).allElementsBoundByIndex.first(where: {
                    $0.exists && abs($0.frame.midY - middle) < 60 && $0.frame.height > 50
                }) { return button }
            }
            return nil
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
            case "expect", "gone":
                // expect=Play fails unless a button, text or field of that
                // name (or whose name starts so) shows; gone=Play fails if
                // one does.
                let named = NSPredicate(format: "label BEGINSWITH[c] %@ OR value BEGINSWITH[c] %@", String(value), String(value))
                let found = app.descendants(matching: .any).matching(named).firstMatch
                let isThere = found.waitForExistence(timeout: name == "expect" ? 8 : 1)
                guard isThere == (name == "expect") else {
                    keepPicture("failed")
                    return XCTFail("\(step): \(isThere ? "it is there" : "it is not there")")
                }
            case "player":
                // player=paused or player=playing: what the player's own
                // button says; player=press presses it.
                guard let button = middleButton() else {
                    keepPicture("failed")
                    return XCTFail("\(step): the player shows no Play or Pause")
                }
                if value == "press" {
                    button.tap()
                    Thread.sleep(forTimeInterval: 0.6)
                } else if button.label != (value == "paused" ? "Play" : "Pause") {
                    keepPicture("failed")
                    return XCTFail("\(step): the button says \(button.label)")
                }
            case "moving", "still":
                // Whether the time bar's time goes on, over three seconds.
                let bar = app.sliders.firstMatch
                if !bar.exists { point("0.12:0.2")?.tap() }
                guard bar.waitForExistence(timeout: 5) else { return XCTFail("\(step): no time bar") }
                let before = bar.value as? String
                Thread.sleep(forTimeInterval: 3)
                // Gone meanwhile: the controls hide only while it plays.
                let moves = !bar.exists || bar.value as? String != before
                print("Time bar: \(before ?? "none"), then \(bar.exists ? bar.value ?? "none" : "hidden")")
                guard moves == (name == "moving") else {
                    keepPicture("failed")
                    return XCTFail("\(step): the time bar \(moves ? "moves" : "stands still")")
                }
            case "maybe":
                // For what an earlier run may have left behind.
                let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", String(value))).firstMatch
                if button.waitForExistence(timeout: 3) { button.tap() }
            case "text":
                // text=Big Buck Bunny taps the first thing of that name.
                let named = NSPredicate(format: "label BEGINSWITH[c] %@", String(value))
                let all = app.descendants(matching: .any).matching(named)
                guard all.firstMatch.waitForExistence(timeout: 8) else {
                    keepPicture("failed")
                    return XCTFail("Nothing named \"\(value)\"")
                }
                // The one in front, when a page behind has one too: buttons
                // before the texts and groups that hold them.
                let buttons = app.buttons.matching(named).allElementsBoundByIndex
                let found = (buttons + all.allElementsBoundByIndex).first(where: \.isHittable) ?? all.firstMatch
                if found.isHittable { found.tap() } else {
                    found.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
                Thread.sleep(forTimeInterval: 0.8)
            case "field":
                // field=Host>127.0.0.1 types into the field of that name.
                let parts = value.split(separator: ">", maxSplits: 1).map(String.init)
                let named = NSPredicate(
                    format: "label BEGINSWITH[c] %@ OR placeholderValue BEGINSWITH[c] %@ OR value == %@", parts[0], parts[0], parts[0]
                )
                let types: [XCUIElementQuery] = [app.searchFields, app.textFields, app.secureTextFields]
                guard parts.count == 2, app.wait(for: .runningForeground, timeout: 5),
                      let field = types.map({ $0.matching(named).firstMatch }).first(where: { $0.waitForExistence(timeout: 3) })
                else {
                    keepPicture("failed")
                    return XCTFail("No field for \"\(step)\"")
                }
                field.tap()
                // Named by what it holds: typed over.
                if field.value as? String == parts[0] {
                    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: parts[0].count))
                }
                field.typeText(parts[1])
                Thread.sleep(forTimeInterval: 0.6)
            case "key":
                // key=space presses a key of a hardware keyboard.
                let keys: [Substring: XCUIKeyboardKey] = [
                    "space": .space, "left": .leftArrow, "right": .rightArrow, "escape": .escape, "return": .return,
                ]
                guard let key = keys[value] else { return XCTFail("Cannot read \"\(step)\"") }
                app.typeKey(key, modifierFlags: [])
                Thread.sleep(forTimeInterval: 0.6)
            case "rotate":
                XCUIDevice.shared.orientation = value == "landscape" ? .landscapeLeft : .portrait
                Thread.sleep(forTimeInterval: 1.5)
            case "swipe":
                if value == "down" { app.swipeDown() } else { app.swipeUp() }
                Thread.sleep(forTimeInterval: 0.6)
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
