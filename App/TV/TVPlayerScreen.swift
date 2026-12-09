// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import SwiftUI

/// The player on a TV: the picture, driven by the remote.
///
/// While a film plays there is one thing in focus, the picture itself:
/// pressing it pauses, left and right skip, down chooses subtitles, and the
/// back button hides what is shown over the picture and then closes the
/// player. The buttons of a message (a server that stopped, the next
/// episode) take the focus while they are up.
struct TVPlayerScreen: View {
    @Environment(AppModel.self) private var app
    let playback: PlaybackModel

    @State private var showsControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var choosesSubtitles = false
    @FocusState private var focus: Target?

    private enum Target {
        case picture, message
    }

    /// How far left and right skip while playing, and while paused, when
    /// they are for finding a place.
    private static let back = Duration.seconds(-10)
    private static let forward = Duration.seconds(30)
    private static let leap = Duration.seconds(300)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            Engine.view(for: playback.player)
                .ignoresSafeArea()

            Button {
                guard canControl else { return }
                playback.togglePause()
                revealControls()
            } label: {
                Color.clear
            }
            .buttonStyle(TVPictureStyle())
            .focused($focus, equals: .picture)
            .disabled(hasMessage)
            .onMoveCommand(perform: move)
            .ignoresSafeArea()

            status

            if showsControls || !isPlaying, !hasMessage {
                controls.transition(.opacity)
            }

            if let ending = playback.ending {
                endingCard(ending)
            }

            if let notice = playback.notice {
                VStack {
                    Label(notice, systemImage: "arrow.triangle.swap")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 30)
                        .padding(.vertical, 18)
                        .background(.thinMaterial, in: Capsule())
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.2), value: showsControls)
        .animation(.easeInOut(duration: 0.25), value: playback.notice)
        .onPlayPauseCommand {
            guard canControl else { return }
            playback.togglePause()
            revealControls()
        }
        .onExitCommand {
            if showsControls, isPlaying {
                hideTask?.cancel()
                showsControls = false
            } else {
                app.closePlayback()
            }
        }
        .confirmationDialog("Subtitles", isPresented: $choosesSubtitles, titleVisibility: .visible) {
            Button(playback.subtitleTracks.contains(where: \.isSelected) ? "Off" : "Off (chosen)") {
                playback.selectSubtitles(nil)
            }
            ForEach(playback.subtitleTracks) { track in
                Button(track.isSelected ? "\(track.name) (chosen)" : track.name) {
                    playback.selectSubtitles(track.id)
                }
            }
        }
        .onAppear {
            focus = .picture
            revealControls()
        }
        .onChange(of: hasMessage) { _, hasMessage in
            focus = hasMessage ? .message : .picture
        }
        .onDisappear { hideTask?.cancel() }
    }

    private var isPlaying: Bool { playback.phase == .playing }

    private var canControl: Bool {
        playback.phase == .playing || playback.phase == .paused
    }

    /// True while a message with buttons is up, which then has the focus.
    private var hasMessage: Bool {
        if playback.ending != nil { return true }
        switch playback.phase {
        case .waiting, .failed: return true
        case .loading, .playing, .paused, .ended: return false
        }
    }

    private func move(_ direction: MoveCommandDirection) {
        switch direction {
        case .left where canControl:
            playback.skip(by: playback.isPaused ? .zero - Self.leap : Self.back)
        case .right where canControl:
            playback.skip(by: playback.isPaused ? Self.leap : Self.forward)
        case .down where !playback.subtitleTracks.isEmpty:
            choosesSubtitles = true
        default:
            break
        }
        revealControls()
    }

    // MARK: The middle of the screen

    @ViewBuilder
    private var status: some View {
        switch playback.phase {
        case .loading:
            ProgressView()
                .tint(.white)
        case let .waiting(text):
            message(text, systemImage: "wifi.slash") {
                ProgressView().tint(.white)
                Button("Try Now") { playback.retry() }
                    .focused($focus, equals: .message)
                Button("Close") { app.closePlayback() }
            }
        case let .failed(text):
            message(text, systemImage: "exclamationmark.triangle") {
                Button("Close") { app.closePlayback() }
                    .focused($focus, equals: .message)
            }
        case .paused:
            if playback.ending == nil {
                Image(systemName: "pause.fill")
                    .font(.system(size: 90))
                    .foregroundStyle(.white.opacity(0.85))
            }
        case .playing, .ended:
            EmptyView()
        }
    }

    private func message(
        _ text: String, systemImage: String, @ViewBuilder actions: () -> some View
    ) -> some View {
        VStack(spacing: 26) {
            Image(systemName: systemImage)
                .font(.largeTitle)
            Text(text)
                .multilineTextAlignment(.center)
            HStack(spacing: 30) { actions() }
        }
        .foregroundStyle(.white)
        .padding(50)
        .frame(maxWidth: 900)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 30))
        .focusSection()
    }

    // MARK: When an episode ends

    @ViewBuilder
    private func endingCard(_ ending: PlaybackModel.Ending) -> some View {
        switch ending {
        case let .next(episode, note, secondsLeft):
            VStack(spacing: 22) {
                Text("Up Next")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                PosterImage(
                    title: episode.episode.title, systemImage: "tv", aspectRatio: 16 / 9,
                    sources: app.imageSources(for: episode)
                )
                .frame(width: 480)
                .clipShape(RoundedRectangle(cornerRadius: 14))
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
                HStack(spacing: 30) {
                    Button("Play Now") { playback.playNext() }
                        .focused($focus, equals: .message)
                    Button("Cancel") { app.closePlayback() }
                }
            }
            .foregroundStyle(.white)
            .padding(50)
            .frame(maxWidth: 900)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 30))
            .focusSection()
        case let .unavailable(text):
            message(text, systemImage: "wifi.slash") {
                Button("Close") { app.closePlayback() }
                    .focused($focus, equals: .message)
            }
        }
    }

    // MARK: What is shown over the picture

    /// Nothing here takes the focus: the remote acts on the picture.
    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(playback.title)
                    .font(.headline)
                    .lineLimit(1)
                if let detail = playback.detail {
                    Text(detail)
                        .font(.callout)
                        .lineLimit(1)
                }
                if !playback.serverName.isEmpty {
                    Text("From \(playback.serverName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .top) { shade(from: .top) }

            Spacer()

            VStack(alignment: .leading, spacing: 16) {
                timeline
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .background(alignment: .bottom) { shade(from: .bottom) }
        }
        .foregroundStyle(.white)
        .allowsHitTesting(false)
    }

    private var hint: String {
        var parts = playback.isPaused
            ? ["Press to play", "Left and right: 5 minutes"]
            : ["Press to pause", "Left: back 10 seconds", "Right: forward 30 seconds"]
        if !playback.subtitleTracks.isEmpty { parts.append("Down: subtitles") }
        return parts.joined(separator: "  ·  ")
    }

    private var timeline: some View {
        let length = playback.duration?.inSeconds ?? 0
        let position = playback.position.inSeconds
        return HStack(spacing: 24) {
            Text(Duration.seconds(position).formattedAsTime)
                .monospacedDigit()
            if length > 0 {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.3))
                        Capsule().fill(.white)
                            .frame(width: geometry.size.width * min(1, max(0, position / length)))
                    }
                }
                .frame(height: 10)
                Text(Duration.seconds(length).formattedAsTime)
                    .monospacedDigit()
            } else {
                Spacer()
            }
        }
        .font(.callout)
    }

    private func shade(from edge: UnitPoint) -> some View {
        LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: edge, endPoint: edge == .top ? .bottom : .top)
            .frame(height: 320)
            .padding(.horizontal, -200)
            .padding(edge == .top ? .top : .bottom, -120)
            .allowsHitTesting(false)
    }

    private func revealControls() {
        showsControls = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled, isPlaying { showsControls = false }
        }
    }
}

/// The picture as a button: it takes the focus and shows nothing of its own.
private struct TVPictureStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
    }
}
