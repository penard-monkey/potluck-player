// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import HealthChecks
import OrfisKit
import PlayerKit
import Remotes
import SwiftUI

/// The profile's remotes: each one's state, adding one, signing in again and
/// removing one. Also says how iCloud is doing, since it carries the remotes
/// and the watch history to the person's other devices.
struct ServersScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var signIn: SignInRequest?
    @State private var removing: Remote?
    @State private var addresses: AddressesRequest?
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
        NavigationStack {
            Form {
                Section {
                    if app.remotes.isEmpty {
                        Text("No servers yet. Add one by its address and a login on it.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(app.remotes) { remote in
                        ServerRow(
                            remote: remote,
                            health: app.health(of: remote.id),
                            address: app.address(of: remote.id) ?? remote.firstAddress,
                            showAddresses: { addresses = AddressesRequest(id: remote.id) },
                            signInAgain: { signIn = SignInRequest(remote: remote) },
                            remove: { removing = remote }
                        )
                    }
                    Button {
                        signIn = SignInRequest(remote: nil)
                    } label: {
                        Label("Add a Server", systemImage: "plus")
                    }
                } header: {
                    Text("Servers")
                } footer: {
                    Text("Each server is a Jellyfin server and one account on it. Whatever that account can see is merged into the library.")
                }

                Section {
                    LabeledContent("Servers and logins", value: loginStorageText)
                    LabeledContent("Watch history and favourites") {
                        HStack(spacing: 8) {
                            Text(syncText)
                            if app.syncState == .syncing { ProgressView().controlSize(.small) }
                        }
                    }
                    if app.usesCloudKit {
                        Button("Sync Now") { Task { await app.syncHistory() } }
                            .disabled(app.syncState == .syncing)
                    }
                } header: {
                    Text("iCloud")
                } footer: {
                    Text("Servers and their logins travel to your other devices through iCloud Keychain, and watch history and favourites through iCloud.")
                }

                Section {
                    Button {
                        Task { await app.importHistoryAgain() }
                    } label: {
                        HStack {
                            Text("Import Watch History Again")
                            if app.isImportingHistory { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(app.isImportingHistory || app.remotes.isEmpty)
                    if let result = app.importResult {
                        Text(result)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Watch History")
                } footer: {
                    Text("What you watched on a server with its own apps is brought in when the server is added. It only fills gaps: what you watched here always wins, and nothing is written to the servers.")
                }

                Section {
                    NavigationLink {
                        LanguagesScreen()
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
                    .onChange(of: playerVolume) { _, volume in app.playback?.setVolume(volume) }
                    Toggle("Night Mode", isOn: $nightMode)
                        .onChange(of: nightMode) { _, isOn in app.playback?.setNightMode(isOn) }
                    Toggle("Audio Only", isOn: Binding(
                        get: { app.sessionQuality == .level(.audioOnly) },
                        set: { isOn in
                            app.chooseQuality(isOn ? .level(.audioOnly) : .automatic)
                            app.playback?.followQuality()
                        }
                    ))
                    // A release has one engine, and nothing to choose.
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
                        + " Audio only plays the sound alone, whatever the quality above."
                        + " You can change them while watching too: the volume, night mode and audio only then stay as you left them."
                        + (Engine.available.count > 1 ? " The player applies from the next film you start." : ""))
                }

                Section {
                    NavigationLink("About & Licences") { AboutScreen() }
                    Link(destination: PrivacyPolicy.url) {
                        LabeledContent {
                            Image(systemName: "arrow.up.right.square")
                        } label: {
                            Text("Privacy Policy")
                        }
                    }
                    // Hidden when there is nothing to send with: a debug
                    // build not pointed at a laptop's Orfis (Feedback.swift).
                    if Feedback.isAvailable {
                        NavigationLink("Send Feedback") { FeedbackScreen() }
                    }
                } footer: {
                    if Feedback.isAvailable {
                        Text("Goes to the people who make Potluck Player: your message, the app version and your device type. A bug report can also include the app's recent log, which you can read or leave out before sending.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Servers")
            #if !os(macOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
                .navigationDestination(item: $signIn) { request in
                    SignInForm(request: request)
                }
                .navigationDestination(item: $addresses) { request in
                    AddressesScreen(id: request.id)
                }
            #if !os(macOS)
                // Opened straight away when asked for (a launch request).
                .navigationDestination(isPresented: $app.showsAbout) { AboutScreen() }
            #endif
            #if DEBUG
                .navigationDestination(isPresented: $app.showsFeedback) { FeedbackScreen() }
                .onAppear {
                    if let id = app.showsAddressesOf {
                        app.showsAddressesOf = nil
                        addresses = AddressesRequest(id: id)
                    }
                    if let asked = app.addServerAtLaunch {
                        app.addServerAtLaunch = nil
                        signIn = SignInRequest(remote: nil, prefill: asked.text, quickConnect: asked.quickConnect)
                    }
                }
            #endif
                .confirmationDialog(
                    "Remove \(removing.map { app.serverName($0.id) } ?? "this server")?",
                    isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                    titleVisibility: .visible
                ) {
                    Button("Remove", role: .destructive) {
                        if let removing { Task { await app.remove(removing) } }
                        removing = nil
                    }
                } message: {
                    Text("Its films leave the library on all your devices. Watch history is kept.")
                }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 520)
        #endif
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

/// Orfis's own form: its Cancel and Close go back to the servers screen.
private struct FeedbackScreen: View {
    var body: some View {
        OrfisFeedbackView(title: "Send feedback about Potluck Player")
    }
}

/// What the sign-in form is for: a new remote (nil) or repairing one.
/// `prefill` goes in the address field as if pasted (a launch request), and
/// `quickConnect` starts Quick Connect at once.
struct SignInRequest: Hashable, Identifiable {
    let remote: Remote?
    var prefill: String?
    var quickConnect = false
    var id: String { remote?.id.rawValue ?? "new" }
}

/// Which remote's addresses to show.
struct AddressesRequest: Hashable, Identifiable {
    let id: RemoteID
}

private struct ServerRow: View {
    let remote: Remote
    let health: RemoteHealth
    /// The address in use.
    let address: RemoteAddress
    let showAddresses: () -> Void
    let signInAgain: () -> Void
    let remove: () -> Void

    private var addressText: String {
        let count = remote.addresses.count
        return count > 1 ? "\(address.description) · \(count) addresses" : address.description
    }

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(health.color).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(remote.displayName(at: address))
                    .font(.body.weight(.medium))
                Text("\(remote.username) on \(addressText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(health.summary)
                    .font(.caption)
                    .foregroundStyle(health == .needsSignIn ? .orange : .secondary)
            }
            Spacer()
            if health == .needsSignIn {
                Button("Sign In Again", action: signInAgain)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            Menu {
                Button("Addresses…", action: showAddresses)
                Button("Sign In Again…", action: signInAgain)
                Button("Remove…", role: .destructive, action: remove)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .accessibilityLabel("More")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 2)
    }
}

/// Adds a remote by address and login, or signs in again to one. The login
/// is a name and password, or Quick Connect when the server offers it: a
/// code approved in Jellyfin on another device.
private struct SignInForm: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: SignInRequest

    @State private var entry = AddressEntry()
    @State private var username = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var problem: String?
    /// Whether the server at the address offers Quick Connect, once asked.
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
        Form {
            AddressFields(entry: $entry, onSubmit: {})

            if let code {
                Section {
                    QuickConnectCode(code: code)
                    Button("Cancel", role: .cancel) { quickConnectRun = nil }
                } header: {
                    Text("Quick Connect")
                }
            } else {
                if offersQuickConnect || quickConnectRun != nil {
                    Section {
                        Button {
                            problem = nil
                            quickConnectRun = UUID()
                        } label: {
                            HStack {
                                Label("Sign In with Quick Connect", systemImage: "qrcode")
                                if quickConnectRun != nil { ProgressView().controlSize(.small) }
                            }
                        }
                        .disabled(entry.address == nil || quickConnectRun != nil)
                    } footer: {
                        Text("No password: approve a code in Jellyfin on another device where you are signed in.")
                    }
                }

                Section(offersQuickConnect ? "Or with a Password" : "Login") {
                    TextField("Name", text: $username)
                        .plainEntry()
                        .textContentType(.username)
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .onSubmit(submit)
                }
            }

            Section {
                if code == nil {
                    Button(action: submit) {
                        HStack {
                            Text(request.remote == nil ? "Add Server" : "Sign In")
                            if isWorking { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(!canSubmit)
                    .keyboardShortcut(.defaultAction)
                }
            } footer: {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                } else {
                    Text(request.remote == nil
                        ? "Signing in to a server you already have, at another address, adds that address to it."
                        : "Any of the server's addresses. A new one is added to the server.")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(request.remote == nil ? "Add a Server" : "Sign In Again")
        #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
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
        // Asks whether the server offers Quick Connect once the address has
        // stayed the same for a moment.
        .task(id: entry.address) {
            offersQuickConnect = false
            guard let address = entry.address else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            offersQuickConnect = await app.quickConnectEnabled(at: address)
        }
        // Runs while `quickConnectRun` is set, and stops when the form goes.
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

/// The address of a server: http or https, host, port and path. A whole
/// address pasted or typed in the host field is split into the others, and
/// the line under them says what it makes.
private struct AddressFields: View {
    @Binding var entry: AddressEntry
    var title = "Server"
    let onSubmit: () -> Void

    var body: some View {
        Section {
            Picker("Connection", selection: $entry.scheme) {
                Text("http").tag(RemoteAddress.Scheme.http)
                Text("https").tag(RemoteAddress.Scheme.https)
            }
            .pickerStyle(.segmented)
            TextField("Host", text: $entry.host, prompt: Text("192.168.1.20 or a web address"))
                .plainEntry()
                .onChange(of: entry.host) { old, new in
                    if AddressEntry.isPaste(from: old, to: new) { entry.split() }
                }
                .onSubmit {
                    entry.split()
                    onSubmit()
                }
            TextField("Port", text: Binding(get: { entry.port }, set: { entry.editPort($0) }),
                      prompt: Text(String(entry.scheme.defaultPort)))
                .plainEntry(numeric: true)
                .onSubmit(onSubmit)
            TextField("Path", text: $entry.path, prompt: Text("Optional, such as /jellyfin"))
                .plainEntry()
                .onSubmit(onSubmit)
        } header: {
            Text(title)
        } footer: {
            if let address = entry.address {
                Text("Connects to \(address.url?.absoluteString ?? address.description)")
            } else if let problem = entry.problem.flatMap(SignInProblem.describe) {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(entry.problem == .needsHTTPS ? .orange : .secondary)
            } else {
                Text("On your network or Tailscale, http with the server's address or name. On the internet, https. A whole address can be pasted in Host.")
            }
        }
    }
}

/// A Quick Connect code, large, with where to enter it.
private struct QuickConnectCode: View {
    let code: String

    var body: some View {
        VStack(spacing: 12) {
            Text(code)
                .font(.system(size: 44, weight: .semibold, design: .monospaced))
                .tracking(6)
                .textSelection(.enabled)
                .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
            Text(SignInProblem.quickConnectHelp)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for approval…")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

/// A remote's addresses: which one is in use, adding one, removing one.
private struct AddressesScreen: View {
    @Environment(AppModel.self) private var app
    let id: RemoteID

    @State private var entry = AddressEntry()
    @State private var isWorking = false
    @State private var problem: String?

    private var canAdd: Bool {
        entry.address != nil && !isWorking
    }

    var body: some View {
        Form {
            if let remote = app.remote(id) {
                let health = app.health(of: id)
                let inUse = app.address(of: id)
                Section {
                    ForEach(remote.addresses, id: \.self) { address in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(address.description)
                                Text(address.network.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if address == inUse, health.isOnline {
                                Label("In use", systemImage: "checkmark.circle.fill")
                                    .labelStyle(.titleAndIcon)
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            }
                            if remote.addresses.count > 1 {
                                Button(role: .destructive) {
                                    Task { try? await app.removeAddress(address, from: id) }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.red)
                                        .accessibilityLabel("Remove \(address.description)")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                } header: {
                    Text("Addresses")
                } footer: {
                    Text("The server is reached at whichever of these answers, on the local network whenever it can be, and otherwise at the fastest. \(health.summary).")
                }

                AddressFields(entry: $entry, title: "Add an Address", onSubmit: add)
                Section {
                    Button(action: add) {
                        HStack {
                            Text("Add Address")
                            if isWorking { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(!canAdd)
                } footer: {
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    } else {
                        Text("Another way to reach \(app.serverName(remote.id)), such as its Tailscale address or its https address on the internet. It is added once \(app.serverName(remote.id)) answers there.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(app.serverName(id))
        #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func add() {
        guard canAdd, let address = entry.address else { return }
        entry.split()
        isWorking = true
        problem = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.addAddress(address, to: id)
                entry = AddressEntry()
            } catch {
                problem = SignInProblem.describe(error, address: address.description)
            }
        }
    }
}

private extension View {
    #if !os(macOS)
    /// The iPad shows a number pad in a popover, and the first tap outside
    /// a popover only closes it: tapping the next field did nothing. Its
    /// whole keyboard, opened at the numbers, has no such thing.
    static var portKeyboard: UIKeyboardType {
        UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .numberPad
    }
    #endif

    /// A field for addresses and names: no capitals, no corrections.
    func plainEntry(numeric: Bool = false) -> some View {
        #if os(macOS)
        autocorrectionDisabled()
        #else
        autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .keyboardType(numeric ? Self.portKeyboard : .URL)
        #endif
    }
}
