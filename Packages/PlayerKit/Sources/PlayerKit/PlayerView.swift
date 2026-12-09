// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import SwiftUI

#if os(macOS)
import AppKit

package typealias PlatformView = NSView
#else
import UIKit

package typealias PlatformView = UIView
#endif

/// A player that has a picture to show. Each engine brings its own view;
/// `PlayerView` puts it on screen without the app knowing which engine it is.
/// For the package's own modules only (`PlayerKitVLC` is one).
@MainActor
package protocol VideoSurfaceProviding: AnyObject {
    var surface: PlatformView { get }
}

/// The picture of whatever `player` is playing. Black when the player has no
/// picture of its own.
public struct PlayerView: View {
    private let player: any Player

    public init(_ player: any Player) {
        self.player = player
    }

    public var body: some View {
        if let provider = player as? any VideoSurfaceProviding {
            SurfaceHost(surface: provider.surface)
                // A different player means a different view underneath.
                .id(ObjectIdentifier(player))
        } else {
            Color.black
        }
    }
}

/// Holds an engine's view inside an ordinary container, so the engine's view
/// is never one that SwiftUI created or resizes in ways the engine dislikes.
private final class SurfaceContainer: PlatformView {
    func hold(_ surface: PlatformView) {
        guard surface.superview !== self else { return }
        subviews.forEach { $0.removeFromSuperview() }
        surface.frame = bounds
        #if os(macOS)
        surface.autoresizingMask = [.width, .height]
        #else
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #endif
        addSubview(surface)
    }
}

#if os(macOS)
private struct SurfaceHost: NSViewRepresentable {
    let surface: PlatformView

    func makeNSView(context _: Context) -> SurfaceContainer {
        let container = SurfaceContainer()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.hold(surface)
        return container
    }

    func updateNSView(_ container: SurfaceContainer, context _: Context) {
        container.hold(surface)
    }
}
#else
private struct SurfaceHost: UIViewRepresentable {
    let surface: PlatformView

    func makeUIView(context _: Context) -> SurfaceContainer {
        let container = SurfaceContainer()
        container.backgroundColor = .black
        container.hold(surface)
        return container
    }

    func updateUIView(_ container: SurfaceContainer, context _: Context) {
        container.hold(surface)
    }
}
#endif
