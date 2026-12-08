// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import SwiftUI

/// The app's one window: the library, with the player over it while
/// something plays.
struct ContentView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var app = app
        ZStack {
            NavigationStack(path: $app.path) {
                LibraryScreen()
                    .hidingWindowToolbar(app.playback != nil)
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case let .title(id):
                            TitleDetailScreen(id: id)
                                .hidingWindowToolbar(app.playback != nil)
                        }
                    }
            }
            .sheet(isPresented: $app.showsServers) { ServersScreen() }

            if let playback = app.playback {
                PlayerScreen(playback: playback)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: app.playback?.id)
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
        .task { app.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { app.becameActive() }
        }
    }
}

private extension View {
    /// On the Mac, takes the window's toolbar away while the player covers
    /// the window. Asked of the screen on show, which is the one the
    /// navigation stack listens to.
    func hidingWindowToolbar(_ hidden: Bool) -> some View {
        #if os(macOS)
        toolbar(hidden ? .hidden : .automatic, for: .windowToolbar)
        #else
        self
        #endif
    }
}
