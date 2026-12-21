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
    /// Connections by remote, then by address.
    private var connections: [RemoteID: [RemoteAddress: RemoteConnection]] = [:]
    /// The address each remote is used at, as the health checks chose it.
    /// A remote missing here is used at its first address.
    private var inUse: [RemoteID: RemoteAddress] = [:]
    private let changes = Broadcast<[Remote]>()
    private let addressChanges = Broadcast<[RemoteID: RemoteAddress]>()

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
        if saved != before {
            changes.send(remotes)
            forgetAddressesNoLongerSaved()
        }
    }

    // MARK: Signing in and out

    /// Signs in to a server and saves the login.
    ///
    /// A remote is the account on the server, whatever the address. Signing
    /// in again with the same account on the same server, at any address,
    /// replaces that remote's token, which is how a remote that needs sign-in
    /// is repaired; an address it did not have is added to it. Signing in at
    /// an address where another server answers makes another remote.
    @discardableResult
    public func signIn(
        address: RemoteAddress,
        username: String,
        password: String,
        timeout: Duration = RemoteConnection.defaultTimeout
    ) async throws -> Remote {
        guard !address.needsHTTPS else { throw RemoteError.needsHTTPS }
        // Keep the device ID of a remote the profile already has with this
        // account, so the server sees the same device and replaces its token.
        var deviceIDs: [String: String] = [:]
        for credential in saved.values
        where credential.remote.username.caseInsensitiveCompare(username) == .orderedSame {
            deviceIDs[credential.remote.serverID] = credential.remote.deviceID
        }
        let credential = try await RemoteConnection.signIn(
            address: address,
            username: username,
            password: password,
            identity: identity,
            deviceIDs: deviceIDs,
            timeout: timeout
        )
        return try saveSignIn(credential)
    }

    /// Signs in at a plain http address: `host:port`.
    @discardableResult
    public func signIn(
        host: String,
        port: Int,
        username: String,
        password: String,
        timeout: Duration = RemoteConnection.defaultTimeout
    ) async throws -> Remote {
        try await signIn(
            address: RemoteAddress(host: host, port: port), username: username, password: password, timeout: timeout
        )
    }

    /// Whether the server at an address offers Quick Connect. Asks with no
    /// token; false for plain http to the internet, which is not asked.
    public func quickConnectEnabled(at address: RemoteAddress, timeout: Duration = .seconds(5)) async throws -> Bool {
        guard !address.needsHTTPS else { return false }
        return try await RemoteConnection.quickConnectEnabled(at: address, identity: identity, timeout: timeout)
    }

    /// Asks the server at an address for a Quick Connect code, to sign in
    /// without a password. `remote`, when signing in to one again, keeps its
    /// device ID. Show the code, then call `finishQuickConnect`.
    public func startQuickConnect(
        at address: RemoteAddress,
        for remote: RemoteID? = nil,
        timeout: Duration = RemoteConnection.defaultTimeout
    ) async throws -> RemoteConnection.QuickConnectRequest {
        guard !address.needsHTTPS else { throw RemoteError.needsHTTPS }
        return try await RemoteConnection.startQuickConnect(
            at: address, identity: identity, deviceID: remote.flatMap { saved[$0]?.remote.deviceID }, timeout: timeout
        )
    }

    /// Waits for the code to be approved, then saves the login as a sign-in
    /// with a password would: the same account on a server the profile has
    /// is that remote, with the address added. See
    /// `RemoteConnection.waitForApproval` for what ends the wait.
    @discardableResult
    public func finishQuickConnect(
        _ request: RemoteConnection.QuickConnectRequest,
        interval: Duration = .seconds(3),
        expiresAfter: Duration = .seconds(10 * 60)
    ) async throws -> Remote {
        let credential = try await RemoteConnection.waitForApproval(
            of: request, identity: identity, interval: interval, expiresAfter: expiresAfter
        )
        return try saveSignIn(credential)
    }

    /// Saves a new login. One for a remote the profile has replaces its
    /// token and adds the address, keeping its other addresses.
    private func saveSignIn(_ new: Credential) throws -> Remote {
        var credential = new
        if let existing = saved[new.remote.id]?.remote {
            var addresses = existing.addresses
            if !addresses.contains(new.remote.firstAddress) { addresses.append(new.remote.firstAddress) }
            // The token belongs to the device it was issued to, which a
            // Quick Connect sign-in may give anew.
            credential.remote = Remote(
                addresses: addresses, serverID: existing.serverID, serverName: new.remote.serverName,
                userID: existing.userID, username: new.remote.username, deviceID: new.remote.deviceID
            )!
        }
        try save(credential)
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
        forgetAddressesNoLongerSaved()
        try? await connection?.signOut(timeout: .seconds(5))
    }

    // MARK: Addresses

    /// Adds an address to a remote, once the server there has answered as
    /// the remote's own server. The token is the server's, not the address's,
    /// so no sign-in is needed.
    ///
    /// Throws `RemoteError.differentServer` when another server answers.
    @discardableResult
    public func addAddress(
        _ address: RemoteAddress,
        to id: RemoteID,
        timeout: Duration = RemoteConnection.defaultTimeout
    ) async throws -> Remote {
        guard saved[id] != nil else { throw RemoteError.unknownRemote }
        let server = try await RemoteConnection.serverInfo(at: address, identity: identity, timeout: timeout)
        // The remote may have gone or changed while the server was asked.
        guard var credential = saved[id] else { throw RemoteError.unknownRemote }
        guard server.Id == credential.remote.serverID else {
            let name = server.ServerName.flatMap { Remote.isReadable($0) ? $0 : nil }
            throw RemoteError.differentServer(name: name ?? address.shortName)
        }
        guard credential.remote.add(address) else { return credential.remote }
        try save(credential)
        return credential.remote
    }

    /// Adds a plain http address, `host:port`, to a remote.
    @discardableResult
    public func addAddress(
        host: String,
        port: Int,
        to id: RemoteID,
        timeout: Duration = RemoteConnection.defaultTimeout
    ) async throws -> Remote {
        try await addAddress(RemoteAddress(host: host, port: port), to: id, timeout: timeout)
    }

    /// Removes one of a remote's addresses. Throws `RemoteError.lastAddress`
    /// for its only one.
    public func removeAddress(_ address: RemoteAddress, from id: RemoteID) throws {
        guard var credential = saved[id] else { throw RemoteError.unknownRemote }
        guard credential.remote.addresses.contains(address) else { return }
        guard credential.remote.remove(address) else { throw RemoteError.lastAddress }
        try save(credential)
    }

    /// The address a remote is used at now: the one the health checks
    /// chose, or its first before they have.
    public func currentAddress(of id: RemoteID) -> RemoteAddress? {
        guard let remote = saved[id]?.remote else { return nil }
        if let address = inUse[id], remote.addresses.contains(address) { return address }
        return remote.firstAddress
    }

    /// The Jellyfin version of a remote's server, asked at the address in
    /// use with no token (`/System/Info/Public`). Nil when the server does
    /// not say.
    ///
    /// Throws `RemoteError.differentServer` when another server answers there.
    public func jellyfinVersion(
        of id: RemoteID,
        timeout: Duration = .seconds(5)
    ) async throws -> String? {
        guard let remote = saved[id]?.remote, let address = currentAddress(of: id) else {
            throw RemoteError.unknownRemote
        }
        let server = try await RemoteConnection.serverInfo(at: address, identity: identity, timeout: timeout)
        guard server.Id == remote.serverID else {
            throw RemoteError.differentServer(name: server.ServerName ?? address.shortName)
        }
        return server.Version.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Every remote's address in use now.
    public var currentAddresses: [RemoteID: RemoteAddress] {
        Dictionary(uniqueKeysWithValues: saved.keys.compactMap { id in currentAddress(of: id).map { (id, $0) } })
    }

    /// The addresses in use now, then again each time one changes.
    public func addressUpdates() -> AsyncStream<[RemoteID: RemoteAddress]> {
        addressChanges.stream(startingWith: currentAddresses)
    }

    /// Uses a remote at one of its addresses from now on. The health checks
    /// call it when another address answers better.
    public func use(_ address: RemoteAddress, for id: RemoteID) {
        guard let remote = saved[id]?.remote, remote.addresses.contains(address) else { return }
        let before = currentAddress(of: id)
        inUse[id] = address
        if before != address { addressChanges.send(currentAddresses) }
    }

    // MARK: Connections

    /// A connection to a remote at the address in use, with its saved token.
    public func connection(for id: RemoteID) throws -> RemoteConnection {
        guard let address = currentAddress(of: id) else { throw RemoteError.unknownRemote }
        return try connection(for: id, at: address)
    }

    /// A connection to a remote at one of its addresses, in use or not. The
    /// health checks use it to try each one.
    public func connection(for id: RemoteID, at address: RemoteAddress) throws -> RemoteConnection {
        if let connection = connections[id]?[address] { return connection }
        guard let credential = saved[id] else { throw RemoteError.unknownRemote }
        guard credential.remote.addresses.contains(address) else { throw RemoteError.invalidAddress }
        let connection = try RemoteConnection(credential: credential, identity: identity, address: address)
        connections[id, default: [:]][address] = connection
        return connection
    }

    // MARK: Saving

    private func save(_ credential: Credential) throws {
        try credentials.save(credential)
        let id = credential.remote.id
        saved[id] = credential
        connections[id] = nil
        changes.send(remotes)
        forgetAddressesNoLongerSaved()
    }

    /// Drops a chosen address that is no longer one of its remote's, so the
    /// remote goes back to its first until the health checks choose again.
    private func forgetAddressesNoLongerSaved() {
        var changed = false
        for (id, address) in inUse where saved[id]?.remote.addresses.contains(address) != true {
            inUse[id] = nil
            changed = true
        }
        if changed { addressChanges.send(currentAddresses) }
    }
}
