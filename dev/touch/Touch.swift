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
        func middleButton() -> (label: String, tap: () -> Void)? {
            /// Read in one go: the controls hide by themselves, also while
            /// one is being looked for.
            /// The nearest to the middle: the page behind the player may
            /// have a Play of its own near it.
            func find(in element: any XCUIElementSnapshot, middle: CGPoint) -> (any XCUIElementSnapshot)? {
                func distance(_ found: any XCUIElementSnapshot) -> CGFloat {
                    hypot(found.frame.midX - middle.x, found.frame.midY - middle.y)
                }
                if element.elementType == .button, ["Play", "Pause"].contains(element.label),
                   abs(element.frame.midY - middle.y) < 60, element.frame.height > 50 { return element }
                // As near as each other: the player's comes after the page's.
                return element.children.reversed().compactMap { find(in: $0, middle: middle) }.min { distance($0) < distance($1) }
            }
            for _ in 0 ..< 4 {
                // A tap that comes just as they hide hides them again.
                if !app.sliders.firstMatch.exists { point("0.12:0.2")?.tap() }
                guard app.sliders.firstMatch.waitForExistence(timeout: 2), let all = try? app.snapshot(),
                      let button = find(in: all, middle: CGPoint(x: all.frame.midX, y: all.frame.midY))
                else { continue }
                let at = CGVector(dx: button.frame.midX - all.frame.minX, dy: button.frame.midY - all.frame.minY)
                return (button.label, { app.coordinate(withNormalizedOffset: .zero).withOffset(at).tap() })
            }
            return nil
        }

        /// The small player in the corner, whose value is "Playing, 1:35".
        let mini = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mini player'")).firstMatch

        /// The time bar's time, in seconds, with the controls brought up;
        /// or the mini player's.
        func barTime() -> Double? {
            if mini.exists, let time = (mini.value as? String)?.components(separatedBy: ", ").last, time.contains(":") {
                return time.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
            }
            let bar = app.sliders.firstMatch
            for _ in 0 ..< 3 {
                if !bar.exists { point("0.12:0.2")?.tap() }
                guard bar.waitForExistence(timeout: 2), let all = try? bar.snapshot(), let value = all.value as? String,
                      let time = value.components(separatedBy: " of ").first
                else { continue }
                return time.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
            }
            return nil
        }
        var marked: (time: Double, at: Date)?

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
            case "slide", "slidehold":
                // slide=0.5:0.4>0.5:0.8 drags over the picture from one
                // point to the other, stops there and lets go, so that how
                // far it went decides and not its speed; slidehold keeps the
                // finger down first, for a picture (sliding.png).
                let ends = value.split(separator: ">")
                guard ends.count == 2, let from = point(ends[0]), let to = point(ends[1]) else {
                    return XCTFail("Cannot read \"\(step)\"")
                }
                if name == "slidehold", let folder = environment["POTLUCK_TOUCH_SHOTS"] {
                    nonisolated(unsafe) let screen = XCUIScreen.main
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2.2) {
                        let file = URL(fileURLWithPath: folder).appendingPathComponent("sliding.png")
                        try? screen.screenshot().pngRepresentation.write(to: file)
                    }
                }
                from.press(forDuration: 0.05, thenDragTo: to, withVelocity: 400, thenHoldForDuration: name == "slide" ? 0.4 : 3)
                Thread.sleep(forTimeInterval: 1)
            case "mini":
                // mini=playing or mini=paused: the player is the small
                // picture in the corner, clear of the tab bar and the
                // keyboard; mini=none: it is not there; mini=tap taps it.
                if value == "none" {
                    guard !mini.waitForExistence(timeout: 1) else {
                        keepPicture("failed")
                        return XCTFail("\(step): it is there")
                    }
                    continue
                }
                guard mini.waitForExistence(timeout: 5), mini.isHittable else {
                    keepPicture("failed")
                    return XCTFail("\(step): no mini player")
                }
                if value == "tap" {
                    // Between its buttons.
                    mini.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.55)).tap()
                    Thread.sleep(forTimeInterval: 0.6)
                    continue
                }
                let frame = mini.frame
                var problem = (mini.value as? String)?.lowercased().hasPrefix(value) == true ? nil : "it says \(mini.value ?? "nothing")"
                if frame.maxX > app.frame.maxX || frame.maxX < app.frame.maxX - 90 { problem = "it is at \(frame), not on the right" }
                for (what, bars) in [("tab bar", app.tabBars), ("keyboard", app.keyboards)] {
                    // An iPad's tab bar is at the top.
                    guard bars.firstMatch.exists, bars.firstMatch.frame.midY > app.frame.midY,
                          bars.firstMatch.frame.height > 0, bars.firstMatch.frame.minY < app.frame.maxY else { continue }
                    if frame.maxY > bars.firstMatch.frame.minY { problem = "it is at \(frame), over the \(what) at \(bars.firstMatch.frame)" }
                    // Nor far above the keyboard, whose suggestions may not
                    // be in its frame.
                    if what == "keyboard", bars.firstMatch.frame.minY - frame.maxY > 90 {
                        problem = "it is at \(frame), far above the \(what) at \(bars.firstMatch.frame)"
                    }
                }
                print("Mini player: \(frame), \(mini.value ?? "")")
                if let problem {
                    keepPicture("failed")
                    return XCTFail("\(step): \(problem)")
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
                // One named just that comes before "Playlists".
                let exact = app.buttons[String(value)].firstMatch
                let button = exact.waitForExistence(timeout: 1)
                    ? exact : app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", String(value))).firstMatch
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
            case "ontv":
                // ontv=Tears of Steel fails unless the player says that it
                // plays on an AirPlay device, and that title.
                let named = NSPredicate(format: "label BEGINSWITH[c] 'Playing on ' AND label CONTAINS[c] %@", String(value))
                guard app.descendants(matching: .any).matching(named).firstMatch.waitForExistence(timeout: 8) else {
                    keepPicture("failed")
                    return XCTFail("\(step): it is not there")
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
                // Whether the time bar's time goes on, over three seconds,
                // or the mini player's.
                if mini.exists {
                    let before = barTime()
                    Thread.sleep(forTimeInterval: 3)
                    let after = barTime()
                    print("Mini player: \(before ?? -1), then \(after ?? -1)")
                    guard before != nil, after != nil, (before != after) == (name == "moving") else {
                        keepPicture("failed")
                        return XCTFail("\(step): the mini player goes from \(before ?? -1) to \(after ?? -1)")
                    }
                    continue
                }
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
            case "awake", "asleep":
                // Whether the system may put the screen to sleep: its own
                // idle-timer switch, which a debug build writes to the file
                // POTLUCK_SCREEN_STATE names, twice a second.
                guard let path = environment["POTLUCK_SCREEN_STATE"] else { return XCTFail("\(step): no POTLUCK_SCREEN_STATE") }
                Thread.sleep(forTimeInterval: 1.2)
                let state = (try? String(contentsOfFile: path, encoding: .utf8)) ?? "unknown"
                print("Screen: \(state)")
                guard state == (name == "awake" ? "kept awake" : "may sleep") else {
                    keepPicture("failed")
                    return XCTFail("\(step): the screen: \(state)")
                }
            case "picture":
                // picture=16:9 fails unless the film's picture, of that
                // shape, is as large as the window allows and in its middle:
                // measured on the screen itself. For a film that is bright
                // to its edges (Potluck Test Pattern, Big Buck Bunny by day).
                // picture=16:9@320 looks at the first 320 points only, the
                // app's part beside another (POTLUCK_WINDOW).
                let parts = value.split(separator: "@")
                let sides = parts[0].split(separator: ":").compactMap { Double($0) }
                guard sides.count == 2 else { return XCTFail("Cannot read \"\(step)\"") }
                let shape = sides[0] / sides[1]
                // A dark moment of the film measures small, so it looks a
                // few times; a picture in the wrong place stays there.
                var problem: String?
                for look in 0 ..< 4 {
                    if look > 0 { Thread.sleep(forTimeInterval: 1.5) }
                    let screen = XCUIScreen.main.screenshot().image
                    let part = parts.count > 1 ? Double(parts[1]) ?? screen.size.width : screen.size.width
                    let size = CGSize(width: part, height: screen.size.height)
                    let width = min(size.width, size.height * shape)
                    let wanted = CGRect(
                        x: (size.width - width) / 2, y: (size.height - width / shape) / 2,
                        width: width, height: width / shape
                    )
                    guard let found = Self.litArea(of: screen, width: part) else {
                        problem = "no picture on the screen"
                        continue
                    }
                    print("Picture: \(found) of \(size), wanted \(wanted)")
                    let off = max(
                        abs(found.minX - wanted.minX), abs(found.maxX - wanted.maxX),
                        abs(found.minY - wanted.minY), abs(found.maxY - wanted.maxY)
                    )
                    problem = off <= max(size.width, size.height) * 0.015
                        ? nil : "the picture is at \(found), not \(wanted)"
                    if problem == nil { break }
                }
                if let problem {
                    keepPicture("failed")
                    return XCTFail("\(step): \(problem)")
                }
            case "enter":
                // enter=Name taps the field of that name once, as a person
                // going from one field to the next does, and types nothing.
                let named = NSPredicate(format: "label BEGINSWITH[c] %@ OR placeholderValue BEGINSWITH[c] %@ OR value == %@", String(value), String(value), String(value))
                let fields = [app.textFields, app.secureTextFields].map { $0.matching(named).firstMatch }
                guard let field = fields.first(where: { $0.waitForExistence(timeout: 3) }) else {
                    keepPicture("failed")
                    return XCTFail("No field \"\(value)\"")
                }
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                Thread.sleep(forTimeInterval: 0.8)
            case "focused":
                // focused=Name fails unless the keyboard types into the
                // field of that name.
                let named = NSPredicate(
                    format: "(label BEGINSWITH[c] %@ OR placeholderValue BEGINSWITH[c] %@ OR value == %@) AND hasKeyboardFocus == true",
                    String(value), String(value), String(value)
                )
                guard app.descendants(matching: .any).matching(named).firstMatch.waitForExistence(timeout: 2) else {
                    keepPicture("failed")
                    return XCTFail("\(step): it is not the field in use")
                }
            case "hidden":
                // The player's controls are gone, as while watching.
                for _ in 0 ..< 10 where app.sliders.firstMatch.exists { Thread.sleep(forTimeInterval: 1) }
                guard !app.sliders.firstMatch.exists else { return XCTFail("The controls stay up") }
            case "front":
                // front=Resume from fails unless something of that name can
                // be touched: the player covers its page, which stays in the
                // accessibility tree behind it, where expect finds it.
                let named = NSPredicate(format: "label BEGINSWITH[c] %@", String(value))
                Thread.sleep(forTimeInterval: 1)
                guard app.buttons.matching(named).allElementsBoundByIndex.contains(where: \.isHittable) else {
                    keepPicture("failed")
                    return XCTFail("\(step): it is not in front")
                }
            case "mark":
                // Remembers the film's time, for moved.
                guard let time = barTime() else { return XCTFail("mark: no time bar") }
                marked = (time, Date())
            case "moved":
                // moved=30 fails unless the film went 30 seconds on (or
                // moved=-10, back) since mark, besides what played meanwhile.
                guard let marked, let wanted = Double(value), let time = barTime() else { return XCTFail("\(step): no time") }
                let passed = Date().timeIntervalSince(marked.at), went = time - marked.time
                print("Moved: \(went) s in \(passed) s")
                guard went >= wanted - 1.5, went <= wanted + passed + 1.5 else {
                    keepPicture("failed")
                    return XCTFail("\(step): it went \(went) s, in \(passed) s")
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
                func inSight() -> XCUIElement? {
                    (app.buttons.matching(named).allElementsBoundByIndex + all.allElementsBoundByIndex)
                        .first(where: \.isHittable)
                }
                var inFront = inSight()
                // Below the edge of the screen, as a grid's last row may be.
                for _ in 0 ..< 4 where inFront == nil && all.firstMatch.exists && all.firstMatch.frame.midY > app.frame.maxY - 40 {
                    app.swipeUp()
                    Thread.sleep(forTimeInterval: 0.6)
                    inFront = inSight()
                }
                let found = inFront ?? all.firstMatch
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
                let command = value.hasPrefix("command-")
                guard let key = keys[command ? value.dropFirst(8) : value] else { return XCTFail("Cannot read \"\(step)\"") }
                app.typeKey(key, modifierFlags: command ? .command : [])
                Thread.sleep(forTimeInterval: 0.6)
            case "rotate":
                XCUIDevice.shared.orientation = switch value {
                case "landscape": .landscapeLeft
                case "landscape-right": .landscapeRight
                default: .portrait
                }
                Thread.sleep(forTimeInterval: 1.5)
            case "swipe":
                if value == "down" { app.swipeDown() } else { app.swipeUp() }
                Thread.sleep(forTimeInterval: 0.6)
            case "row":
                // row=Big Buck>left swipes that row of a list, as to take it
                // out; row=Sintel>Big Buck drags it by its handle, the list
                // being edited, to where the other row is.
                let ends = value.components(separatedBy: ">")
                func cell(_ name: String) -> XCUIElement {
                    app.cells.containing(NSPredicate(format: "label BEGINSWITH[c] %@", name)).firstMatch
                }
                guard ends.count == 2, cell(ends[0]).waitForExistence(timeout: 5) else { return XCTFail("No row for \"\(step)\"") }
                if ends[1] == "left" {
                    cell(ends[0]).swipeLeft()
                } else {
                    let handle = cell(ends[0]).coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -30, dy: 0))
                    let to = cell(ends[1]).coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -30, dy: 0))
                    handle.press(forDuration: 0.6, thenDragTo: to, withVelocity: 200, thenHoldForDuration: 0.5)
                }
                Thread.sleep(forTimeInterval: 1)
            case "order":
                // order=Big Buck>Sintel fails unless the first is above the
                // second on the page.
                let ends = value.components(separatedBy: ">")
                func top(_ name: String) -> CGFloat? {
                    let named = NSPredicate(format: "label BEGINSWITH[c] %@", name)
                    let found = app.staticTexts.matching(named).firstMatch
                    return found.waitForExistence(timeout: 5) ? found.frame.minY : nil
                }
                guard ends.count == 2, let first = top(ends[0]), let second = top(ends[1]), first < second else {
                    keepPicture("failed")
                    return XCTFail("\(step): they are not in that order")
                }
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

    /// The part of the screen something bright fills: from the first to the
    /// last column, and row, that is lit for a third of the picture's span.
    @MainActor
    private static func litArea(of image: UIImage, width part: Double) -> CGRect? {
        let width = 400, height = Int(400 * image.size.height / image.size.width)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // Drawn again so that a turned screen's picture is upright.
        let upright = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        guard let drawn = upright.cgImage, let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.draw(drawn, in: CGRect(x: 0, y: 0, width: width, height: height))
        let seen = min(width, Int(400 * part / image.size.width))
        /// By its strongest colour, so that a pure blue counts.
        func isLit(_ x: Int, _ y: Int) -> Bool { pixels[(y * width + x) * 4 ..< (y * width + x) * 4 + 3].max()! > 40 }
        let columns = (0 ..< seen).map { x in (0 ..< height).count { isLit(x, $0) } }
        let rows = (0 ..< height).map { y in (0 ..< seen).count { isLit($0, y) } }
        // Out from the middle, so that the time bar under it is left out.
        func span(_ counts: [Int]) -> ClosedRange<Int>? {
            guard let most = counts.max(), most > 10, counts[counts.count / 2] * 3 > most else { return nil }
            var first = counts.count / 2, last = first
            while first > 0, counts[first - 1] * 3 > most { first -= 1 }
            while last < counts.count - 1, counts[last + 1] * 3 > most { last += 1 }
            return first ... last
        }
        guard let across = span(columns), let down = span(rows) else { return nil }
        let (left, right, top, bottom) = (across.lowerBound, across.upperBound, down.lowerBound, down.upperBound)
        let scale = image.size.width / Double(width)
        return CGRect(
            x: Double(left) * scale, y: Double(top) * scale,
            width: Double(right - left + 1) * scale, height: Double(bottom - top + 1) * scale
        )
    }
}
