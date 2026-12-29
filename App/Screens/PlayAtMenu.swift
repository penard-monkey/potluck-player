// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Merging
import Remotes
import SwiftUI

/// The sizes a Play button offers when held (right-clicked on the Mac,
/// Select held on the TV): each plays at that size and keeps it for every
/// playback until the app quits (`AppModel.chooseQuality`); Automatic
/// goes back to the setting for the network. Built by every platform.
struct PlayAtItems: View {
    @Environment(AppModel.self) private var app
    /// The file Play would start, to mark the sizes it is lighter than;
    /// nil for several (a playlist).
    private let file: PlayableFile?
    /// What it plays, each title by every ID it is known by, to say which
    /// sizes are downloaded.
    private let titles: [[MovieID]]
    private let play: () -> Void

    init(_ film: LibraryEntry, play: @escaping () -> Void) {
        (file, titles, self.play) = (PlayableFile(film), [film.movie.allIDs], play)
    }

    init(_ episode: EpisodeEntry, play: @escaping () -> Void) {
        (file, titles, self.play) = (PlayableFile(episode), [episode.episode.allIDs], play)
    }

    /// Several, whose files differ: a playlist, a collection.
    init(titles: [[MovieID]], play: @escaping () -> Void) {
        (file, self.titles, self.play) = (nil, titles, play)
    }

    var body: some View {
        #if os(tvOS)
        let downloaded: [StreamLevel?: Int] = [:]
        #else
        let downloaded = app.downloads.counts(of: titles)
        #endif
        Section {
            item(.automatic, downloaded: downloaded[.none] ?? 0)
            ForEach(StreamLevel.allCases) { level in
                item(.level(level), downloaded: downloaded[level] ?? 0)
            }
        } header: {
            Text("Play At")
        } footer: {
            // The 0.8.1 warning, whole, where a footer shows (the popover
            // for pictures); each size also says it in a few words.
            if let note = picture?.note { Text(note) }
        }
    }

    /// What the file's server makes of its picture when it converts it.
    private var picture: ConvertedPicture? {
        guard let file else { return nil }
        return app.convertedPicture(of: file.video, on: file.remoteID)
    }

    private func item(_ choice: QualityChoice, downloaded: Int) -> some View {
        Button {
            app.pickQuality(choice)
            play()
        } label: {
            // A title, a line under it, and a check for the one chosen: a
            // menu takes the image as the item's icon.
            let isChosen = app.sessionQuality == choice
            Text(title(choice))
            if let detail = detail(choice, isChosen: isChosen, downloaded: downloaded) {
                Text(detail)
            }
            if isChosen {
                Image(systemName: "checkmark")
            }
        }
    }

    private func title(_ choice: QualityChoice) -> String {
        guard let level = choice.level else { return "Automatic" }
        return level.title
    }

    /// "Downloaded", or for several titles "3 of 12 downloaded".
    private func here(_ downloaded: Int) -> String? {
        guard downloaded > 0 else { return nil }
        return downloaded == titles.count ? "Downloaded" : "\(downloaded) of \(titles.count) downloaded"
    }

    /// Under a size: whether it lasts, whether it plays from the device,
    /// what Automatic is now, and whether the file is lighter than it.
    private func detail(_ choice: QualityChoice, isChosen: Bool, downloaded: Int) -> String? {
        guard let level = choice.level else {
            if let here = here(downloaded) { return "\(here): the best version plays" }
            guard let file else { return "The setting for the network" }
            let setting = app.qualitySetting(on: file.remoteID)
            let converts = setting.conversion != nil && !setting.isAudioOnly
                && !setting.playsAsItIs(width: file.width, height: file.height, bitrate: file.bitrate)
            let note = converts ? picture?.shortNote.map { " · \($0)" } ?? "" : ""
            return "\(setting.label) on this network\(note)"
        }
        var parts: [String] = []
        if isChosen { parts.append(level.isAudioOnly ? "Until you choose another" : "Until you quit") }
        if let here = here(downloaded) {
            parts.append(here)
        } else if let file, level.playsAsItIs(width: file.width, height: file.height, bitrate: file.bitrate) {
            parts.append("The file is lighter: plays as it is")
        } else if level.conversion != nil, !level.isAudioOnly, let note = picture?.shortNote {
            parts.append(note)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// "Play At" in a poster's menu (Favourites, grids, rows): a film plays
/// itself, a show its next episode, when it can be played now.
struct PlayAtPosterMenu: View {
    @Environment(AppModel.self) private var app
    let item: CatalogItem

    var body: some View {
        switch item {
        case let .movie(entry):
            if entry.isPlayable {
                Menu("Play At") { PlayAtItems(entry) { app.play(entry) } }
            }
        case let .show(show):
            if let next = app.nextEpisode(in: show), next.episode.isPlayable {
                Menu("Play At") { PlayAtItems(next.episode) { app.play(next.episode, of: show) } }
            }
        }
    }
}

/// Beside a Play button while a size is chosen for the session: what it
/// is, and that holding Play changes it.
struct SessionQualityNote: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let level = app.sessionQuality.level {
            Label(
                level.isAudioOnly ? "Audio only until you choose another size" : "\(level.label) until you quit",
                systemImage: level.isAudioOnly ? "waveform" : "dial.medium"
            )
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Hold Play for another size, or Automatic")
        }
    }
}

extension View {
    /// `POTLUCK_PLAY_MENU=1`: shows a Play button's "Play At" choices in a
    /// popover, for pictures, since a menu cannot be opened from code. The
    /// TV's is pictured by holding Select (`scripts/tv-remote`).
    func playAtMenuForPictures(_ film: LibraryEntry, play: @escaping () -> Void) -> some View {
        #if DEBUG && !os(tvOS)
        modifier(PlayAtMenuForPictures(items: PlayAtItems(film, play: play)))
        #else
        self
        #endif
    }
}

#if DEBUG && !os(tvOS)
private struct PlayAtMenuForPictures: ViewModifier {
    let items: PlayAtItems
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .popover(isPresented: $isShown) {
                List { items }
                    .frame(minWidth: 320, minHeight: 480)
            }
            .task {
                guard AppModel.opensPlayMenu else { return }
                try? await Task.sleep(for: .seconds(1))
                isShown = true
            }
    }
}
#endif
