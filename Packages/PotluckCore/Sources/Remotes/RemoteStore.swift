// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// The profile's remotes: signing in, signing out, and a connection to each.
///
/// A profile has any number of remotes. Each is one account on one server,
/// and the account can be a different one on each server.
public actor RemoteStore {
    private let credentials: any CredentialStore
    private let identity: ClientIdentity
    private var saved: [RemoteID: Credential] = [:]
    private var connections: [RemoteID: RemoteConnection] = [:]
    private let changes = Broadcast<[Remote]>()

    public init(credentials: any CredentialStore, identity: ClientIdentity = .current) {
        self.credentials = credentials
        self.identity = identity
        for credential in (try? credentials.all()) ?? [] {
            saved[credential.remote.id] = credential
        }
    }

    /// The remotes, in a stable order.
    public var remotes: [Remote] {
        saved.values.map(\.remote).sorted { $0.id < $1.id }
    }

    public func remote(_ id: RemoteID) -> Remote? {
        saved[id]?.remote
    }

    /// The remotes now, then again each time one is added, changed or removed.
    public func updates() -> AsyncStream<[Remote]> {
        changes.stream(startingWith: remotes)
    }

    /// Reads the saved logins again. Call it when logins may have arrived
    /// from another device through iCloud Keychain.
    public func reload() throws {
        let latest = try credentials.all()
        let before = saved
        saved = Dictionary(latest.map { ($0.remote.id, $0) }) { _, new in new }
        for (id, credential) in before where saved[id] != credential {
            connections[id] = nil
        }
        if saved != before { changes.send(remotes) }
    }

    /// Signs in to a server and saves the login.
    ///
    /// Signing in again with the same account on the same server replaces
    /// that remote's token and address, which is how a remote that needs
    /// sign-in is repaired.
    @discardableResult
    public func signIn(
        host: String,
        port: Int,
        username: String,
        password: String,
        timeout: Duration = RemoteConnection.defaultTimeout
    ) async throws -> Remote {
        let address = RemoteAddress(host: host, port: port)
        // Keep the device ID when this looks like a sign-in to a remote the
        // profile already has, so the server sees the same device.
        let existing = saved.values.first {
            $0.remote.address == address && $0.remote.username.caseInsensitiveCompare(username) == .orderedSame
        }
        let credential = try await RemoteConnection.signIn(
            address: address,
            username: username,
            password: password,
            identity: identity,
            deviceID: existing?.remote.deviceID ?? UUID().uuidString,
            timeout: timeout
        )
        try credentials.save(credential)
        saved[credential.remote.id] = credential
        connections[credential.remote.id] = nil
        changes.send(remotes)
        return credential.remote
    }

    /// Removes a remote and its login, and asks the server to revoke the
    /// token. The server is asked once; when it cannot be reached the login
    /// is removed all the same.
    public func signOut(_ id: RemoteID) async throws {
        guard saved[id] != nil else { throw RemoteError.unknownRemote }
        let connection = try? connection(for: id)
        try credentials.remove(id)
        saved[id] = nil
        connections[id] = nil
        changes.send(remotes)
        try? await connection?.signOut(timeout: .seconds(5))
    }

    /// A connection to a remote, using its saved token.
    public func connection(for id: RemoteID) throws -> RemoteConnection {
        if let connection = connections[id] { return connection }
        guard let credential = saved[id] else { throw RemoteError.unknownRemote }
        let connection = try RemoteConnection(credential: credential, identity: identity)
        connections[id] = connection
        return connection
    }
}
