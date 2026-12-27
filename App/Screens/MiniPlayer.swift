// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import SwiftUI

/// What is over the small picture in the corner: play or pause, close, how
/// far the film is, and in a few words what the full player says with a
/// card. The picture under it is `PlayerScreen`'s own. A tap, or a slide
/// up, brings the full player back.
struct MiniPlayer: View {
    @Environment(AppModel.self) private var app
    let playback: PlaybackModel
    let show: () -> Void

    static let cornerRadius = 12.0

    var body: some View {
        ZStack {
            if playback.isAudioOnly || playback.waitsForPlay, playback.output == .here {
                AudioOnlyBackdrop(playback: playback, isCompact: true)
            }
            if let note {
                VStack(spacing: 4) {
                    if let systemImage = note.systemImage {
                        Image(systemName: systemImage).font(.title3)
                    } else {
                        ProgressView().tint(.white)
                    }
                    if !note.text.isEmpty {
                        Text(note.text)
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                }
                .padding(.horizontal, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black.opacity(0.6))
            }

            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: show)
                .gesture(DragGesture(minimumDistance: 10).onEnded { value in
                    if value.translation.height < -20, -value.translation.height > abs(value.translation.width) { show() }
                })
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Mini player: \(playback.detail.map { "\(playback.title), \($0)" } ?? playback.title)")
                .accessibilityValue(value)
                .accessibilityHint("Shows the full player")
                .accessibilityAction(.default, show)

            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    button("xmark", label: "Close Player") { app.closePlayback() }
                }
                Spacer()
                HStack {
                    if playback.phase == .playing || playback.phase == .paused {
                        button(
                            playback.isPaused ? "play.fill" : "pause.fill", label: playback.isPaused ? "Play" : "Pause"
                        ) { playback.togglePause() }
                    }
                    Spacer()
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let length = playback.duration, length > .zero, playback.ending == nil {
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.white.opacity(0.9))
                        .frame(width: geometry.size.width * min(max(playback.position / length, 0), 1))
                }
                .frame(height: 3)
                .background(.white.opacity(0.25))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
        .accessibilityElement(children: .contain)
    }

    /// What is said in place of the picture, or over it. No image: it is
    /// getting there.
    private var note: (systemImage: String?, text: String)? {
        switch playback.ending {
        case let .next(next, _, secondsLeft):
            let name = switch next {
            case let .film(film): film.movie.title
            case let .episode(episode, _): episode.episode.label
            }
            return ("forward.end.fill", "In \(secondsLeft) s: \(name)")
        case .unavailable:
            return ("wifi.slash", "Nothing more can be played now")
        case nil:
            break
        }
        if playback.skippedShown > 0, playback.phase == .loading || playback.phase == .playing {
            return ("forward.end.fill", playback.skippedShown == 1 ? "1 title skipped" : "\(playback.skippedShown) titles skipped")
        }
        switch playback.phase {
        case .loading: return (nil, "")
        case .waiting: return ("wifi.slash", "Waiting for a server")
        case .failed: return ("exclamationmark.triangle", "Can't be played")
        case .playing, .paused, .ended: break
        }
        #if os(iOS)
        if playback.isInPictureInPicture { return ("pip", "In Picture in Picture") }
        #endif
        if case let .airPlay(device) = playback.output {
            return ("airplayvideo", device.map { "Playing on \($0)" } ?? "Playing on AirPlay")
        }
        return nil
    }

    private var value: String {
        if let note, !note.text.isEmpty { return note.text }
        return "\(playback.isPaused ? "Paused" : "Playing"), \(playback.position.formattedAsTime)"
    }

    private func button(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.bold))
                .frame(width: 28, height: 28)
                .background(.black.opacity(0.55), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
