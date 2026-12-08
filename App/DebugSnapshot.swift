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
/// when not set), for screens that take a while to fill; several times joined
/// by commas give several pictures, the later ones named `-2`, `-3` and so on,
/// to catch a screen before and after a server goes offline. The picture of a
/// playing film is left out: the video is drawn outside the window's own
/// views. A sandboxed build can only write inside its own container.
@MainActor
enum DebugSnapshot {
    static func saveIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["POTLUCK_SNAPSHOT"] else { return }
        let delays = (environment["POTLUCK_SNAPSHOT_DELAY"] ?? "1.5").split(separator: ",").compactMap { Double($0) }
        Task {
            var waited = 0.0
            for (index, delay) in delays.enumerated() {
                try? await Task.sleep(for: .seconds(max(0, delay - waited)))
                waited = max(waited, delay)
                var url = URL(fileURLWithPath: path)
                if index > 0 {
                    let name = url.deletingPathExtension().lastPathComponent + "-\(index + 1)"
                    url = url.deletingLastPathComponent().appending(path: name).appendingPathExtension("png")
                }
                save(to: url)
            }
        }
    }

    private static func save(to url: URL) {
        // A sheet is a window of its own, attached to the one it covers.
        guard let main = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }),
              let window = Optional(main.attachedSheet ?? main),
              let view = window.contentView?.superview ?? window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            NSLog("DebugSnapshot: no visible window to save (windows: %d)", NSApp.windows.count)
            return
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        do {
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        } catch {
            NSLog("DebugSnapshot: could not write %@: %@", url.path, "\(error)")
        }
    }
}
#endif
