// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Merging
import SwiftUI

// Favourites' buttons and marks, shared by every platform's screens.

/// The heart on a film's or a show's page.
struct FavouriteButton: View {
    let isFavourite: Bool
    let set: (Bool) -> Void

    var body: some View {
        Button {
            set(!isFavourite)
        } label: {
            Label {
                Text(isFavourite ? "Remove from Favourites" : "Add to Favourites")
            } icon: {
                if isFavourite {
                    Image(systemName: "heart.fill").foregroundStyle(.pink)
                } else {
                    Image(systemName: "heart")
                }
            }
        }
    }
}

/// "Add to Favourites" or "Remove from Favourites", in a poster's menu.
struct FavouriteMenuItem: View {
    @Environment(AppModel.self) private var app
    private let isFavourite: (AppModel) -> Bool
    private let set: (AppModel, Bool) -> Void

    init(movie: MergedMovie) {
        isFavourite = { $0.isFavourite(movie) }
        set = { $0.setFavourite($1, for: movie) }
    }

    init(show: MergedShow) {
        isFavourite = { $0.isFavourite(show) }
        set = { $0.setFavourite($1, for: show) }
    }

    var body: some View {
        let isFavourite = isFavourite(app)
        FavouriteButton(isFavourite: isFavourite) { set(app, $0) }
    }
}

/// The small heart on the poster of a favourite.
struct FavouriteMark: View {
    var body: some View {
        Image(systemName: "heart.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .pink)
            .font(.title3)
            #if os(tvOS)
            .padding(10)
            #else
            .padding(6)
            #endif
            .accessibilityLabel("Favourite")
    }
}
