// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import SwiftUI

@main
struct PotluckPlayerApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            DebugRoot { ContentView() }
                #if os(macOS)
                .task { DebugSnapshot.saveIfRequested() }
                #endif
            #else
            ContentView()
            #endif
        }
        #if DEBUG
        .commands { DebugCommands() }
        #endif
    }
}
