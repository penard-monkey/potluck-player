// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if DEBUG
import PlayerKit
import SwiftUI

/// What the debug menu can open. Shared by the menu bar and the button.
@MainActor
@Observable
final class DebugState {
    static let shared = DebugState()

    var showsPlayerTest = ProcessInfo.processInfo.environment["POTLUCK_PLAY"] != nil
}

/// Wraps the app's content in debug builds: adds the debug button and the
/// screens it opens. Release builds never see any of this.
struct DebugRoot<Content: View>: View {
    @Environment(AppModel.self) private var app
    @Bindable private var state = DebugState.shared
    @ViewBuilder var content: Content

    var body: some View {
        if EngineBenchmark.isRequested {
            EngineBenchmarkScreen()
        } else {
            content
                .overlay(alignment: .bottomTrailing) {
                    // Not over a playing film: the button would sit on the
                    // end of the player's timeline. The menu bar still has
                    // the Debug menu.
                    if app.playback == nil {
                        Menu {
                            DebugMenuItems()
                        } label: {
                            Label("Debug", systemImage: "ladybug")
                                .labelStyle(.iconOnly)
                                .padding(10)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .padding(8)
                    }
                }
            #if os(macOS)
                .sheet(isPresented: $state.showsPlayerTest) { PlayerTestScreen() }
            #else
                .fullScreenCover(isPresented: $state.showsPlayerTest) { PlayerTestScreen() }
            #endif
        }
    }
}

/// The Debug menu in the menu bar (Mac, and iPad with a keyboard).
struct DebugCommands: Commands {
    var body: some Commands {
        CommandMenu("Debug") {
            DebugMenuItems()
        }
    }
}

private struct DebugMenuItems: View {
    @AppStorage(EngineSetting.key) private var engineName = EngineSetting.current.rawValue

    var body: some View {
        Picker("Playback engine", selection: $engineName) {
            ForEach(PlayerEngine.available) { Text($0.displayName).tag($0.rawValue) }
        }
        Button("Player test screen") { DebugState.shared.showsPlayerTest = true }
    }
}
#endif
