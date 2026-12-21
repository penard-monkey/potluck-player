// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes
import Testing

/// A server's Jellyfin version, as About & Licences shows it: asked at the
/// address in use, with no token.
@Suite struct ServerVersionTests {
    private static let identity = ClientIdentity(deviceName: "tests")

    private static func store(at address: RemoteAddress, serverID: String = "stub-server") -> (RemoteStore, RemoteID) {
        let credentials = InMemoryCredentialStore()
        let remote = Remote(
            address: address, serverID: serverID, serverName: "Stub", userID: "user1", username: "viewer", deviceID: "device"
        )
        credentials.save(Credential(remote: remote, token: "token-1"))
        return (RemoteStore(credentials: credentials, identity: identity), remote.id)
    }

    @Test func theVersionIsAskedWithNoToken() async throws {
        let server = StubServer("version") { key, _ in
            key == "http:8096/System/Info/Public" ? .ok(StubServer.serverInfo) : .json(404, "")
        }
        let (store, id) = Self.store(at: server.address())
        #expect(try await store.jellyfinVersion(of: id) == "10.11.5")
        #expect(server.recorded.count == 1)
        #expect(server.recorded.allSatisfy { !$0.authorization.contains("token-1") })
    }

    @Test func anotherServerAtTheAddressIsNotTakenForIt() async throws {
        let server = StubServer("version-other") { _, _ in .ok(StubServer.serverInfo) }
        let (store, id) = Self.store(at: server.address(), serverID: "another-server")
        await #expect(throws: RemoteError.differentServer(name: "Stub")) {
            try await store.jellyfinVersion(of: id)
        }
    }

    @Test func aServerThatSaysNoVersionHasNone() async throws {
        let server = StubServer("version-none") { _, _ in .ok(#"{"Id":"stub-server","ServerName":"Stub"}"#) }
        let (store, id) = Self.store(at: server.address())
        #expect(try await store.jellyfinVersion(of: id) == nil)
    }
}
