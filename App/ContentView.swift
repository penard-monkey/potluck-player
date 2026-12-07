// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import SwiftUI

/// Placeholder screen. The merged grid replaces it.
struct ContentView: View {
    var body: some View {
        ContentUnavailableView(
            "Potluck Player",
            systemImage: "film.stack",
            description: Text("Everyone brings their own films. Nothing to show yet.")
        )
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 320)
        #endif
    }
}

#Preview {
    ContentView()
}
