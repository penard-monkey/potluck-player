// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Security

/// A remote together with its token: what one saved login holds.
public struct Credential: Codable, Sendable, Hashable {
    public var remote: Remote
    public var token: String

    public init(remote: Remote, token: String) {
        self.remote = remote
        self.token = token
    }
}

/// Where the profile's logins are kept.
///
/// A login is the whole `Credential`: the token and the remote it belongs to
/// (address, account). They are saved as one item so that the list of remotes
/// and their tokens always arrive together on the person's other devices.
public protocol CredentialStore: Sendable {
    func all() throws -> [Credential]
    func save(_ credential: Credential) throws
    func remove(_ id: RemoteID) throws
}

/// Keeps logins in memory only. For tests and command-line tools.
public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var credentials: [RemoteID: Credential] = [:]

    public init() {}

    public func all() -> [Credential] {
        lock.withLock { credentials.values.sorted { $0.remote.id < $1.remote.id } }
    }

    public func save(_ credential: Credential) {
        lock.withLock { credentials[credential.remote.id] = credential }
    }

    public func remove(_ id: RemoteID) {
        lock.withLock { credentials[id] = nil }
    }
}

/// Keeps logins in the Keychain, synced through iCloud Keychain.
///
/// Each login is one generic-password item in the app's access group, marked
/// synchronizable. It needs the app's Keychain sharing entitlement, so it
/// works in the signed app and not in `swift test` or an ad-hoc build.
public struct KeychainCredentialStore: CredentialStore {
    /// The app's Keychain access group: team ID, then bundle ID.
    public static let appAccessGroup = "5C642HDKD6.com.penard.potluckplayer"

    public struct KeychainError: Error, Sendable, Equatable {
        public let status: OSStatus
    }

    private let service: String
    private let accessGroup: String

    public init(
        service: String = "com.penard.potluckplayer.remote",
        accessGroup: String = KeychainCredentialStore.appAccessGroup
    ) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private var baseQuery: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccessGroup: accessGroup,
            kSecAttrSynchronizable: true,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    public func all() throws -> [Credential] {
        var query = baseQuery
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnData] = true

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw KeychainError(status: status) }

        let items = (result as? [Data]) ?? []
        let decoder = JSONDecoder()
        // An item this version cannot read (written by a newer one) is left
        // alone rather than failing the whole list.
        return items
            .compactMap { try? decoder.decode(Credential.self, from: $0) }
            .sorted { $0.remote.id < $1.remote.id }
    }

    public func save(_ credential: Credential) throws {
        let data = try JSONEncoder().encode(credential)
        var query = baseQuery
        query[kSecAttrAccount] = credential.remote.id.rawValue

        let update: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrLabel: "Potluck Player: \(credential.remote.username) on \(credential.remote.serverName)",
        ]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            // A synced item must be readable after the first unlock on every
            // device, so it cannot be one of the "this device only" kinds.
            query[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
            query.merge(update) { _, new in new }
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func remove(_ id: RemoteID) throws {
        var query = baseQuery
        query[kSecAttrAccount] = id.rawValue
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }
}
