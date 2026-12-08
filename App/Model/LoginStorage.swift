// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes
import Security

/// Where this copy of the app keeps its logins, and whether it may use
/// iCloud. Both depend on how the app was signed: a team-signed build has the
/// Keychain and iCloud entitlements, an ad-hoc or unsigned build has neither.
enum LoginStorage: Equatable {
    /// The Keychain, synced through iCloud Keychain. The real thing.
    case iCloudKeychain
    /// A file on this device. Debug builds without the entitlements only.
    case deviceFile
    /// Nowhere: logins are gone when the app quits.
    case memory

    /// The store to use, found by trying the Keychain once.
    static func resolve(dataDirectory: URL) -> (LoginStorage, any CredentialStore) {
        let keychain = KeychainCredentialStore()
        do {
            _ = try keychain.all()
            return (.iCloudKeychain, keychain)
        } catch let error as KeychainCredentialStore.KeychainError where error.status == errSecMissingEntitlement {
            #if DEBUG
            return (.deviceFile, FileCredentialStore(file: dataDirectory.appending(path: "debug-logins.json")))
            #else
            return (.memory, InMemoryCredentialStore())
            #endif
        } catch {
            // The Keychain is there but could not be read just now (locked,
            // for one). Keep using it; reloading tries again.
            Log.app("Keychain could not be read at launch: \(error)")
            return (.iCloudKeychain, keychain)
        }
    }

    /// Whether this build may open the app's iCloud container. Opening it
    /// without the entitlement stops the app, so this is asked first.
    static func mayUseCloudKit(given storage: LoginStorage) -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil)
        return (services as? [String])?.contains("CloudKit") ?? false
        #else
        // iOS cannot read its own entitlements. A build that has the
        // Keychain group was signed with the app's entitlements file, which
        // holds the iCloud ones too.
        return storage == .iCloudKeychain
        #endif
    }
}

#if DEBUG
/// Keeps logins in a file, readable only by this user. For debug builds
/// signed without the Keychain entitlement (ad-hoc Mac builds), so the
/// remotes survive a relaunch while developing. Never used in a release
/// build.
final class FileCredentialStore: CredentialStore, @unchecked Sendable {
    private let file: URL
    private let lock = NSLock()

    init(file: URL) {
        self.file = file
    }

    func all() throws -> [Credential] {
        lock.withLock { read() }
    }

    func save(_ credential: Credential) throws {
        try lock.withLock {
            var credentials = read().filter { $0.remote.id != credential.remote.id }
            credentials.append(credential)
            try write(credentials)
        }
    }

    func remove(_ id: RemoteID) throws {
        try lock.withLock { try write(read().filter { $0.remote.id != id }) }
    }

    private func read() -> [Credential] {
        guard let data = try? Data(contentsOf: file),
              let credentials = try? JSONDecoder().decode([Credential].self, from: data)
        else { return [] }
        return credentials.sorted { $0.remote.id < $1.remote.id }
    }

    private func write(_ credentials: [Credential]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(credentials).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
#endif
