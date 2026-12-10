// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import SwiftUI

/// The person's languages on a TV: pressing one offers to move or remove
/// it, since a remote cannot drag.
struct TVLanguagesScreen: View {
    @AppStorage(PlaybackSettings.languagesKey) private var stored = ""
    @State private var chosen: Int?

    private var languages: [String] { PlaybackSettings.languages(stored: stored) }

    var body: some View {
        List {
            Section {
                ForEach(Array(languages.enumerated()), id: \.element) { index, code in
                    Button {
                        chosen = index
                    } label: {
                        LabeledContent(TrackLanguage.name(of: code), value: index == 0 ? "First" : "")
                    }
                }
                NavigationLink {
                    TVAddLanguageScreen { code in
                        save(languages.filter { $0 != code } + [code])
                    }
                } label: {
                    Label("Add a Language", systemImage: "plus")
                }
            } footer: {
                Text("""
                The sound is played in the first of these that a film has, and subtitles are chosen from them. \
                Press a language to move or remove it.
                """)
            }
            if !stored.isEmpty {
                Section {
                    Button("Use This Device's Languages") { stored = "" }
                } footer: {
                    Text(TrackPreferences.deviceLanguages().map { TrackLanguage.name(of: $0) }.formatted(.list(type: .and)))
                }
            }
        }
        .navigationTitle("Languages")
        .confirmationDialog(
            chosen.map { TrackLanguage.name(of: languages[$0]) } ?? "",
            isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
            titleVisibility: .visible,
            presenting: chosen
        ) { index in
            if index > 0 {
                Button("Move Up") { move(index, by: -1) }
            }
            if index < languages.count - 1 {
                Button("Move Down") { move(index, by: 1) }
            }
            if languages.count > 1 {
                Button("Remove", role: .destructive) {
                    var list = languages
                    list.remove(at: index)
                    save(list)
                }
            }
        }
    }

    private func move(_ index: Int, by step: Int) {
        var list = languages
        list.swapAt(index, index + step)
        save(list)
    }

    private func save(_ list: [String]) {
        stored = PlaybackSettings.stored(list)
    }
}

/// Every language, to add one.
private struct TVAddLanguageScreen: View {
    let add: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private static let all = PlaybackSettings.addableLanguages.map { ($0, TrackLanguage.name(of: $0)) }

    var body: some View {
        List(Self.all.filter { search.isEmpty || $0.1.localizedStandardContains(search) }, id: \.0) { code, name in
            Button(name) {
                add(code)
                dismiss()
            }
        }
        .searchable(text: $search)
        .navigationTitle("Add a Language")
    }
}
