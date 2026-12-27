// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Remotes
import SwiftUI
import WatchHistory

/// The player on a TV: the picture, driven by the remote.
///
/// While a film plays there is one thing in focus, the picture itself:
/// pressing it pauses, left and right skip, down opens the panel of
/// chapters, sound, subtitles, volume, speed and the sleep timer, and the back
/// button closes the panel, hides what is shown over the picture and then
/// closes the player. The buttons of a message (a server that stopped, the next
/// episode) take the focus while they are up.
struct TVPlayerScreen: View {
    @Environment(AppModel.self) private var app
    let playback: PlaybackModel

    @State private var showsControls = true
    @State private var hideTask: Task<Void, Never>?
    /// The panel down opens, on this tab; nil while it is closed.
    @State private var panel: PanelTab?
    @FocusState private var focus: Target?
    @FocusState private var focusedTab: PanelTab?
    /// The card in focus, as "tab/index", so that moving down from the
    /// tabs can land on the chosen one rather than the nearest.
    @FocusState private var focusedChoice: String?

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
            // The stream's tiny picture stays under it, unseen.
            if playback.isAudioOnly {
                AudioOnlyBackdrop(playback: playback)
                    .ignoresSafeArea()
            }

            Button {
                guard canControl else { return }
                playback.togglePause()
                revealControls()
            } label: {
                Color.clear
            }
            .buttonStyle(TVPictureStyle())
            .focused($focus, equals: .picture)
            .disabled(hasMessage || panel != nil)
            .onMoveCommand(perform: move)
            .ignoresSafeArea()

            status

            if showsControls || !isPlaying, !hasMessage, panel == nil {
                controls.transition(.opacity)
            }

            if let panel, !hasMessage {
                panelView(panel)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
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
        .animation(.easeInOut(duration: 0.2), value: panel)
        .animation(.easeInOut(duration: 0.25), value: playback.notice)
        .onPlayPauseCommand {
            guard canControl else { return }
            playback.togglePause()
            revealControls()
        }
        .onExitCommand {
            if panel != nil {
                closePanel()
            } else if showsControls, isPlaying {
                hideTask?.cancel()
                showsControls = false
            } else {
                app.closePlayback()
            }
        }
        .onAppear {
            focus = .picture
            revealControls()
        }
        .onChange(of: hasMessage) { _, hasMessage in
            if hasMessage { panel = nil }
            focus = hasMessage ? .message : .picture
        }
        .onChange(of: focusedTab) { _, tab in
            // Moving along the tabs shows each one's choices.
            if let tab { panel = tab }
        }
        .onDisappear { hideTask?.cancel() }
        #if DEBUG
        .onChange(of: playback.phase == .playing) { _, ready in
            guard ready, AppModel.opensVolumeMenu, panel == nil, !hasMessage else { return }
            panel = .volume
            Task {
                try? await Task.sleep(for: .milliseconds(50))
                focusedTab = .volume
            }
        }
        .onChange(of: playback.phase == .playing && playback.quality != nil) { _, ready in
            guard ready, AppModel.opensQualityMenu, panel == nil, !hasMessage else { return }
            panel = .quality
            Task {
                try? await Task.sleep(for: .milliseconds(50))
                focusedTab = .quality
            }
        }
        #endif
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
        case .down:
            openPanel()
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
                if playback.canGoNext { Button("Play Next") { playback.skipToNext() } }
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
        case let .next(next, note, secondsLeft):
            VStack(spacing: 22) {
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
                    .frame(width: 480)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    if show.id != playback.showID {
                        Text(show.show.title)
                            .font(.callout)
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
                    .frame(width: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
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
            .overlay(alignment: .topTrailing) { indicators }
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
        parts.append(
            !playback.chapters.isEmpty || playback.offersNextAndPrevious
                ? "Down: \(playback.chapters.isEmpty ? "next and previous" : "chapters") and more"
                : "Down: subtitles, quality, volume, speed, sleep timer"
        )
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

    private var volumeText: String? {
        guard playback.offersVolume else { return nil }
        let parts = [
            playback.volume == 100 ? nil : PlaybackSettings.volumeTitle(playback.volume),
            playback.nightMode && playback.offersNightMode ? "Night Mode" : nil,
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// The volume when it is turned down, the speed when it is not normal, and the sleep timer while it runs.
    private var indicators: some View {
        HStack(spacing: 30) {
            if let text = volumeText {
                Label(text, systemImage: "speaker.wave.1.fill")
            }
            if playback.rate != 1 {
                Label(playback.rate.formattedAsRate, systemImage: "gauge.with.needle")
            }
            if let text = sleepText {
                Label(text, systemImage: "moon.zzz.fill")
                    .monospacedDigit()
            }
        }
        .font(.callout)
    }

    /// Under a level in the Quality tab: its picture size, and for a
    /// smaller size whether the server's conversion gets the colours wrong.
    private func qualityDetail(_ level: StreamLevel) -> String {
        guard let picture = level.pictureLabel else { return level.isAudioOnly ? "No picture" : "The file as it is" }
        guard let note = playback.convertedPicture?.shortNote else { return picture }
        return "\(picture) · \(note)"
    }

    private var sleepText: String? {
        if let left = playback.sleepTimeLeft { return left.formattedAsCountdown }
        return playback.sleepTimer == .endOfItem ? "At the end" : nil
    }

    // MARK: The panel

    enum PanelTab: Hashable {
        case chapters, sound, subtitles, quality, volume, speed, sleep, list

        var title: String {
            switch self {
            case .list: "Up Next"
            case .chapters: "Chapters"
            case .sound: "Sound"
            case .subtitles: "Subtitles"
            case .quality: "Quality"
            case .volume: "Volume"
            case .speed: "Speed"
            case .sleep: "Sleep Timer"
            }
        }
    }

    private var tabs: [PanelTab] {
        var tabs: [PanelTab] = []
        if !playback.chapters.isEmpty { tabs.append(.chapters) }
        if playback.audioTracks.count > 1 { tabs.append(.sound) }
        if !playback.subtitleTracks.isEmpty { tabs.append(.subtitles) }
        if playback.quality != nil { tabs.append(.quality) }
        if playback.offersVolume { tabs.append(.volume) }
        return tabs + [.speed, .sleep] + (playback.offersNextAndPrevious ? [.list] : [])
    }

    private func openPanel() {
        guard !hasMessage else { return }
        let first = tabs.contains(.subtitles) && !tabs.contains(.chapters) ? .subtitles : tabs[0]
        panel = first
        Task {
            // Once the panel is on screen, its tab can take the focus.
            try? await Task.sleep(for: .milliseconds(50))
            focusedTab = first
        }
    }

    private func closePanel() {
        panel = nil
        focus = .picture
        revealControls()
    }

    private func panelView(_ tab: PanelTab) -> some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 20) {
                    ForEach(tabs, id: \.self) { item in
                        Button { panel = item } label: {
                            // The panel's white would stay on the light pill
                            // of the focus: dark there, as tvOS has it.
                            Text(item.title)
                                .foregroundStyle(focusedTab == item ? Color.black : Color.white)
                        }
                        .buttonStyle(.bordered)
                        .tint(item == tab ? .white : nil)
                        .focused($focusedTab, equals: item)
                    }
                }
                .focusSection()

                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 24) { choices(for: tab) }
                            // A new row for each tab, not the last one's cards.
                            .id(tab)
                            .padding(.vertical, 20)
                            .padding(.horizontal, 4)
                    }
                    .scrollClipDisabled()
                    // Only as tall as its cards: the panel stays at the bottom.
                    .frame(height: 170)
                    .onAppear { scrollToChosen(tab, reader) }
                    .onChange(of: tab) { _, tab in scrollToChosen(tab, reader) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
                .defaultFocus($focusedChoice, chosenKey(tab), priority: .userInitiated)
            }
            .padding(50)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 30))

            .padding(.horizontal, 20)
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func choices(for tab: PanelTab) -> some View {
        switch tab {
        case .chapters:
            let current = playback.currentChapter
            ForEach(Array(playback.chapters.enumerated()), id: \.offset) { index, chapter in
                choice(
                    chapter.title ?? "Chapter \(index + 1)", detail: chapter.start.formattedAsTime,
                    isChosen: index == current, key: "chapters/\(index)"
                ) {
                    playback.jump(toChapter: index)
                    closePanel()
                }
                .id(index)
            }
        case .sound:
            ForEach(playback.audioTracks) { track in
                choice(track.name, isChosen: track.isSelected, key: "sound/\(track.id)") { playback.selectAudio(track.id) }
                    .id(track.id)
            }
        case .subtitles:
            choice("Off", isChosen: !playback.subtitleTracks.contains(where: \.isSelected), key: "subtitles/off") {
                playback.selectSubtitles(nil)
            }
                .id(-1)
            ForEach(playback.subtitleTracks) { track in
                choice(track.name, isChosen: track.isSelected, key: "subtitles/\(track.id)") {
                    playback.selectSubtitles(track.id)
                }
                    .id(track.id)
            }
        case .quality:
            choice(
                "Automatic", detail: playback.automaticQuality.map { "\($0.label) on this network" } ?? "The setting",
                isChosen: app.sessionQuality == .automatic, key: "quality/automatic"
            ) {
                playback.setQuality(.automatic)
                closePanel()
            }
            .id("automatic")
            ForEach(StreamLevel.allCases) { level in
                choice(
                    level.label, detail: qualityDetail(level), isChosen: app.sessionQuality == .level(level),
                    key: "quality/\(level.rawValue)"
                ) {
                    playback.setQuality(.level(level))
                    closePanel()
                }
                .id(level.rawValue)
            }
        case .volume:
            ForEach(PlaybackSettings.volumes, id: \.self) { volume in
                choice(
                    PlaybackSettings.volumeTitle(volume), detail: volume == 100 ? "As the TV plays it" : nil,
                    isChosen: playback.volume == volume, key: "volume/\(volume)"
                ) {
                    playback.setVolume(volume)
                }
            }
            if playback.offersNightMode {
                choice(
                    "Night Mode", detail: "Evens out loud and quiet", isChosen: playback.nightMode, key: "volume/night"
                ) {
                    playback.setNightMode(!playback.nightMode)
                }
            }
        case .speed:
            ForEach(PlaybackSettings.rates, id: \.self) { rate in
                choice(
                    rate.formattedAsRate, detail: rate == 1 ? "Normal" : nil, isChosen: playback.rate == rate,
                    key: "speed/\(rate)"
                ) {
                    playback.setRate(rate)
                }
            }
        case .sleep:
            choice("Off", isChosen: playback.sleepTimer == nil, key: "sleep/off") { playback.setSleepTimer(nil) }
            ForEach(PlaybackSettings.sleepMinutes, id: \.self) { minutes in
                choice(PlaybackSettings.sleepTitle(minutes: minutes, short: true), isChosen: false, key: "sleep/\(minutes)") {
                    playback.setSleepTimer(minutes: minutes)
                }
            }
            choice(
                "End of This \(isEpisode ? "Episode" : "Film")", detail: sleepText,
                isChosen: playback.sleepTimer == .endOfItem, key: "sleep/end"
            ) { playback.setSleepTimer(.endOfItem) }
        case .list:
            // Disabled buttons cannot take the focus: both stay enabled and
            // say why they do nothing.
            choice(
                "Previous",
                detail: playback.positionForPrevious > PlaybackQueue.previousRestartsAfter
                    ? "Back to the start"
                    : "The \(playback.sitting?.entryName ?? "title") before this",
                isChosen: false, key: "list/previous"
            ) {
                closePanel()
                playback.skipToPrevious()
            }
            choice(
                "Next", detail: "The next \(playback.sitting?.entryName ?? "title") in \(playback.sitting?.listName ?? "the list")",
                isChosen: false, key: "list/next"
            ) {
                closePanel()
                playback.skipToNext()
            }
        }
    }

    private var isEpisode: Bool {
        if case .episode = playback.item { true } else { false }
    }

    private func choice(
        _ title: String, detail: String? = nil, isChosen: Bool, key: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    if isChosen { Image(systemName: "checkmark") }
                    Text(title)
                        .lineLimit(1)
                }
                .font(.callout.weight(isChosen ? .semibold : .regular))
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .frame(minWidth: 140, maxWidth: 420, alignment: .leading)
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
        }
        .buttonStyle(.card)
        .focused($focusedChoice, equals: key)
    }

    /// The key of the card that is chosen on a tab.
    private func chosenKey(_ tab: PanelTab) -> String? {
        switch tab {
        case .chapters: playback.currentChapter.map { "chapters/\($0)" }
        case .sound: playback.audioTracks.first(where: \.isSelected).map { "sound/\($0.id)" }
        case .subtitles: "subtitles/" + (playback.subtitleTracks.first(where: \.isSelected).map { "\($0.id)" } ?? "off")
        case .quality: "quality/" + (app.sessionQuality.level?.rawValue ?? "automatic")
        case .volume: "volume/\(playback.volume)"
        case .speed: "speed/\(playback.rate)"
        case .sleep:
            switch playback.sleepTimer {
            case nil: "sleep/off"
            case .endOfItem: "sleep/end"
            case .at: nil
            }
        case .list: "list/next"
        }
    }

    /// Brings the chapter playing, or the track in use, into view.
    private func scrollToChosen(_ tab: PanelTab, _ reader: ScrollViewProxy) {
        switch tab {
        case .chapters: if let current = playback.currentChapter { reader.scrollTo(current, anchor: .leading) }
        case .sound: if let id = playback.audioTracks.first(where: \.isSelected)?.id { reader.scrollTo(id, anchor: .leading) }
        case .subtitles: reader.scrollTo(playback.subtitleTracks.first(where: \.isSelected)?.id ?? -1, anchor: .leading)
        case .quality: reader.scrollTo(app.sessionQuality.level?.rawValue ?? "automatic", anchor: .leading)
        case .volume, .speed, .sleep, .list: break
        }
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
