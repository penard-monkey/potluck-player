// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import SwiftUI

/// About & Licences on the TV: the app's version and licence, and every
/// library built into it with its licence text and where its source is.
///
/// An Apple TV has no browser, so addresses are shown to be read, not
/// opened. It goes inside a `NavigationStack`.
struct TVAboutScreen: View {
    private let list = LicenceList.bundled

    var body: some View {
        List {
            Section {
                LabeledContent("Version", value: AppVersion.text)
                if let app = list?.app {
                    ForEach(app.texts, id: \.self) { text in
                        NavigationLink(text.title) { TVLicenceTextScreen(text: text) }
                    }
                    LabeledContent("Source code", value: app.source.absoluteString)
                }
                LabeledContent("Privacy policy", value: PrivacyPolicy.url.absoluteString)
            } header: {
                Text("Potluck Player")
            } footer: {
                Text("Potluck Player is free software. You may use, change and share it under the terms of the Mozilla Public License 2.0.")
            }

            if let list {
                section("Libraries", list.libraries(ofEngine: nil), footer: "Used to talk to your Jellyfin servers.")
                ForEach(Engine.available) { engine in
                    section("Playback: \(engine.displayName)", list.libraries(ofEngine: engine), footer: Self.lgplNote)
                }
            } else {
                Section {
                    Text("The list of licences is missing from this copy of the app. It is in the app's source code.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("About & Licences")
    }

    /// What the LGPL asks the app to tell the person.
    private static let lgplNote = """
    Some of these libraries are under the GNU Lesser General Public License. You may change them and build \
    Potluck Player again with your own version: the app's source code has everything needed, and each \
    library's page says where its source is.
    """

    @ViewBuilder
    private func section(_ title: String, _ libraries: [LicenceList.Library], footer: String) -> some View {
        if !libraries.isEmpty {
            Section {
                ForEach(libraries) { library in
                    NavigationLink {
                        TVLibraryLicenceScreen(library: library)
                    } label: {
                        LabeledContent("\(library.name) \(library.version)", value: library.licence.shortLicenceName)
                    }
                }
            } header: {
                Text(title)
            } footer: {
                Text(footer)
            }
        }
    }
}

/// One library: its version and licence, where its source is, and its
/// licence texts.
private struct TVLibraryLicenceScreen: View {
    let library: LicenceList.Library

    var body: some View {
        List {
            Section {
                LabeledContent("Version", value: library.version)
                LabeledContent("Licence", value: library.licence)
                if let note = library.note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Licence") {
                ForEach(library.texts, id: \.self) { text in
                    NavigationLink(text.title) { TVLicenceTextScreen(text: text) }
                }
            }
            Section("Source") {
                address("Source code of this version", library.source)
                if let build = library.build {
                    address("How the copy in the app was built", build)
                }
                address("Website", library.homepage)
            }
        }
        .navigationTitle(library.name)
    }

    private func address(_ title: String, _ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Text(url.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        // In focus one at a time, so that the list scrolls to each.
        .focusable()
    }
}

/// A licence text, in full. Each paragraph takes the focus in turn, which
/// is how a TV scrolls through text.
private struct TVLicenceTextScreen: View {
    let text: LicenceList.Text
    @State private var paragraphs: [String] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(paragraphs.indices, id: \.self) { index in
                    TVParagraph(text: paragraphs[index])
                }
            }
            .frame(maxWidth: 1400)
        }
        .navigationTitle(text.title)
        .task {
            if paragraphs.isEmpty {
                paragraphs = text.body.components(separatedBy: "\n\n").filter { !$0.isEmpty }
            }
        }
    }
}

private struct TVParagraph: View {
    let text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        Text(text)
            .font(.caption2.monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.white.opacity(isFocused ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 12))
            .focusable()
            .focused($isFocused)
    }
}

private extension String {
    /// A licence's short name without the "or later", for a list's rows.
    var shortLicenceName: String {
        components(separatedBy: " OR ").first?.replacingOccurrences(of: "-or-later", with: "") ?? self
    }
}
