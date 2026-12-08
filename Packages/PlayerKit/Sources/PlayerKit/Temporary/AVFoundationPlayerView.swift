// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import AVFoundation
import SwiftUI

/// The picture of an `AVFoundationPlayer`. Temporary, like the player itself.
public struct AVFoundationPlayerView: View {
    private let player: AVFoundationPlayer

    public init(_ player: AVFoundationPlayer) {
        self.player = player
    }

    public var body: some View {
        LayerHost(player: player.player)
    }
}

#if os(macOS)
import AppKit

private final class LayerView: NSView {
    let playerLayer = AVPlayerLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        playerLayer.backgroundColor = NSColor.black.cgColor
        layer = playerLayer
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("not used") }
}

private struct LayerHost: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context _: Context) -> LayerView {
        let view = LayerView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: LayerView, context _: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}
#else
import UIKit

private final class LayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    // swiftlint:disable:next force_cast
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

private struct LayerHost: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context _: Context) -> LayerView {
        let view = LayerView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: LayerView, context _: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}
#endif
