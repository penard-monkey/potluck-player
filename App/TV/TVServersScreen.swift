// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import HealthChecks
import PlayerKit
import Remotes
import SwiftUI

/// The profile's servers on the TV: each one's state, signing in again,
/// removing one and adding one.
///
/// Typing an address and a password with a remote is slow, so the screen
/// says first that servers added on the person's other devices arrive by
/// themselves. Adding one here is still possible, and the TV offers the
/// keyboard of a nearby iPhone for it.
struct TVServersScreen: View {
    @Environment(AppModel.self) private var app
    @State private var signIn: TVSignInRequest?
    @State private var chosen: Remote?
    @AppStorage(EngineSetting.key) private var engineName = EngineSetting.current.rawValue
    @AppStorage(PlaybackSettings.languagesKey) private var languages = ""
    @AppStorage(PlaybackSettings.subtitlesKey) private var subtitleMode = PlaybackSettings.defaultSubtitles.rawValue

    private var languageNames: String {
        PlaybackSettings.languages(stored: languages).map { TrackLanguage.name(of: $0) }.formatted(.list(type: .and, width: .narrow))
    }

    var body: some View {
        @Bindable var app = app
        List {
            Section {
                ForEach(app.remotes) { remote in
                    Button {
                        chosen = remote
                    } label: {
                        TVServerRow(
                            remote: remote,
                            health: app.health(of: remote.id),
                            address: app.address(of: remote.id) ?? remote.firstAddress
                        )
                    }
                }
                Button {
                    signIn = TVSignInRequest(remote: nil)
                } label: {
                    Label("Add a Server", systemImage: "plus")
                }
            } header: {
                Text("Servers")
            } footer: {
                Text("""
                Servers you add in Potluck Player on your iPhone, iPad or Mac appear here by themselves, through \
                iCloud Keychain. Each is a Jellyfin server and one account on it; whatever that account can see is \
                merged into the library.
                """)
            }

            Section {
                LabeledContent("Servers and logins", value: loginStorageText)
                LabeledContent("Watch history and favourites", value: syncText)
                if app.usesCloudKit {
                    Button("Sync Now") { Task { await app.syncHistory() } }
                        .disabled(app.syncState == .syncing)
                }
            } header: {
                Text("iCloud")
            } footer: {
                Text("Watch history and favourites travel between your devices through iCloud.")
            }

            Section {
                Button(app.isImportingHistory ? "Importing…" : "Import Watch History Again") {
                    Task { await app.importHistoryAgain() }
                }
                .disabled(app.isImportingHistory || app.remotes.isEmpty)
                if let result = app.importResult {
                    Text(result)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Watch History")
            } footer: {
                Text("""
                What you watched on a server with its own apps is brought in when the server is added. It only \
                fills gaps: what you watched here always wins, and nothing is written to the servers.
                """)
            }

            Section {
                NavigationLink {
                    TVLanguagesScreen()
                } label: {
                    LabeledContent("Languages", value: languageNames)
                }
                Picker("Subtitles", selection: $subtitleMode) {
                    ForEach(TrackPreferences.Subtitles.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                }
                if Engine.available.count > 1 {
                    Picker("Player", selection: $engineName) {
                        ForEach(Engine.available) { Text($0.displayName).tag($0.rawValue) }
                    }
                }
            } header: {
                Text("Playback")
            } footer: {
                Text(PlaybackSettings.subtitles(stored: subtitleMode).explanation
                    + " You can still change the sound and subtitles while watching: swipe down."
                    + (Engine.available.count > 1 ? " The player applies from the next film you start." : ""))
            }

            Section {
                Button("About & Licences") { app.showsAbout = true }
            }
        }
        .confirmationDialog(
            chosen.map { app.serverName($0.id) } ?? "Server",
            isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
            titleVisibility: .visible,
            presenting: chosen
        ) { remote in
            Button("Sign In Again") { signIn = TVSignInRequest(remote: remote) }
            Button("Remove from the Library", role: .destructive) {
                Task { await app.remove(remote) }
            }
        } message: { remote in
            Text("""
            \(remote.username) on \(addressList(of: remote)). Removing it takes its films out of the library \
            on all your devices. Watch history is kept.
            """)
        }
        .sheet(item: $signIn) { request in
            TVSignInForm(request: request)
                .environment(app)
        }
        // The whole screen: licence texts are long.
        .fullScreenCover(isPresented: $app.showsAbout) {
            NavigationStack { TVAboutScreen() }
                .background(.background)
        }
    }

    /// Every address, the one in use marked, each with its kind of network.
    private func addressList(of remote: Remote) -> String {
        let inUse = app.health(of: remote.id).isOnline ? app.address(of: remote.id) : nil
        return remote.addresses
            .map { "\($0.description) (\($0.network.label.lowercased())\($0 == inUse ? ", in use" : ""))" }
            .formatted(.list(type: .and))
    }

    private var loginStorageText: String {
        switch app.loginStorage {
        case .iCloudKeychain: "iCloud Keychain"
        case .deviceFile: "This device only (debug build)"
        case .memory: "Not saved (unsigned build)"
        }
    }

    private var syncText: String {
        switch app.syncState {
        case let .unavailable(reason): reason
        case .waiting: "Waiting"
        case .syncing: "Syncing…"
        case let .synced(date): "Synced \(date.formattedAsAgo)"
        case let .failed(reason): "Failed: \(reason)"
        }
    }
}

/// What the sign-in form is for: a new remote (nil) or repairing one.
struct TVSignInRequest: Identifiable {
    let remote: Remote?
    var id: String { remote?.id.rawValue ?? "new" }
}

private struct TVServerRow: View {
    let remote: Remote
    let health: RemoteHealth
    /// The address in use.
    let address: RemoteAddress

    private var addressText: String {
        let count = remote.addresses.count
        guard count > 1 else { return address.description }
        return "\(address.description), \(address.network.label.lowercased()) · \(count) addresses"
    }

    var body: some View {
        HStack(spacing: 24) {
            Circle().fill(health.color).frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(remote.displayName(at: address))
                Text("\(remote.username) on \(addressText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(health.summary)
                .font(.callout)
                .foregroundStyle(health == .needsSignIn ? .orange : .secondary)
        }
    }
}

/// Adds a remote by address, port and login, or signs in again to one.
private struct TVSignInForm: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: TVSignInRequest

    @State private var host = ""
    @State private var port = "8096"
    @State private var username = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var problem: String?

    private var portNumber: Int? {
        Int(port.trimmingCharacters(in: .whitespaces)).flatMap { (1 ... 65535).contains($0) ? $0 : nil }
    }

    private var canSubmit: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && portNumber != nil
            && !username.trimmingCharacters(in: .whitespaces).isEmpty && !isWorking
    }

    var body: some View {
        VStack(spacing: 30) {
            Text(request.remote == nil ? "Add a Server" : "Sign In Again")
                .font(.title3.bold())
            Text(request.remote == nil
                ? "The server's address, on your network or on Tailscale, and a login on it. At another address of a server you have, it is added to that server."
                : "Any of the server's addresses. A new one is added to the server.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 30) {
                TextField("Address, such as 192.168.1.20", text: $host)
                    .keyboardType(.numbersAndPunctuation)
                TextField("Port", text: $port)
                    .keyboardType(.numberPad)
                    .frame(width: 260)
            }
            TextField("Name", text: $username)
                .textContentType(.username)
            SecureField("Password", text: $password)
                .textContentType(.password)
            Button(action: submit) {
                Text(isWorking ? "Signing In…" : request.remote == nil ? "Add Server" : "Sign In")
                    .frame(minWidth: 300)
            }
            .disabled(!canSubmit)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .frame(maxWidth: 1100)
        .padding(60)
        .onAppear {
            guard let remote = request.remote else { return }
            host = remote.firstAddress.host
            port = String(remote.firstAddress.port)
            username = remote.username
        }
    }

    private func submit() {
        guard canSubmit, let portNumber else { return }
        isWorking = true
        problem = nil
        let host = host.trimmingCharacters(in: .whitespaces)
        let username = username.trimmingCharacters(in: .whitespaces)
        Task {
            defer { isWorking = false }
            do {
                try await app.signIn(host: host, port: portNumber, username: username, password: password)
                dismiss()
            } catch {
                problem = SignInProblem.describe(error, address: "\(host):\(portNumber)")
            }
        }
    }
}
