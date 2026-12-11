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

    /// `POTLUCK_DEBUG_BUTTON=hidden` leaves the button out, for pictures of
    /// the app (`scripts/app-store-screenshots`). The menu bar's Debug menu
    /// stays.
    let showsButton = ProcessInfo.processInfo.environment["POTLUCK_DEBUG_BUTTON"] != "hidden"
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
            #if os(iOS)
                // Halfway down the trailing edge: a corner would sit on the
                // tab bar (iPhone, narrow iPad) or on a sidebar item. The Mac
                // has no button; its menu bar has the Debug menu.
                .overlay(alignment: .trailing) {
                    // Not over a playing film: the button would sit on the
                    // player's controls.
                    if app.playback == nil, state.showsButton {
                        Menu {
                            DebugMenuItems()
                        } label: {
                            Label("Debug", systemImage: "ladybug")
                                .labelStyle(.iconOnly)
                                .padding(10)
                                .background(.regularMaterial, in: Circle())
                        }
                        .fixedSize()
                        .padding(.trailing, 4)
                    }
                }
            #endif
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
            ForEach(Engine.available) { Text($0.displayName).tag($0.rawValue) }
        }
        Button("Player test screen") { DebugState.shared.showsPlayerTest = true }
    }
}
#endif
