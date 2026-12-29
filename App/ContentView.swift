// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import SwiftUI
import WatchHistory

/// The app's one window: the library, with the player over it while
/// something plays.
struct ContentView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    /// What each tab's pages keep clear of at the bottom: the tab bar, where
    /// it is there, and the keyboard.
    @State private var pageBottoms: [AppTab: CGFloat] = [:]
    @State private var cornerHeight: CGFloat = 0
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var hasSidebar: Bool { sizeClass == .regular }
    #else
    private let hasSidebar = true
    #endif

    var body: some View {
        @Bindable var app = app
        ZStack {
            TabView(selection: $app.tab) {
                Tab("Home", systemImage: "house", value: AppTab.home) {
                    root(.home) { HomeScreen() }
                }
                Tab("Films", systemImage: "film", value: AppTab.films) {
                    root(.films) { LibraryScreen(scope: .films) }
                }
                Tab("Shows", systemImage: "tv", value: AppTab.shows) {
                    root(.shows) { LibraryScreen(scope: .shows) }
                }
                // In the sidebar only. Where there is no room for one (the
                // iPhone, a narrow iPad window) they are reached from the
                // home screen, which keeps the tab bar to four.
                if hasSidebar {
                    Tab("Genres", systemImage: "theatermasks", value: AppTab.genres) {
                        root(.genres) { GenresScreen() }
                    }
                    Tab("Collections", systemImage: "square.stack", value: AppTab.collections) {
                        root(.collections) { CollectionsScreen() }
                    }
                    Tab("Playlists", systemImage: "music.note.list", value: AppTab.playlists) {
                        root(.playlists) { PlaylistsScreen() }
                    }
                    Tab("Downloads", systemImage: "arrow.down.circle", value: AppTab.downloads) {
                        root(.downloads) { DownloadsScreen() }
                    }
                }
                Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                    root(.search) { LibraryScreen(scope: .search) }
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            // Never a tab that is not there: pages would open on it unseen.
            .onChange(of: !hasSidebar && AppTab.inSidebarOnly.contains(app.tab), initial: true) { _, isMissing in
                if isMissing { app.tab = .home }
            }
            .newPlaylistPrompt()
            .sheet(isPresented: $app.showsServers) { ServersScreen() }
            #if os(macOS)
            .sheet(isPresented: $app.showsAbout) { AboutSheet() }
            #endif

            if let playback = app.playback {
                PlayerScreen(playback: playback, pageBottom: pageBottoms[app.tab] ?? 0, cornerHeight: $cornerHeight)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: app.playback?.id)
        #if os(macOS)
        .onChange(of: app.playback != nil && !app.isPlayerMini, initial: true) { _, isCovered in
            WindowChrome.setToolbarHidden(isCovered)
        }
        #endif
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
        .task { app.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { app.becameActive() }
            #if os(iOS)
            // Only the background pauses playback, not a moment inactive
            // (Split View, Control Center), and not with Picture in Picture.
            if phase == .active { app.playback?.becameActive() }
            if phase == .background { app.playback?.enteredBackground() }
            // Downloads hand their remaining segments to the system as
            // soon as the app is no longer in front.
            app.downloads.sceneBecame(active: phase == .active)
            #endif
        }
    }

    /// Room at the end of every page, so that what the mini player covers
    /// can be scrolled out from under it.
    private var cornerRoom: CGFloat {
        app.playback != nil && app.isPlayerMini ? cornerHeight + 2 * PlayerStage.margin : 0
    }

    /// A tab's own navigation, with every page it can open.
    private func root(_ tab: AppTab, @ViewBuilder content: () -> some View) -> some View {
        @Bindable var app = app
        return NavigationStack(path: Binding { app.paths[tab] ?? [] } set: { app.paths[tab] = $0 }) {
            content()
                .safeAreaPadding(.bottom, cornerRoom)
                .navigationDestination(for: Route.self) { RouteScreen(route: $0).safeAreaPadding(.bottom, cornerRoom) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { pageBottoms[tab] = $0 }
    }
}

/// The page a route opens.
private struct RouteScreen: View {
    let route: Route

    var body: some View {
        switch route {
        case let .title(id): TitleDetailScreen(id: id)
        case let .show(id): ShowDetailScreen(id: id)
        case let .season(id, number): ShowDetailScreen(id: id, season: number)
        case let .genre(name): GenreScreen(name: name)
        case let .person(name): PersonScreen(name: name)
        case let .collection(id): CollectionScreen(id: id)
        case .genres: GenresScreen()
        case .collections: CollectionsScreen()
        case .recentlyAdded, .newEpisodes: TitleListScreen(route: route)
        case .downloads: DownloadsScreen()
        case let .downloadedFilm(id): DownloadedFilmScreen(id: id)
        case let .downloadedShow(id): DownloadedShowScreen(id: id)
        case .playlists: PlaylistsScreen()
        case let .playlist(id): PlaylistScreen(id: id)
        case let .playlistShow(playlist, show): PlaylistShowScreen(playlist: playlist, show: show)
        }
    }
}

#if os(macOS)
/// Takes the Mac window's toolbar away while the player covers the window.
/// SwiftUI's own toolbar visibility is not used: it stops applying once the
/// content sits inside another view that presents sheets.
@MainActor
private enum WindowChrome {
    static func setToolbarHidden(_ hidden: Bool) {
        for window in NSApp.windows where window.sheetParent == nil && window.toolbar != nil {
            window.toolbar?.isVisible = !hidden
            window.titleVisibility = hidden ? .hidden : .visible
        }
    }
}
#endif
