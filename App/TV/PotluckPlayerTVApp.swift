// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import SwiftUI

/// The Apple TV app. It shares the models, the core and the playback of the
/// app for the Mac, iPad and iPhone; only its screens are its own, because
/// everything on a TV is reached by moving the focus with the remote.
@main
struct PotluckPlayerTVApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            TVRootView()
                .environment(app)
        }
    }
}

/// The library, with the player over it while something plays.
struct TVRootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.path) {
            TVHomeScreen()
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case let .title(id):
                        TVTitleScreen(id: id)
                    // Only downloads lead to a season, and there are none here.
                    case let .show(id), let .season(id, _):
                        TVShowScreen(id: id)
                    case let .genre(name):
                        TVGenreScreen(name: name)
                    case let .person(name):
                        TVPersonScreen(name: name)
                    case let .collection(id):
                        TVCollectionScreen(id: id)
                    case .genres:
                        TVGenresScreen()
                    case .collections:
                        TVCollectionsScreen()
                    case .recentlyAdded, .newEpisodes:
                        TVTitleListScreen(route: route)
                    case .downloads, .downloadedFilm, .downloadedShow:
                        TVUnavailableRoute()
                    case .playlists:
                        TVPlaylistsScreen()
                    case let .playlist(id):
                        TVPlaylistScreen(id: id)
                    case let .playlistShow(playlist, show):
                        TVPlaylistShowScreen(playlist: playlist, show: show)
                    }
                }
        }
        .newPlaylistPrompt()
        // A cover, so that the remote's focus is the player's alone.
        .fullScreenCover(isPresented: Binding(
            get: { app.playback != nil },
            set: { if !$0 { app.closePlayback() } }
        )) {
            if let playback = app.playback {
                TVPlayerScreen(playback: playback)
                    .id(playback.id)
                    .environment(app)
            }
        }
        .task { app.start() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                app.becameActive()
            case .background:
                // The TV button was pressed: the app is about to be stopped
                // where it stands, so save the place now.
                app.closePlayback()
            default:
                break
            }
        }
    }
}
