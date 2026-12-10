// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import SwiftUI

/// The person's languages for sound and subtitles, in order. Until they
/// change them, the device's own languages.
struct LanguagesScreen: View {
    @AppStorage(PlaybackSettings.languagesKey) private var stored = ""

    private var languages: [String] { PlaybackSettings.languages(stored: stored) }

    var body: some View {
        Form {
            Section {
                ForEach(Array(languages.enumerated()), id: \.element) { index, code in
                    Text(TrackLanguage.name(of: code))
                        .contextMenu { rowActions(index) }
                        .deleteDisabled(languages.count < 2)
                }
                .onMove { from, to in
                    var list = languages
                    list.move(fromOffsets: from, toOffset: to)
                    save(list)
                }
                .onDelete { offsets in
                    var list = languages
                    list.remove(atOffsets: offsets)
                    save(list)
                }
                NavigationLink {
                    AddLanguageScreen { code in
                        save(languages.filter { $0 != code } + [code])
                    }
                } label: {
                    Label("Add a Language", systemImage: "plus")
                }
            } footer: {
                Text("""
                The sound is played in the first of these that a film has, and subtitles are chosen from them. \
                \(movingHint)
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
        .formStyle(.grouped)
        .navigationTitle("Languages")
        #if os(iOS)
            .toolbar { EditButton() }
        #endif
    }

    private var movingHint: String {
        #if os(macOS)
        "Drag a language to move it, or Control-click it."
        #else
        "Tap Edit to change the order, or touch and hold a language."
        #endif
    }

    @ViewBuilder
    private func rowActions(_ index: Int) -> some View {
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
private struct AddLanguageScreen: View {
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
