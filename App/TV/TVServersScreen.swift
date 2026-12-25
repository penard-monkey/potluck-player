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
    @AppStorage(PlaybackSettings.qualityAtHomeKey) private var qualityAtHome = PlaybackSettings.defaultQualityAtHome.rawValue
    @AppStorage(PlaybackSettings.volumeKey) private var playerVolume = 100
    @AppStorage(PlaybackSettings.nightModeKey) private var nightMode = false
    @AppStorage(PlaybackSettings.qualityAwayKey) private var qualityAway = PlaybackSettings.defaultQualityAway.rawValue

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
                Picker("Quality at Home", selection: $qualityAtHome) {
                    ForEach(StreamLevel.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Quality Away", selection: $qualityAway) {
                    ForEach(StreamLevel.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Volume", selection: $playerVolume) {
                    ForEach(PlaybackSettings.volumes, id: \.self) { Text(PlaybackSettings.volumeTitle($0)).tag($0) }
                }
                Toggle("Night Mode", isOn: $nightMode)
                if Engine.available.count > 1 {
                    Picker("Player", selection: $engineName) {
                        ForEach(Engine.available) { Text($0.displayName).tag($0.rawValue) }
                    }
                }
            } header: {
                Text("Playback")
            } footer: {
                Text(PlaybackSettings.subtitles(stored: subtitleMode).explanation
                    + " Quality at home is for a server reached on your local network; away, over Tailscale or the internet."
                    + " Volume is the player's own, below this device's. Night mode evens out the sound: loud scenes come down, voices stay clear."
                    + " You can change them while watching too, with a swipe down: the volume, night mode and audio only then stay as you left them."
                    + (Engine.available.count > 1 ? " The player applies from the next film you start." : ""))
            }

            Section {
                Button("About & Licences") { app.showsAbout = true }
            } footer: {
                // No browser on the Apple TV: the address, to open elsewhere.
                Text("Privacy policy: \(PrivacyPolicy.url.absoluteString)")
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
        #if DEBUG
        .onAppear {
            if let asked = app.addServerAtLaunch {
                app.addServerAtLaunch = nil
                signIn = TVSignInRequest(remote: nil, prefill: asked.text, quickConnect: asked.quickConnect)
            }
        }
        #endif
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
/// `prefill` goes in the address field as if typed on a phone's keyboard (a
/// launch request), and `quickConnect` starts Quick Connect at once.
struct TVSignInRequest: Identifiable {
    let remote: Remote?
    var prefill: String?
    var quickConnect = false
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

/// Adds a remote by address and login, or signs in again to one.
///
/// Typing with a remote is slow, so when the server offers Quick Connect it
/// comes first: the TV shows a code, approved in Jellyfin on the person's
/// phone or computer, and no password is typed at all.
private struct TVSignInForm: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: TVSignInRequest

    @State private var entry = AddressEntry()
    @State private var username = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var problem: String?
    @State private var offersQuickConnect = false
    /// Set to start Quick Connect; nil stops it.
    @State private var quickConnectRun: UUID?
    @State private var code: String?
    /// The form is filled in once, though it may appear more than once.
    @State private var filledIn = false

    private var canSubmit: Bool {
        entry.address != nil && !username.trimmingCharacters(in: .whitespaces).isEmpty && !isWorking
            && quickConnectRun == nil
    }

    var body: some View {
        VStack(spacing: 30) {
            Text(request.remote == nil ? "Add a Server" : "Sign In Again")
                .font(.title3.bold())
            if let code {
                codeView(code)
            } else {
                form
            }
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
            guard !filledIn else { return }
            filledIn = true
            if let remote = request.remote {
                entry = AddressEntry(remote.firstAddress)
                username = remote.username
            } else if let text = request.prefill {
                entry.host = text
                entry.split()
                if request.quickConnect { quickConnectRun = UUID() }
            }
        }
        .task(id: entry.address) {
            offersQuickConnect = false
            guard let address = entry.address else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            offersQuickConnect = await app.quickConnectEnabled(at: address)
        }
        .task(id: quickConnectRun) {
            code = nil
            guard quickConnectRun != nil else { return }
            // A form that goes at once (SwiftUI may make one twice) never
            // asks for a code.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let address = entry.address else { return }
            do {
                let started = try await app.startQuickConnect(at: address, for: request.remote?.id)
                code = started.code
                #if DEBUG
                app.approveQuickConnectIfAsked(started)
                #endif
                try await app.finishQuickConnect(started)
                dismiss()
            } catch is CancellationError {
                // Stopped: the next run, or the form going, clears the code.
                return
            } catch {
                problem = SignInProblem.describe(error, address: address.description)
            }
            code = nil
            quickConnectRun = nil
        }
    }

    @ViewBuilder private var form: some View {
        Text(request.remote == nil
            ? "The server's address and a login on it: http on your network or Tailscale, https on the internet. At another address of a server you have, it is added to that server."
            : "Any of the server's addresses. A new one is added to the server.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 30) {
            Picker("Connection", selection: $entry.scheme) {
                Text("http").tag(RemoteAddress.Scheme.http)
                Text("https").tag(RemoteAddress.Scheme.https)
            }
            .pickerStyle(.segmented)
            .frame(width: 300)
            TextField("Address, such as 192.168.1.20", text: $entry.host)
                .keyboardType(.URL)
                .onChange(of: entry.host) { old, new in
                    if AddressEntry.isPaste(from: old, to: new) { entry.split() }
                }
                .onSubmit { entry.split() }
            TextField("Port", text: Binding(get: { entry.port }, set: { entry.editPort($0) }))
                .keyboardType(.numberPad)
                .frame(width: 200)
        }
        TextField("Path, if any, such as /jellyfin", text: $entry.path)
            .keyboardType(.URL)
        Group {
            if let address = entry.address {
                Text("Connects to \(address.url?.absoluteString ?? address.description)")
            } else if let text = entry.problem.flatMap(SignInProblem.describe) {
                Text(text)
                    .foregroundStyle(entry.problem == .needsHTTPS ? .orange : .secondary)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)

        if offersQuickConnect || quickConnectRun != nil {
            Button {
                problem = nil
                quickConnectRun = UUID()
            } label: {
                Label(quickConnectRun == nil ? "Sign In with Quick Connect" : "Asking for a Code…", systemImage: "qrcode")
                    .frame(minWidth: 600)
            }
            .disabled(entry.address == nil)
            Text("No typing: approve a code in Jellyfin on your phone or computer. Or sign in with a password:")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
    }

    private func codeView(_ code: String) -> some View {
        VStack(spacing: 30) {
            Text(code)
                .font(.system(size: 140, weight: .semibold, design: .monospaced))
                .tracking(20)
                .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
            Text(SignInProblem.quickConnectHelp)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                ProgressView()
                Text("Waiting for approval…")
                    .foregroundStyle(.secondary)
            }
            Button("Cancel", role: .cancel) { quickConnectRun = nil }
        }
    }

    private func submit() {
        guard canSubmit, let address = entry.address else { return }
        entry.split()
        isWorking = true
        problem = nil
        let username = username.trimmingCharacters(in: .whitespaces)
        Task {
            defer { isWorking = false }
            do {
                try await app.signIn(address: address, username: username, password: password)
                dismiss()
            } catch {
                problem = SignInProblem.describe(error, address: address.description)
            }
        }
    }
}
