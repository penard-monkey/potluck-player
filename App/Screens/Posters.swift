// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import HealthChecks
import Merging
import Remotes
import SwiftUI

// Posters and what goes with them, shared by every platform's screens.

/// A poster, from whichever server holding the title can give one.
struct PosterImage: View {
    @Environment(AppModel.self) private var app
    let title: String
    var systemImage = "film"
    /// Width over height: a poster's, unless it is an episode's picture.
    var aspectRatio: CGFloat = 2 / 3
    let sources: [PosterLoader.Source]
    @State private var image: PlatformImage?

    var body: some View {
        Color.gray.opacity(0.18)
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: systemImage)
                            .font(.title)
                        if aspectRatio < 1 {
                            Text(title)
                                .font(.caption)
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .padding(8)
                }
            }
            .clipped()
            // Tried again when a server comes back, for a poster not yet saved.
            .task(id: sources) {
                if let loaded = await app.posters.poster(from: sources) { image = loaded }
            }
    }
}

extension AppModel {
    func posterSources(for entry: LibraryEntry) -> [PosterLoader.Source] {
        entry.copies.compactMap { status in
            guard let remote = remote(status.copy.remoteID),
                  let url = status.copy.posterURL(on: remote, at: address(of: remote.id), maxHeight: 540)
            else { return nil }
            return PosterLoader.Source(url: url, isOnline: status.health.isOnline)
        }
    }

    func posterSources(for entry: ShowEntry) -> [PosterLoader.Source] {
        entry.show.copies.compactMap { copy in
            guard let remote = remote(copy.remoteID), let url = copy.posterURL(on: remote, at: address(of: remote.id), maxHeight: 540)
            else { return nil }
            return PosterLoader.Source(url: url, isOnline: health(of: copy.remoteID).isOnline)
        }
    }

    /// An episode's still picture, from any server holding the episode.
    func imageSources(for entry: EpisodeEntry) -> [PosterLoader.Source] {
        entry.copies.compactMap { status in
            guard let remote = remote(status.copy.remoteID),
                  let url = status.copy.imageURL(on: remote, at: address(of: remote.id), maxHeight: 240)
            else { return nil }
            return PosterLoader.Source(url: url, isOnline: status.health.isOnline)
        }
    }
}

extension ShowEntry {
    /// `3 seasons`, or how many episodes can be played when not all can.
    var availabilitySummary: String {
        let playable = playableCount
        if playable < episodeCount { return "\(playable) of \(episodeCount) episodes available" }
        let count = seasons.count(where: { !$0.isSpecials })
        if count > 1 { return "\(count) seasons" }
        return episodeCount == 1 ? "1 episode" : "\(episodeCount) episodes"
    }
}

/// A person's picture, round, or their initials when no server has one.
struct PersonPicture: View {
    @Environment(AppModel.self) private var app
    let name: String
    let sources: [PosterLoader.Source]
    @State private var image: PlatformImage?

    var body: some View {
        Circle()
            .fill(.gray.opacity(0.2))
            .overlay {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Text(initials)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(Circle())
            .task(id: sources) {
                if let loaded = await app.posters.poster(from: sources) { image = loaded }
            }
            .accessibilityHidden(true)
    }

    private var initials: String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }
}
