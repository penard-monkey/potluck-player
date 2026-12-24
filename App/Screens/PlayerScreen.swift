// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import Remotes
import SwiftUI
import WatchHistory

/// Puts a view of the window's size over the window, from inside its safe
/// area. `ignoresSafeArea` centres such a view in what the keyboard leaves,
/// and the corner went up with it.
private struct FillsWindow: ViewModifier {
    let proxy: GeometryProxy

    func body(content: Content) -> some View {
        content
            .offset(x: -proxy.safeAreaInsets.leading, y: -proxy.safeAreaInsets.top)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
    }
}

/// The player: the picture, with controls over it that fade while playing.
/// Slid down (with a button on the Mac), it is a small picture in the
/// window's bottom right corner that plays on (`MiniPlayer`), and the page
/// behind can be used.
struct PlayerScreen: View {
    @Environment(AppModel.self) private var app
    let playback: PlaybackModel
    /// What the page behind keeps clear of at the bottom: the tab bar.
    let pageBottom: CGFloat
    /// How tall the mini player is, for the pages to scroll clear of it.
    @Binding var cornerHeight: CGFloat

    @State private var showsControls = true
    @State private var hideTask: Task<Void, Never>?
    /// The time bar is being dragged: the controls stay up meanwhile.
    @State private var isScrubbing = false
    /// The Quality choices shown in a popover: `POTLUCK_QUALITY_MENU`.
    @State private var showsQualityList = false
    @State private var showsVolumeList = false
    /// The player's width: in a narrow window (Split View, Slide Over, a
    /// small Stage Manager window, the iPhone upright) the top bar's
    /// menus go into one.
    @State private var width: CGFloat = 1000

    /// Below this, the top bar's menus are one "More" menu.
    private static let narrowWidth: CGFloat = 640

    private var isNarrow: Bool { width < Self.narrowWidth }

    /// A finger sliding the picture down: where it came down and how far it
    /// has moved. Nil when none is.
    @State private var slide: (start: CGPoint, translation: CGSize)?
    /// The drag under way began in another direction: not a slide, to its end.
    @State private var isOtherDrag = false
    @GestureState private var isTouching = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        GeometryReader { proxy in
            let stage = stage(in: proxy)
            ZStack {
                picture(on: stage)
                    .modifier(FillsWindow(proxy: proxy))

                // Gone in the corner: the page behind has the keyboard.
                if !isMini {
                    // Not on the buttons, which are gone once the controls fade.
                    PlayerKeys { press($0) }
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                    fullPlayer(on: stage)
                } else {
                    MiniPlayer(playback: playback, show: { move { app.showPlayer() } })
                        .frame(width: stage.corner.width, height: stage.corner.height)
                        .position(x: stage.corner.midX, y: stage.corner.midY)
                        .frame(width: stage.window.width, height: stage.window.height)
                        .modifier(FillsWindow(proxy: proxy))
                        .transition(.opacity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .onChange(of: stage.corner.height, initial: true) { _, height in cornerHeight = height }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.2), value: showsControls)
        .animation(.easeInOut(duration: 0.25), value: playback.notice)
        .onAppear { revealControls() }
        .onDisappear { hideTask?.cancel() }
        .onChange(of: isMini) { _, isMini in
            if !isMini { revealControls() }
        }
        #if DEBUG
        .onChange(of: playback.phase == .playing && playback.quality != nil) { _, ready in
            guard ready, AppModel.opensQualityMenu, !showsQualityList else { return }
            hideTask?.cancel()
            showsControls = true
            showsQualityList = true
        }
        .onChange(of: playback.phase == .playing) { _, ready in
            guard ready, AppModel.opensVolumeMenu, !showsVolumeList else { return }
            hideTask?.cancel()
            showsControls = true
            showsVolumeList = true
        }
        #endif
        #if !os(macOS)
        .statusBarHidden(!isMini)
        .persistentSystemOverlays(isMini ? .automatic : .hidden)
        #endif
    }

    private var isMini: Bool { app.isPlayerMini }

    // MARK: The picture, full, in the corner or on its way

    private func stage(in proxy: GeometryProxy) -> PlayerStage {
        let insets = proxy.safeAreaInsets
        return PlayerStage(
            window: CGSize(
                width: proxy.size.width + insets.leading + insets.trailing,
                height: proxy.size.height + insets.top + insets.bottom
            ),
            insets: PlayerStage.Insets(
                top: insets.top, leading: insets.leading, bottom: max(insets.bottom, pageBottom), trailing: insets.trailing
            ),
            shape: playback.shape
        )
    }

    /// The engine's picture, always the same view. The engine draws for the
    /// whole window all the time: on the way to the corner and in it, the
    /// drawing is cut to the film's shape and scaled down, so mpv is never
    /// set up again and playback has nothing to notice.
    private func picture(on stage: PlayerStage) -> some View {
        let isFull = !isMini && slide == nil
        let frame = isMini ? stage.corner
            : slide.map { stage.frame(slidFrom: $0.start, by: $0.translation) } ?? CGRect(origin: .zero, size: stage.window)
        let cut = isFull ? stage.window : stage.picture.size
        let scale = max(frame.width / max(cut.width, 1), 0.01)
        let progress = isMini ? 1 : slide.map { stage.progress(of: $0.translation) } ?? 0
        return ZStack {
            Color.black.opacity(1 - progress)
            RoundedRectangle(cornerRadius: MiniPlayer.cornerRadius)
                .fill(.black)
                .shadow(color: .black.opacity(0.4), radius: 10, y: 3)
                .frame(width: stage.corner.width, height: stage.corner.height)
                .position(x: stage.corner.midX, y: stage.corner.midY)
                .opacity(isMini ? 1 : 0)
            ZStack {
                if isSendingToDevice || isInPictureInPicture {
                    Color.black
                } else {
                    Engine.view(for: playback.player)
                    // The stream's tiny picture stays under it, unseen.
                    if playback.isAudioOnly || playback.waitsForPlay {
                        AudioOnlyBackdrop(playback: playback)
                    }
                }
            }
            .frame(width: stage.window.width, height: stage.window.height)
            .frame(width: cut.width, height: cut.height)
            #if os(iOS)
            // What Picture in Picture opens from, under the picture.
            .background {
                if let window = playback.pictureInPicture { window.anchorView }
            }
            #endif
            .clipShape(RoundedRectangle(cornerRadius: progress * MiniPlayer.cornerRadius / scale))
            .scaleEffect(scale)
            .position(x: frame.midX, y: frame.midY)
        }
        .frame(width: stage.window.width, height: stage.window.height)
        .allowsHitTesting(false)
    }

    /// Everything over the picture of the full player.
    @ViewBuilder
    private func fullPlayer(on stage: PlayerStage) -> some View {
        if case let .airPlay(device) = playback.output {
            playingElsewhere(on: device)
        }

        // Catches taps, slides and pointer movement over the picture.
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .onTapGesture { showsControls ? hideControls() : revealControls() }
            #if os(iOS)
            .gesture(slideDown(on: stage))
            .onChange(of: isTouching) { _, touching in
                // A slide the system took away has no end: it springs back.
                guard !touching else { return }
                DispatchQueue.main.async {
                    isOtherDrag = false
                    if slide != nil { move { slide = nil } }
                }
            }
            #endif
            .onContinuousHover { phase in
                if case .active = phase { revealControls() }
            }

        if slide == nil {
            Group {
                status

                if isInPictureInPicture {
                    playingInPictureInPicture
                }

                // With the picture on a TV there is nothing here to keep clear.
                // Nor with the sound alone: there is no picture to clear.
                if showsControls || !isPlaying || isSendingToDevice || playback.isAudioOnly {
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
            #if os(iOS)
            .accessibilityAction(.escape) { minimize() }
            #endif
        }
    }

    #if os(iOS)
    private func slideDown(on stage: PlayerStage) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                guard !isOtherDrag else { return }
                if slide == nil, !PlayerStage.isSlideDown(value.translation) {
                    isOtherDrag = true
                    return
                }
                slide = (value.startLocation, value.translation)
            }
            .onEnded { value in
                guard slide != nil else { return }
                let minimizes = stage.minimizes(after: value.translation, predicted: value.predictedEndTranslation)
                move {
                    slide = nil
                    if minimizes { app.minimizePlayer() }
                }
            }
    }
    #endif

    private func minimize() { move { app.minimizePlayer() } }

    private func move(_ change: () -> Void) {
        withAnimation(reducesMotion ? nil : .spring(duration: 0.35, bounce: 0.1), change)
    }

    private var isPlaying: Bool { playback.phase == .playing }

    private var isInPictureInPicture: Bool {
        #if os(iOS)
        playback.isInPictureInPicture
        #else
        false
        #endif
    }

    /// In place of the picture while it is in the Picture in Picture window.
    private var playingInPictureInPicture: some View {
        VStack(spacing: 10) {
            Image(systemName: "pip")
                .font(.system(size: 40, weight: .light))
            Text("Playing in Picture in Picture")
                .font(.callout)
                .foregroundStyle(.secondary)
            #if os(iOS)
            Button("Show Here") { playback.leavePictureInPicture() }
                .buttonStyle(.bordered)
                .padding(.top, 6)
            #endif
        }
        .foregroundStyle(.white)
    }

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
        case let .next(next, note, secondsLeft):
            VStack(spacing: 12) {
                Text(playback.upNextTitle)
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                switch next {
                case let .episode(episode, show):
                    PosterImage(
                        title: episode.episode.title, systemImage: "tv", aspectRatio: 16 / 9,
                        sources: app.imageSources(for: episode)
                    )
                    .frame(width: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    if show.id != playback.showID {
                        Text(show.show.title)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Text(episode.episode.label)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                case let .film(film):
                    PosterImage(
                        title: film.movie.title, systemImage: "film", aspectRatio: 2 / 3,
                        sources: app.posterSources(for: film)
                    )
                    .frame(width: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    Text(film.movie.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                }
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
            HStack(alignment: .top, spacing: isNarrow ? 4 : 12) {
                Button {
                    app.closePlayback()
                } label: {
                    Image(systemName: "xmark")
                        .font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
                #if !os(macOS)
                .accessibilityAction(named: "Minimize") { minimize() }
                #endif

                #if os(macOS)
                Button(action: minimize) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .help("Minimize")
                .accessibilityLabel("Minimize")
                #endif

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
                #if os(iOS)
                if playback.pictureInPicture != nil, !playback.isAudioOnly {
                    Button {
                        playback.enterPictureInPicture()
                    } label: {
                        Image(systemName: "pip.enter")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(!playback.canEnterPictureInPicture)
                    .accessibilityLabel("Picture in Picture")
                }
                #endif
                if playback.offersAirPlay { AirPlayButton() }
                extras
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .background(alignment: .top) { shade(from: .top) }

            Spacer()

            HStack(spacing: isNarrow ? 8 : 44) {
                if playback.offersNextAndPrevious {
                    // Back to the start, or the list's entry before.
                    button("backward.end.fill", label: "Previous") { playback.skipToPrevious() }
                        .disabled(!playback.canGoPrevious)
                        .opacity(playback.canGoPrevious ? 1 : 0.4)
                }
                button("gobackward.10", label: "Back 10 seconds") { playback.skip(by: .seconds(-10)) }
                button(playback.isPaused ? "play.fill" : "pause.fill", label: playback.isPaused ? "Play" : "Pause", large: true) {
                    playback.togglePause()
                    revealControls()
                }
                button("goforward.30", label: "Forward 30 seconds") { playback.skip(by: .seconds(30)) }
                if playback.offersNextAndPrevious {
                    // The list's next entry, at once.
                    button("forward.end.fill", label: "Next") { playback.skipToNext() }
                        .disabled(!playback.canGoNext)
                        .opacity(playback.canGoNext ? 1 : 0.4)
                }
            }
            .opacity(canControl ? 1 : 0)
            .disabled(!canControl)

            Spacer()

            timeline
                .padding(.horizontal)
                // Over the space above it, moving nothing.
                .overlay(alignment: .top) { showPictureButton.offset(y: -48) }
                .padding(.bottom, 12)
                .background(alignment: .bottom) { shade(from: .bottom) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    // MARK: Chapters, tracks, speed and the sleep timer

    @ViewBuilder
    private var extras: some View {
        if isNarrow {
            narrowExtras
        } else {
            wideExtras
        }
    }

    /// Every menu of the top bar in one, for a narrow window.
    private var narrowExtras: some View {
        menu("ellipsis.circle", label: "More") {
            if !playback.chapters.isEmpty {
                Menu("Chapters", systemImage: "list.bullet") { chapterItems }
            }
            if playback.audioTracks.count > 1 || !playback.subtitleTracks.isEmpty {
                Menu("Sound and Subtitles", systemImage: "captions.bubble") { trackItems }
            }
            if let quality = playback.quality {
                Menu("Quality: \(quality.label)", systemImage: "dial.medium") { qualityItems }
            }
            if playback.offersVolume {
                Menu(volumeLabel, systemImage: volumeImage) { volumeItems }
            }
            Menu("Speed: \(playback.rate.formattedAsRate)", systemImage: "gauge.with.needle") {
                Picker("Speed", selection: Binding(get: { playback.rate }, set: { playback.setRate($0) })) {
                    ForEach(PlaybackSettings.rates, id: \.self) { Text($0.formattedAsRate).tag($0) }
                }
                .pickerStyle(.inline)
            }
            Menu(sleepText.map { "Sleep Timer: \($0)" } ?? "Sleep Timer", systemImage: playback.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill") {
                sleepItems
            }
        }
        .popover(isPresented: $showsQualityList) {
            List { qualityItems }
                .frame(minWidth: 300, minHeight: 540)
                .presentationCompactAdaptation(.popover)
        }
        .popover(isPresented: $showsVolumeList) {
            List { volumeItems }
                .frame(minWidth: 300, minHeight: 440)
                .presentationCompactAdaptation(.popover)
        }
    }

    private var wideExtras: some View {
        HStack(spacing: 4) {
            if !playback.chapters.isEmpty {
                menu("list.bullet", label: "Chapters") { chapterItems }
            }
            if playback.audioTracks.count > 1 || !playback.subtitleTracks.isEmpty {
                menu("captions.bubble", label: "Sound and Subtitles") { trackItems }
            }
            if let quality = playback.quality {
                menu("dial.medium", label: "Quality", text: quality == .original ? nil : quality.label) { qualityItems }
                    .popover(isPresented: $showsQualityList) {
                        List { qualityItems }
                            .frame(minWidth: 300, minHeight: 540)
                            .presentationCompactAdaptation(.popover)
                    }
            }
            if playback.offersVolume {
                menu(volumeImage, label: "Volume", text: volumeText) { volumeItems }
                    .popover(isPresented: $showsVolumeList) {
                        List { volumeItems }
                            .frame(minWidth: 300, minHeight: 440)
                            .presentationCompactAdaptation(.popover)
                    }
            }
            menu("gauge.with.needle", label: "Speed", text: playback.rate == 1 ? nil : playback.rate.formattedAsRate) {
                Picker("Speed", selection: Binding(get: { playback.rate }, set: { playback.setRate($0) })) {
                    ForEach(PlaybackSettings.rates, id: \.self) { Text($0.formattedAsRate).tag($0) }
                }
                .pickerStyle(.inline)
            }
            menu(
                playback.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill", label: "Sleep Timer",
                text: sleepText
            ) { sleepItems }
        }
    }

    @ViewBuilder
    private var chapterItems: some View {
        let current = playback.currentChapter
        Section("Chapters") {
            ForEach(Array(playback.chapters.enumerated()), id: \.offset) { index, chapter in
                Button {
                    playback.jump(toChapter: index)
                    revealControls()
                } label: {
                    let name = "\(chapter.title ?? "Chapter \(index + 1)")  \(chapter.start.formattedAsTime)"
                    if index == current {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var trackItems: some View {
        if playback.audioTracks.count > 1 {
            Section("Sound") {
                ForEach(playback.audioTracks) { track in
                    checked(track.name, track.isSelected) { playback.selectAudio(track.id) }
                }
            }
        }
        if !playback.subtitleTracks.isEmpty {
            Section("Subtitles") {
                checked("Off", !playback.subtitleTracks.contains(where: \.isSelected)) { playback.selectSubtitles(nil) }
                ForEach(playback.subtitleTracks) { track in
                    checked(track.name, track.isSelected) { playback.selectSubtitles(track.id) }
                }
            }
        }
    }

    @ViewBuilder
    private var qualityItems: some View {
        Section {
            checked(
                playback.automaticQuality.map { "Automatic (\($0.label))" } ?? "Automatic", app.sessionQuality == .automatic
            ) {
                playback.setQuality(.automatic)
                revealControls()
            }
            ForEach(StreamLevel.allCases) { level in
                checked(level.title, app.sessionQuality == .level(level)) {
                    playback.setQuality(.level(level))
                    revealControls()
                }
            }
        } header: {
            Text("Quality")
        } footer: {
            Text(
                playback.qualityNote
                    ?? "For everything you play until you quit the app. Original is the file as it is; the others are made smaller by the server. Automatic follows the setting for the network."
            )
        }
    }

    /// The player's own volume, below the device's, and night mode.
    @ViewBuilder
    private var volumeItems: some View {
        Section("Volume") {
            ForEach(PlaybackSettings.volumes, id: \.self) { volume in
                checked(PlaybackSettings.volumeTitle(volume), playback.volume == volume) { playback.setVolume(volume) }
            }
        }
        if playback.offersNightMode {
            Section {
                Toggle(isOn: Binding(get: { playback.nightMode }, set: { playback.setNightMode($0) })) {
                    Text("Night Mode")
                    Text(PlaybackSettings.nightModeExplanation)
                }
            }
        }
    }

    private var isNight: Bool { playback.nightMode && playback.offersNightMode }

    private var volumeImage: String {
        playback.volume == 100 && !isNight ? "speaker.wave.2" : "speaker.wave.1"
    }

    /// What the volume's button says when the sound is not as it is.
    private var volumeText: String? {
        let volume = playback.volume == 100 ? nil : PlaybackSettings.volumeTitle(playback.volume)
        return isNight ? [volume, "Night"].compactMap(\.self).joined(separator: " ") : volume
    }

    private var volumeLabel: String {
        "Volume: \(PlaybackSettings.volumeTitle(playback.volume))" + (isNight ? ", Night Mode" : "")
    }

    @ViewBuilder
    private var sleepItems: some View {
        Section("Sleep Timer") {
            checked("Off", playback.sleepTimer == nil) { playback.setSleepTimer(nil) }
            ForEach(PlaybackSettings.sleepMinutes, id: \.self) { minutes in
                Button(PlaybackSettings.sleepTitle(minutes: minutes)) { playback.setSleepTimer(minutes: minutes) }
            }
            checked(endOfItemTitle, playback.sleepTimer == .endOfItem) { playback.setSleepTimer(.endOfItem) }
        }
    }

    private var endOfItemTitle: String {
        if case .episode = playback.item { "End of This Episode" } else { "End of This Film" }
    }

    /// What the sleep timer's button says while it runs.
    private var sleepText: String? {
        if let left = playback.sleepTimeLeft { return left.formattedAsCountdown }
        return playback.sleepTimer == .endOfItem ? "End" : nil
    }

    private func checked(_ title: String, _ isChecked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isChecked {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func menu(
        _ systemImage: String, label: String, text: String? = nil, @ViewBuilder content: () -> some View
    ) -> some View {
        Menu {
            content()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.title3)
                if let text {
                    Text(text)
                        .font(.callout.monospacedDigit())
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(label)
        .accessibilityValue(text ?? "")
    }

    /// A key of the keyboard does what its button does, when the button
    /// could be pressed.
    private func press(_ key: PlayerKey) {
        if key == .close { return app.closePlayback() }
        guard canControl else { return }
        switch key {
        case .playOrPause:
            playback.togglePause()
            revealControls()
        case .back: playback.skip(by: .seconds(-10))
        case .forward: playback.skip(by: .seconds(30))
        case .previous: if playback.offersNextAndPrevious, playback.canGoPrevious { playback.skipToPrevious() }
        case .next: if playback.offersNextAndPrevious, playback.canGoNext { playback.skipToNext() }
        case .close: break
        }
    }

    private var canControl: Bool {
        playback.phase == .playing || playback.phase == .paused
    }

    /// The sound alone stays on from title to title: said here, with the way
    /// back.
    @ViewBuilder
    private var showPictureButton: some View {
        if playback.isAudioOnly, playback.quality != nil {
            Button {
                playback.setQuality(playback.automaticQuality == .audioOnly ? .level(.kbps720) : .automatic)
            } label: {
                Label("Audio Only: Show Picture", systemImage: "waveform")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    .background(.white.opacity(0.18), in: Capsule())
                    .contentShape(Capsule())
            }
        }
    }

    private var timeline: some View {
        HStack(spacing: 12) {
            if let length = playback.duration, length > .zero {
                TimeBar(
                    position: playback.position,
                    length: length,
                    isEnabled: canControl,
                    onDragging: { dragging in
                        isScrubbing = dragging
                        if dragging { hideTask?.cancel() } else { revealControls() }
                    },
                    onSeek: { playback.seek(to: $0) }
                )
            } else {
                Text(playback.position.formattedAsTime)
                    .monospacedDigit()
                    .font(.callout)
                Spacer()
            }
        }
    }

    private func button(
        _ systemImage: String, label: String, large: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(large ? .system(size: 46) : .system(size: 28))
                // Narrow, five buttons fit a third of an iPad.
                .frame(width: large || !isNarrow ? 64 : 48, height: 64)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private func shade(from edge: UnitPoint) -> some View {
        Color.clear
            .frame(height: 140)
            .background {
                LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: edge, endPoint: edge == .top ? .bottom : .top)
                    .ignoresSafeArea()
            }
            .allowsHitTesting(false)
    }

    private func revealControls() {
        showsControls = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, isPlaying, !isScrubbing { showsControls = false }
        }
    }

    private func hideControls() {
        hideTask?.cancel()
        if isPlaying { showsControls = false }
    }
}
