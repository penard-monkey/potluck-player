// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import SwiftUI

@main
struct PotluckPlayerApp: App {
    @State private var app = AppModel()
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #endif

    init() { Feedback.start() }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            DebugRoot { ContentView() }
                .environment(app)
                #if os(macOS)
                .task { DebugSnapshot.saveIfRequested() }
                #endif
            #else
            ContentView()
                .environment(app)
            #endif
        }
        #if os(macOS)
        .defaultSize(width: 1100, height: 760)
        #endif
        #if os(macOS)
        .commands {
            // The Mac's own About window has no room for the licences.
            CommandGroup(replacing: .appInfo) {
                Button("About Potluck Player") { app.showAbout() }
                Link("Privacy Policy", destination: PrivacyPolicy.url)
            }
        }
        #endif
        #if DEBUG
        .commands { DebugCommands() }
        #endif
    }
}

#if os(iOS)
/// Hands the system's call for finished background downloads to the
/// downloader.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == DownloadsModel.sessionIdentifier else {
            completionHandler()
            return
        }
        nonisolated(unsafe) let handler = completionHandler
        DownloadsModel.handleBackgroundEvents { handler() }
    }
}
#endif
