// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if DEBUG && os(macOS)
import AppKit

/// Lets a debug build on the Mac save a picture of its own window, for review
/// where the terminal has no screen-recording permission.
///
/// Launch with the environment variable `POTLUCK_SNAPSHOT` set to a PNG path.
/// The app writes its first window there a moment after launch, then carries
/// on as normal. `POTLUCK_SNAPSHOT_DELAY` gives the seconds to wait first (1.5
/// when not set), for screens that take a while to fill. The picture of a
/// playing film is left out: the video is drawn outside the window's own
/// views. A sandboxed build can only write inside its own container.
@MainActor
enum DebugSnapshot {
    static func saveIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["POTLUCK_SNAPSHOT"] else { return }
        let delay = ProcessInfo.processInfo.environment["POTLUCK_SNAPSHOT_DELAY"].flatMap(Double.init) ?? 1.5
        Task {
            try? await Task.sleep(for: .seconds(delay))
            guard let window = NSApp.windows.first(where: \.isVisible),
                  let view = window.contentView?.superview ?? window.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else {
                NSLog("DebugSnapshot: no visible window to save (windows: %d)", NSApp.windows.count)
                return
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            do {
                try bitmap.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: path))
            } catch {
                NSLog("DebugSnapshot: could not write %@: %@", path, "\(error)")
            }
        }
    }
}
#endif
