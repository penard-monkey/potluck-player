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
    @AppStorage(EngineSetting.key) private var engineName = EngineSetting.current.rawValue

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
                    LabeledContent("Watch history") {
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
                    Text("Servers and their logins travel to your other devices through iCloud Keychain, and watch history through iCloud.")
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
                    Picker("Player", selection: $engineName) {
                        ForEach(PlayerEngine.available) { Text($0.displayName).tag($0.rawValue) }
                    }
                } header: {
                    Text("Playback")
                } footer: {
                    Text("The engine that plays the films. It applies from the next film you start.")
                }

                Section {
                    NavigationLink("About & Licences") { AboutScreen() }
                    // Hidden when there is nothing to send with: a debug
                    // build not pointed at a laptop's Orfis, or a release
                    // build before its keys exist (Feedback.swift).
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
            #if !os(macOS)
                // Opened straight away when asked for (a launch request).
                .navigationDestination(isPresented: $app.showsAbout) { AboutScreen() }
            #endif
            #if DEBUG
                .navigationDestination(isPresented: $app.showsFeedback) { FeedbackScreen() }
            #endif
                .confirmationDialog(
                    "Remove \(removing?.serverName ?? "this server")?",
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
struct SignInRequest: Hashable, Identifiable {
    let remote: Remote?
    var id: String { remote?.id.rawValue ?? "new" }
}

private struct ServerRow: View {
    let remote: Remote
    let health: RemoteHealth
    let signInAgain: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(health.color).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(remote.serverName)
                    .font(.body.weight(.medium))
                Text("\(remote.username) on \(remote.address.description)")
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

/// Adds a remote by address, port and login, or signs in again to one.
private struct SignInForm: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: SignInRequest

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
        Form {
            Section {
                TextField("Address", text: $host, prompt: Text("192.168.1.20"))
                    .plainEntry()
                TextField("Port", text: $port, prompt: Text("8096"))
                    .plainEntry(numeric: true)
            } header: {
                Text("Server")
            } footer: {
                Text("The server's IP address, on your network or on Tailscale.")
            }

            Section("Login") {
                TextField("Name", text: $username)
                    .plainEntry()
                    .textContentType(.username)
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .onSubmit(submit)
            }

            Section {
                Button(action: submit) {
                    HStack {
                        Text(request.remote == nil ? "Add Server" : "Sign In")
                        if isWorking { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(!canSubmit)
                .keyboardShortcut(.defaultAction)
            } footer: {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(request.remote == nil ? "Add a Server" : "Sign In Again")
        .onAppear {
            guard let remote = request.remote else { return }
            host = remote.address.host
            port = String(remote.address.port)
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
                problem = Self.describe(error, address: "\(host):\(portNumber)")
            }
        }
    }

    private static func describe(_ error: any Error, address: String) -> String {
        switch error {
        case RemoteError.unauthorized:
            "The server did not accept that name and password."
        case RemoteError.unreachable:
            "No answer from \(address). Check the address and port, and that the server is on."
        case RemoteError.invalidAddress:
            "That address cannot be used."
        case let RemoteError.server(status):
            "The server answered with an error (\(status))."
        case RemoteError.invalidResponse:
            "Something answered at \(address), but it does not look like a Jellyfin server."
        case is KeychainCredentialStore.KeychainError:
            "Signed in, but the login could not be saved to the Keychain."
        default:
            error.localizedDescription
        }
    }
}

private extension View {
    /// A field for addresses and names: no capitals, no corrections.
    func plainEntry(numeric: Bool = false) -> some View {
        #if os(macOS)
        autocorrectionDisabled()
        #else
        autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .keyboardType(numeric ? .numberPad : .URL)
        #endif
    }
}
