// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if DEBUG
import PlayerKit
import SwiftUI

/// A bare screen for trying the playback engines: pick a dev-server film or
/// type a stream address, and play it on the engine chosen in the debug menu.
struct PlayerTestScreen: View {
    @AppStorage(EngineSetting.key) private var engineName = EngineSetting.current.rawValue
    @AppStorage(DevServers.hostKey) private var host = "127.0.0.1"
    @State private var model = PlayerTestModel()
    @State private var address = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationSplitView {
            List {
                Section("Engine") {
                    Picker("Engine", selection: $engineName) {
                        ForEach(Engine.available) { Text($0.displayName).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Toggle("Play the converted version", isOn: $model.forcesConverted)
                    Toggle("AirPlay's engine (AVPlayer)", isOn: $model.usesAirPlay)
                }
                Section("Stream address") {
                    TextField("http://…", text: $address)
                        .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    #endif
                        .onSubmit(playAddress)
                    Button("Play address", action: playAddress)
                        .disabled(URL(string: address)?.scheme == nil)
                }
                Section("Dev servers") {
                    TextField("Host", text: $host)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await model.loadFilms() } }
                    ForEach(model.problems, id: \.self) { Text($0).foregroundStyle(.secondary).font(.footnote) }
                    ForEach(model.films) { film in
                        Button {
                            model.play(film, on: engine)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(film.name)  (\(film.server))")
                                Text(film.summary).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(model.playing == film.id ? Color.accentColor.opacity(0.15) : nil)
                    }
                }
            }
            .navigationTitle("Player test")
            #if os(macOS)
                .navigationSplitViewColumnWidth(min: 300, ideal: 340)
            #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                }
        } detail: {
            PlayerTestStage(model: model)
        }
        .task {
            await model.loadFilms()
            model.playRequestedAtLaunch(on: engine)
        }
        .onChange(of: engineName) { model.stop() }
        .onDisappear { model.stop() }
        #if os(macOS)
            .frame(minWidth: 1000, minHeight: 620)
        #endif
    }

    private var engine: PlayerEngine {
        PlayerEngine(rawValue: engineName) ?? EngineSetting.current
    }

    private func playAddress() {
        guard let url = URL(string: address), url.scheme != nil else { return }
        model.play([url], title: url.lastPathComponent, id: address, length: nil, on: engine)
    }
}

/// The picture, the controls and what the engine says about the stream.
private struct PlayerTestStage: View {
    @Bindable var model: PlayerTestModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let player = model.player {
                    PlayerView(player)
                } else {
                    Text("Pick a film").foregroundStyle(.gray)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    Button(model.isPaused ? "Play" : "Pause", systemImage: model.isPaused ? "play.fill" : "pause.fill") {
                        model.togglePause()
                    }
                    Button("Back 30 s", systemImage: "gobackward.30") { model.skip(-30) }
                    Button("Forward 30 s", systemImage: "goforward.30") { model.skip(30) }
                    Text(clock(model.position)).monospacedDigit()
                    Slider(value: $model.scrub, in: 0 ... max(model.lengthSeconds, 1)) { editing in
                        model.isScrubbing = editing
                        if !editing { model.seek(to: .seconds(model.scrub)) }
                    }
                    Text(clock(.seconds(model.lengthSeconds))).monospacedDigit()
                    Menu("Subtitles", systemImage: "captions.bubble") {
                        Button("Off") { model.selectSubtitle(nil) }
                        ForEach(model.subtitles) { track in
                            Button(track.isSelected ? "✓ \(track.name)" : track.name) { model.selectSubtitle(track.id) }
                        }
                    }
                    .fixedSize()
                    .disabled(model.subtitles.isEmpty)
                }
                .labelStyle(.iconOnly)
                .disabled(model.player == nil)

                Text(model.status).font(.callout)
                Text(model.details).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(model.title)
    }

    private func clock(_ time: Duration) -> String {
        time.formatted(.time(pattern: time >= .seconds(3600) ? .hourMinuteSecond : .minuteSecond))
    }
}

@MainActor
@Observable
final class PlayerTestModel {
    var films: [DevFilm] = []
    var problems: [String] = []
    var forcesConverted = false
    /// Plays on the engine used while sending to an AirPlay device, with
    /// the stream it is given there (`POTLUCK_PLAY_VERSION=airplay`).
    var usesAirPlay = false

    private(set) var player: (any Player)?
    private(set) var playing: String?
    private(set) var title = "Player test"
    private(set) var position: Duration = .zero
    private(set) var lengthSeconds = 0.0
    private(set) var isPaused = false
    private(set) var subtitles: [PlayerTrack] = []
    private(set) var status = "Nothing playing"
    private(set) var details = ""
    var scrub = 0.0
    var isScrubbing = false

    private var playback: FallbackPlayback?
    private var listener: Task<Void, Never>?
    private var engine: PlayerEngine?
    private var engineName = ""
    private var asked = ContinuousClock.now
    private var waitingFor: String?

    func loadFilms() async {
        (films, problems) = await DevServers.films()
    }

    /// `POTLUCK_PLAY=<part of a film's name>` plays that film at launch, for
    /// taking pictures of the app from a script. `POTLUCK_PLAY_VERSION` is
    /// `converted` to start with the server's converted version, `airplay`
    /// to play that on AirPlay's engine (AVPlayer), or `broken`
    /// to give an address that is not a film as the file, which shows the
    /// engine failing and the converted version taking over.
    func playRequestedAtLaunch(on engine: PlayerEngine) {
        let environment = ProcessInfo.processInfo.environment
        guard player == nil, let wanted = environment["POTLUCK_PLAY"],
              let film = films.first(where: { $0.name.localizedCaseInsensitiveContains(wanted) })
        else { return }
        switch environment["POTLUCK_PLAY_VERSION"] {
        case "converted":
            forcesConverted = true
            play(film, on: engine)
        case "airplay":
            usesAirPlay = true
            play(film, on: engine)
        case "broken":
            let notAFilm = film.direct.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "System/Info/Public")
            play([notAFilm, film.converted], title: film.name, id: film.id, length: film.length, on: engine)
        default:
            play(film, on: engine)
        }
    }

    func play(_ film: DevFilm, on engine: PlayerEngine) {
        let versions = forcesConverted || usesAirPlay ? [film.converted] : [film.direct, film.converted]
        play(versions, title: film.name, id: film.id, length: film.length, on: engine)
    }

    func play(_ versions: [URL], title: String, id: String, length: Duration?, on engine: PlayerEngine) {
        stop()
        let made = usesAirPlay ? AirPlayPlayer() : engine.makePlayer()
        engineName = usesAirPlay ? "AVPlayer" : engine.displayName
        guard let player = made else {
            status = "\(engine.displayName) is not built into this copy of the app"
            return
        }
        let playback = FallbackPlayback(player: player)
        self.player = player
        self.playback = playback
        self.engine = engine
        self.title = title
        playing = id
        lengthSeconds = length.map { Double($0.components.seconds) } ?? 0
        isPaused = false
        status = "Opening on \(engineName)…"
        waitingFor = "Started"
        asked = .now
        listener = Task { [weak self] in
            for await event in playback.events {
                self?.handle(event)
            }
        }
        playback.play(versions, from: .zero)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        player?.stop()
        player = nil
        playback = nil
        playing = nil
        subtitles = []
        position = .zero
        scrub = 0
        status = "Nothing playing"
        details = ""
    }

    func togglePause() {
        isPaused.toggle()
        if isPaused { player?.pause() } else { player?.resume() }
    }

    func skip(_ seconds: Double) {
        seek(to: max(.zero, position + .seconds(seconds)))
    }

    func seek(to target: Duration) {
        guard let player else { return }
        waitingFor = "Seek"
        asked = .now
        Task { await player.seek(to: target) }
    }

    func selectSubtitle(_ id: PlayerTrack.ID?) {
        player?.selectSubtitleTrack(id)
        subtitles = player?.subtitleTracks ?? []
    }

    private func handle(_ event: PlayerEvent) {
        guard let player, engine != nil else { return }
        switch event {
        case let .position(now):
            position = now
            if !isScrubbing { scrub = Double(now.components.seconds) }
            subtitles = player.subtitleTracks
            let version = playback?.versionInUse == 0 && !forcesConverted && !usesAirPlay
                ? "the file as it is" : "the server's converted version"
            if let waitingFor {
                let took = (ContinuousClock.now - asked).formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))
                status = "\(engineName), \(version). \(waitingFor) in \(took)."
                self.waitingFor = nil
            }
            if let facts = (player as? any DiagnosablePlayer)?.diagnostics {
                if let length = facts.duration { lengthSeconds = Double(length.components.seconds) }
                details = [
                    facts.videoCodec.map { "video \($0)" },
                    facts.videoWidth.flatMap { width in facts.videoHeight.map { "\(width)×\($0)" } },
                    facts.videoDecoder.map { "decoder \($0)" },
                    facts.audioCodec.map { "audio \($0)" },
                    facts.audioOutput == nil ? "no sound" : nil,
                    facts.droppedFrames.map { "\($0) frames dropped" },
                    facts.videoOutput,
                ].compactMap(\.self).joined(separator: " · ")
            }
        case .tracksLoaded:
            subtitles = player.subtitleTracks
        case .paused:
            isPaused = true
        case .resumed:
            isPaused = false
        case .ended:
            status = "\(engineName): played to the end"
        case let .failed(failure, at):
            status = "\(engineName) failed at \(at.formatted()): \(failure)"
        }
    }
}
#endif
