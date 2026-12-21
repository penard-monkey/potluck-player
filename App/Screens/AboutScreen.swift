// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import Remotes
import SwiftUI

/// About & Licences: the app's version and licence, and every library built
/// into it with its licence text and where its source is.
///
/// It goes inside a `NavigationStack`: the servers screen pushes it, and on
/// the Mac the app menu opens it in a sheet of its own (`AboutSheet`).
struct AboutScreen: View {
    @Environment(AppModel.self) private var app
    private let list = LicenceList.bundled
    @State private var versions: [RemoteID: JellyfinVersion] = [:]

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: AppVersion.text)
                if let app = list?.app {
                    ForEach(app.texts, id: \.self) { text in
                        NavigationLink(text.title) { LicenceTextScreen(text: text) }
                    }
                    Link(destination: app.source) {
                        Label("Potluck Player's Source Code", systemImage: "arrow.up.right.square")
                    }
                }
            } header: {
                Text("Potluck Player")
            } footer: {
                Text("Potluck Player is free software. You may use, change and share it under the terms of the Mozilla Public License 2.0.")
            }

            Section {
                LabeledContent("Playback engine", value: EngineInUse.text)
                ForEach(app.remotes) { remote in
                    LabeledContent(
                        app.serverName(remote.id),
                        value: versions[remote.id].text(health: app.health(of: remote.id))
                    )
                }
            } header: {
                Text("In Use")
            } footer: {
                Text("What plays your films, and the version of Jellyfin each of your servers runs.")
            }

            Section {
                ForEach(Acknowledgements.bundled) { project in
                    Link(destination: project.url) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project.name)
                                Text(project.line)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            .multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                        }
                    }
                }
            } header: {
                Text("Thanks")
            } footer: {
                Text("Potluck Player is built on the work of these projects and the people who give their time to them.")
            }

            if let list {
                section("Libraries", list.libraries(ofEngine: nil), footer: "Used to talk to your Jellyfin servers and to send feedback.")
                ForEach(Engine.available) { engine in
                    section(
                        "Playback: \(engine.displayName)",
                        list.libraries(ofEngine: engine),
                        footer: Self.lgplNote
                    )
                }
            } else {
                Section {
                    Text("The list of licences is missing from this copy of the app. It is in the app's source code.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        // Asked again whenever a server comes online or goes.
        .task(id: app.remotes.filter { app.health(of: $0.id).isOnline }.map(\.id)) {
            versions = await app.jellyfinVersions()
        }
        .navigationTitle("About & Licences")
        #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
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
                        LibraryLicenceScreen(library: library)
                    } label: {
                        LabeledContent {
                            Text(library.licence.shortLicenceName)
                        } label: {
                            Text(library.name)
                            Text(library.version)
                        }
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
private struct LibraryLicenceScreen: View {
    let library: LicenceList.Library

    var body: some View {
        Form {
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
                    NavigationLink(text.title) { LicenceTextScreen(text: text) }
                }
            }
            Section {
                link("Source Code of This Version", library.source)
                if let build = library.build {
                    link("How the Copy in the App Was Built", build)
                }
                link("Website", library.homepage)
            } header: {
                Text("Source")
            }
        }
        .formStyle(.grouped)
        .navigationTitle(library.name)
        #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func link(_ title: String, _ url: URL) -> some View {
        Link(destination: url) {
            LabeledContent {
                Image(systemName: "arrow.up.right.square")
            } label: {
                Text(title)
                Text(url.host() ?? url.absoluteString)
            }
        }
    }
}

/// A licence text, in full.
private struct LicenceTextScreen: View {
    let text: LicenceList.Text
    @State private var paragraphs: [String] = []

    var body: some View {
        ScrollView {
            // In paragraphs, laid out as they come into view: the longest
            // texts run to seventy thousand characters.
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(paragraphs.indices, id: \.self) { index in
                    Text(paragraphs[index])
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .navigationTitle(text.title)
        #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .task {
                if paragraphs.isEmpty {
                    paragraphs = text.body.components(separatedBy: "\n\n").filter { !$0.isEmpty }
                }
            }
    }
}

#if os(macOS)
/// About & Licences in a sheet of its own, for the Mac's app menu.
struct AboutSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AboutScreen()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 520)
    }
}
#endif

private extension String {
    /// A licence's short name without the "or later", for a list's rows.
    var shortLicenceName: String {
        components(separatedBy: " OR ").first?.replacingOccurrences(of: "-or-later", with: "") ?? self
    }
}
