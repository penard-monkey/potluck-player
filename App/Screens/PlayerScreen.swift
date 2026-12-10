// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import SwiftUI

/// The player: the picture, with controls over it that fade while playing.
struct PlayerScreen: View {
    @Environment(AppModel.self) private var app
    let playback: PlaybackModel

    @State private var showsControls = true
    @State private var hideTask: Task<Void, Never>?
    /// The slider's own position while it is being dragged.
    @State private var scrub: Double?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if case let .airPlay(device) = playback.output {
                playingElsewhere(on: device)
            } else {
                Engine.view(for: playback.player)
                    .ignoresSafeArea()
            }

            // Catches taps and pointer movement over the picture.
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { showsControls ? hideControls() : revealControls() }
                .onContinuousHover { phase in
                    if case .active = phase { revealControls() }
                }

            status

            // With the picture on a TV there is nothing here to keep clear.
            if showsControls || !isPlaying || isSendingToDevice {
                controls.transition(.opacity)
            }

            if let ending = playback.ending {
                endingCard(ending)
            }

            if let notice = playback.notice ?? connectingNotice {
                VStack {
                    Label(notice, systemImage: playback.notice == nil ? "airplayvideo" : "arrow.triangle.swap")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.thinMaterial, in: Capsule())
                        .padding(.top, 64)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.2), value: showsControls)
        .animation(.easeInOut(duration: 0.25), value: playback.notice)
        .onAppear { revealControls() }
        .onDisappear { hideTask?.cancel() }
        #if !os(macOS)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        #endif
    }

    private var isPlaying: Bool { playback.phase == .playing }

    private var isSendingToDevice: Bool {
        if case .airPlay = playback.output { true } else { false }
    }

    private var connectingNotice: String? {
        guard case let .connecting(device) = playback.output else { return nil }
        return device.map { "Connecting to \($0)…" } ?? "Connecting to the AirPlay device…"
    }

    // MARK: Playing on an AirPlay device

    /// In place of the picture: where it went. Between the controls in the
    /// middle and the timeline, which stay up.
    private func playingElsewhere(on device: String?) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "airplayvideo")
                .font(.system(size: 34, weight: .light))
            VStack(alignment: .leading, spacing: 2) {
                Text(device.map { "Playing on \($0)" } ?? "Playing on AirPlay")
                    .font(.title3.weight(.semibold))
                Text(playback.detail.map { "\(playback.title), \($0)" } ?? playback.title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 76)
        .padding(.horizontal)
    }

    // MARK: The middle of the screen

    @ViewBuilder
    private var status: some View {
        switch playback.phase {
        case .loading:
            ProgressView()
                .controlSize(.large)
                .tint(.white)
        case let .waiting(text):
            message(text, systemImage: "wifi.slash") {
                ProgressView().tint(.white)
                Button("Try Now") { playback.retry() }
                    .buttonStyle(.bordered)
            }
        case let .failed(text):
            message(text, systemImage: "exclamationmark.triangle") {
                Button("Close") { app.closePlayback() }
                    .buttonStyle(.bordered)
            }
        case .playing, .paused, .ended:
            EmptyView()
        }
    }

    private func message(
        _ text: String, systemImage: String, @ViewBuilder actions: () -> some View
    ) -> some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.largeTitle)
            Text(text)
                .multilineTextAlignment(.center)
            actions()
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(maxWidth: 420)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
        .padding()
    }

    // MARK: When an episode ends

    @ViewBuilder
    private func endingCard(_ ending: PlaybackModel.Ending) -> some View {
        switch ending {
        case let .next(episode, note, secondsLeft):
            VStack(spacing: 12) {
                Text("Up Next")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                PosterImage(
                    title: episode.episode.title, systemImage: "tv", aspectRatio: 16 / 9,
                    sources: app.imageSources(for: episode)
                )
                .frame(width: 240)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(episode.episode.label)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                if let note {
                    Label(note, systemImage: "wifi.slash")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                }
                Text(secondsLeft == 1 ? "Starts in 1 second" : "Starts in \(secondsLeft) seconds")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button("Cancel") { app.closePlayback() }
                        .buttonStyle(.bordered)
                    Button("Play Now") { playback.playNext() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
            }
            .foregroundStyle(.white)
            .padding(24)
            .frame(maxWidth: 420)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
            .padding()
        case let .unavailable(text):
            message(text, systemImage: "wifi.slash") {
                Button("Close") { app.closePlayback() }
                    .buttonStyle(.bordered)
            }
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Button {
                    app.closePlayback()
                } label: {
                    Image(systemName: "xmark")
                        .font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")

                VStack(alignment: .leading, spacing: 2) {
                    Text(playback.title)
                        .font(.headline)
                        .lineLimit(1)
                    if let detail = playback.detail {
                        Text(detail)
                            .font(.subheadline)
                            .lineLimit(1)
                    }
                    if !playback.serverName.isEmpty, playback.ending == nil {
                        Text("From \(playback.serverName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 4)
                Spacer()
                AirPlayButton()
                if !playback.subtitleTracks.isEmpty {
                    Menu {
                        Button("Off") { playback.selectSubtitles(nil) }
                        ForEach(playback.subtitleTracks) { track in
                            Button {
                                playback.selectSubtitles(track.id)
                            } label: {
                                if track.isSelected {
                                    Label(track.name, systemImage: "checkmark")
                                } else {
                                    Text(track.name)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "captions.bubble")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Subtitles")
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .background(alignment: .top) { shade(from: .top) }

            Spacer()

            HStack(spacing: 44) {
                button("gobackward.10", label: "Back 10 seconds") { playback.skip(by: .seconds(-10)) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                button(playback.isPaused ? "play.fill" : "pause.fill", label: playback.isPaused ? "Play" : "Pause", large: true) {
                    playback.togglePause()
                    revealControls()
                }
                .keyboardShortcut(.space, modifiers: [])
                button("goforward.30", label: "Forward 30 seconds") { playback.skip(by: .seconds(30)) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
            }
            .opacity(canControl ? 1 : 0)
            .disabled(!canControl)

            Spacer()

            timeline
                .padding(.horizontal)
                .padding(.bottom, 12)
                .background(alignment: .bottom) { shade(from: .bottom) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private var canControl: Bool {
        playback.phase == .playing || playback.phase == .paused
    }

    private var timeline: some View {
        let length = playback.duration?.inSeconds ?? 0
        let shown = scrub ?? playback.position.inSeconds
        return HStack(spacing: 12) {
            Text(Duration.seconds(shown).formattedAsTime)
                .monospacedDigit()
            if length > 0 {
                Slider(
                    value: Binding(get: { min(shown, length) }, set: { scrub = $0 }),
                    in: 0 ... length
                ) { editing in
                    if editing {
                        hideTask?.cancel()
                    } else if let target = scrub {
                        playback.seek(to: .seconds(target))
                        scrub = nil
                        revealControls()
                    }
                }
                .tint(.white)
                .disabled(!canControl)
                Text(Duration.seconds(length).formattedAsTime)
                    .monospacedDigit()
            } else {
                Spacer()
            }
        }
        .font(.callout)
    }

    private func button(
        _ systemImage: String, label: String, large: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(large ? .system(size: 46) : .system(size: 28))
                .frame(width: 64, height: 64)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private func shade(from edge: UnitPoint) -> some View {
        LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: edge, endPoint: edge == .top ? .bottom : .top)
            .frame(height: 140)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    private func revealControls() {
        showsControls = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, isPlaying, scrub == nil { showsControls = false }
        }
    }

    private func hideControls() {
        hideTask?.cancel()
        if isPlaying { showsControls = false }
    }
}
