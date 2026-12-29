// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Downloads
import Merging
import Remotes
import SwiftUI
import WatchHistory

/// One title in a list that is played from the page it is on: an episode of
/// a season, a film of a collection. Pressing it plays it; the circle at
/// its end marks it watched. One that cannot be played is greyed out with
/// the reason. Its menu is the caller's.
struct PlayRow<Picture: View>: View {
    let heading: String
    /// Under the heading: its length, where it was stopped, its servers.
    let facts: String
    let overview: String?
    /// Why it cannot be played now; nil when it can.
    let reason: String?
    let isNext: Bool
    let isPlayed: Bool
    /// How far through it is, when it was stopped partway.
    let progress: Double?
    /// Its downloaded versions, and those on their way: the best first.
    let downloads: [Download]
    let pictureWidth: CGFloat
    /// In a playlist: also buttons that play it on from here, in its order
    /// (`play`) and shuffled.
    var shuffleFromHere: (() -> Void)?
    let play: () -> Void
    let setPlayed: (Bool) -> Void
    @ViewBuilder let picture: Picture

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Three buttons beside a narrow row would leave its name no room.
        let isStacked = shuffleFromHere != nil && (pictureWidth < 100 || typeSize.isAccessibilitySize)
        let layout = isStacked
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 0)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            Button(action: play) {
                HStack(alignment: .top, spacing: 12) {
                    framedPicture
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(heading)
                                .font(.body.weight(.medium))
                                .foregroundStyle(reason == nil ? .primary : .secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if isNext, reason == nil {
                                Text("Next")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.tint.opacity(0.2), in: Capsule())
                            }
                        }
                        HStack(spacing: 6) {
                            Text(facts)
                                .multilineTextAlignment(.leading)
                            if let text = DownloadState.text(ofVersions: downloads) {
                                Label(text, systemImage: downloads.contains(where: \.isDone) ? "arrow.down.circle.fill" : "arrow.down.circle")
                                    .labelStyle(.titleAndIcon)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let reason {
                            Label(reason, systemImage: "wifi.slash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let overview, !overview.isEmpty {
                            Text(overview)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(reason != nil)

            HStack(spacing: 4) {
                if let shuffleFromHere {
                    FromHereButtons(title: heading, isPlayable: reason == nil, play: play, shuffle: shuffleFromHere)
                }
                Button {
                    setPlayed(!isPlayed)
                } label: {
                    Image(systemName: isPlayed ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isPlayed ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isPlayed ? "Mark as Unwatched" : "Mark as Watched")
                .accessibilityLabel(isPlayed ? "Watched. Mark as unwatched" : "Mark as watched")
            }
        }
        .padding(.vertical, 10)
    }

    private var framedPicture: some View {
        picture
            .frame(width: pictureWidth)
            .saturation(reason == nil ? 1 : 0)
            .opacity(reason == nil ? 1 : 0.45)
            .overlay(alignment: .bottom) {
                if let progress {
                    ProgressView(value: progress)
                        .tint(.white)
                        .padding(6)
                        .background(.black.opacity(0.45))
                }
            }
            .overlay {
                if reason == nil {
                    Image(systemName: "play.circle.fill")
                        .font(.title)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.35))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// At the end of a playlist's row: play the playlist from there on, in its
/// order, or shuffled after it. Greyed when nothing of the row can be played
/// now.
struct FromHereButtons: View {
    let title: String
    let isPlayable: Bool
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            button("Play from Here", spoken: "Play from here", systemImage: "play.circle", action: play)
            button("Shuffle from Here", spoken: "Shuffle from here", systemImage: "shuffle.circle", action: shuffle)
        }
    }

    private func button(_ name: String, spoken: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(isPlayable ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        // Its own target beside the row's in a list.
        .buttonStyle(.borderless)
        .disabled(!isPlayable)
        .help(name)
        .accessibilityLabel("\(spoken): \(title)")
    }
}

/// The same two in a row's held menu.
struct FromHereItems: View {
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        Button("Play from Here", systemImage: "play", action: play)
        Button("Shuffle from Here", systemImage: "shuffle", action: shuffle)
    }
}
