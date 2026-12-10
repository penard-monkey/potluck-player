// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes
import Synchronization
import Testing

/// Signing in with Quick Connect, against a stand-in for the server's
/// endpoints: asking for a code, waiting for its approval, and the login.
@Suite struct QuickConnectTests {
    private static let identity = ClientIdentity(deviceName: "tests")

    /// A server with Quick Connect on that approves the code after
    /// `approveAfter` checks.
    private static func server(_ name: String, approveAfter: Int = 2, path: String = "") -> StubServer {
        let checks = Mutex(0)
        return StubServer(name) { key, request in
            switch key {
            case "http:8096\(path)/System/Info/Public": return .ok(StubServer.serverInfo)
            case "http:8096\(path)/QuickConnect/Enabled": return .ok("true")
            case "http:8096\(path)/QuickConnect/Initiate":
                return .ok(#"{"Code":"123456","Secret":"secret-1","Authenticated":false}"#)
            case "http:8096\(path)/QuickConnect/Connect":
                guard request.url.query()?.contains("secret=secret-1") == true else { return .json(404, "") }
                let count = checks.withLock { $0 += 1; return $0 }
                return .ok(#"{"Authenticated":\#(count > approveAfter)}"#)
            case "http:8096\(path)/Users/AuthenticateWithQuickConnect":
                let body = String(decoding: request.body, as: UTF8.self)
                guard body.contains("secret-1") else { return .json(400, "") }
                return .ok(#"{"AccessToken":"token-qc","User":{"Id":"user1","Name":"viewer"}}"#)
            default: return .json(404, "")
            }
        }
    }

    @Test func aCodeIsApprovedAndTheLoginSaved() async throws {
        let server = Self.server("qc-flow")
        let credentials = InMemoryCredentialStore()
        let store = RemoteStore(credentials: credentials, identity: Self.identity)

        #expect(try await RemoteConnection.quickConnectEnabled(at: server.address(), identity: Self.identity))
        let request = try await store.startQuickConnect(at: server.address())
        #expect(request.code == "123456")
        let remote = try await store.finishQuickConnect(request, interval: .milliseconds(10))

        #expect(remote.id == RemoteID(serverID: "stub-server", userID: "user1"))
        #expect(remote.username == "viewer")
        #expect(remote.addresses == [server.address()])
        #expect(credentials.all().first?.token == "token-qc")

        // From asking for the code on, every request carried the device the
        // token is for.
        let device = "DeviceId=\(request.deviceID)"
        let signedRequests = server.recorded.filter {
            $0.url.path().contains("QuickConnect") && !$0.url.path().hasSuffix("Enabled")
        }
        #expect(signedRequests.count >= 4)
        #expect(signedRequests.allSatisfy { $0.authorization.contains(device) })
        // The secret goes in the body, never in the login.
        #expect(server.recorded.filter { $0.url.path().hasSuffix("AuthenticateWithQuickConnect") }.count == 1)
    }

    @Test func aServerBehindAPathIsAskedThere() async throws {
        let server = Self.server("qc-path", approveAfter: 0, path: "/jellyfin")
        let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: Self.identity)
        let request = try await store.startQuickConnect(at: server.address(path: "/jellyfin"))
        let remote = try await store.finishQuickConnect(request, interval: .milliseconds(10))
        #expect(remote.firstAddress.path == "/jellyfin")
    }

    @Test func signingInAtANewAddressAddsItToTheRemote() async throws {
        let server = Self.server("qc-again", approveAfter: 0)
        let credentials = InMemoryCredentialStore()
        let lan = RemoteAddress(host: "192.168.1.20", port: 8096)
        credentials.save(Credential(
            remote: Remote(address: lan, serverID: "stub-server", serverName: "Stub", userID: "user1", username: "viewer", deviceID: "old-device"),
            token: "old-token"
        ))
        let store = RemoteStore(credentials: credentials, identity: Self.identity)
        let id = RemoteID(serverID: "stub-server", userID: "user1")

        let request = try await store.startQuickConnect(at: server.address(), for: id)
        #expect(request.deviceID == "old-device")
        let remote = try await store.finishQuickConnect(request, interval: .milliseconds(10))
        #expect(remote.addresses == [lan, server.address()])
        #expect(credentials.all().count == 1)
        #expect(credentials.all().first?.token == "token-qc")
    }

    @Test func aServerWithQuickConnectOffSaysSo() async throws {
        let server = StubServer("qc-off") { key, _ in
            switch key {
            case "http:8096/System/Info/Public": .ok(StubServer.serverInfo)
            case "http:8096/QuickConnect/Enabled": .ok("false")
            case "http:8096/QuickConnect/Initiate": .json(401, "")
            default: .json(404, "")
            }
        }
        #expect(try await !RemoteConnection.quickConnectEnabled(at: server.address(), identity: Self.identity))
        await #expect(throws: RemoteError.quickConnectDisabled) {
            try await RemoteConnection.startQuickConnect(at: server.address(), identity: Self.identity)
        }
    }

    @Test func aServerTooOldForQuickConnectHasItOff() async throws {
        let server = StubServer("qc-old") { _, _ in .json(404, "") }
        #expect(try await !RemoteConnection.quickConnectEnabled(at: server.address(), identity: Self.identity))
    }

    @Test func aCodeTheServerForgotHasExpired() async throws {
        let server = StubServer("qc-forgot") { key, _ in
            switch key {
            case "http:8096/System/Info/Public": .ok(StubServer.serverInfo)
            case "http:8096/QuickConnect/Initiate": .ok(#"{"Code":"1","Secret":"s"}"#)
            default: .json(404, "")
            }
        }
        let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: Self.identity)
        let request = try await store.startQuickConnect(at: server.address())
        await #expect(throws: RemoteError.quickConnectExpired) {
            try await store.finishQuickConnect(request, interval: .milliseconds(10))
        }
    }

    @Test func waitingStopsWhenTheTimeIsUp() async throws {
        let server = Self.server("qc-late", approveAfter: 1000)
        let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: Self.identity)
        let request = try await store.startQuickConnect(at: server.address())
        await #expect(throws: RemoteError.quickConnectExpired) {
            try await store.finishQuickConnect(request, interval: .milliseconds(10), expiresAfter: .milliseconds(100))
        }
    }

    @Test func leavingTheFormStopsTheChecks() async throws {
        let server = Self.server("qc-cancel", approveAfter: 1000)
        let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: Self.identity)
        let request = try await store.startQuickConnect(at: server.address())
        let waiting = Task { try await store.finishQuickConnect(request, interval: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        waiting.cancel()
        let result = await waiting.result
        #expect(throws: CancellationError.self) { try result.get() }
        let checks = server.recorded.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(server.recorded.count == checks)
        #expect(await store.remotes.isEmpty)
    }
}

/// What signing in says about an address that answers wrongly: the other
/// scheme, a certificate, something that is not Jellyfin, plain http to the
/// internet.
@Suite struct AddressProblemTests {
    private static let identity = ClientIdentity(deviceName: "tests")

    @Test func httpToAnHTTPSPortSaysToUseHTTPS() async throws {
        let server = StubServer("scheme-https") { key, _ in
            switch key {
            case "http:8920/System/Info/Public": .failure(.networkConnectionLost)
            case "https:8920/System/Info/Public": .ok(StubServer.serverInfo)
            default: .json(404, "")
            }
        }
        await #expect(throws: RemoteError.wrongScheme(expected: .https)) {
            try await RemoteConnection.serverInfo(at: server.address(.http, port: 8920), identity: Self.identity)
        }
        // A reverse proxy answers "400 Bad Request" instead.
        let proxy = StubServer("scheme-proxy") { key, _ in
            key.hasPrefix("http:") ? .json(400, "<html>plain HTTP sent to HTTPS port</html>")
                : .failure(.serverCertificateUntrusted)
        }
        await #expect(throws: RemoteError.wrongScheme(expected: .https)) {
            try await RemoteConnection.serverInfo(at: proxy.address(.http, port: 443), identity: Self.identity)
        }
    }

    @Test func httpsToAnHTTPPortSaysToUseHTTP() async throws {
        let server = StubServer("scheme-http") { key, _ in
            switch key {
            case "https:8096/System/Info/Public": .failure(.secureConnectionFailed)
            case "http:8096/System/Info/Public": .ok(StubServer.serverInfo)
            default: .json(404, "")
            }
        }
        await #expect(throws: RemoteError.wrongScheme(expected: .http)) {
            try await RemoteConnection.serverInfo(at: server.address(.https, port: 8096), identity: Self.identity)
        }
    }

    @Test func anUntrustedCertificateIsSaidPlainly() async throws {
        let server = StubServer("cert") { _, _ in .failure(.serverCertificateUntrusted) }
        await #expect(throws: RemoteError.untrustedCertificate) {
            try await RemoteConnection.serverInfo(at: server.address(.https), identity: Self.identity)
        }
        // Only https was asked: nothing is tried over plain http.
        #expect(server.recorded.allSatisfy { $0.url.scheme == "https" })
    }

    @Test func anotherWebSiteIsNotJellyfin() async throws {
        let server = StubServer("not-jellyfin") { key, _ in
            key.hasPrefix("http:") ? .ok("<html>router</html>") : .failure(.secureConnectionFailed)
        }
        await #expect(throws: RemoteError.notJellyfin) {
            try await RemoteConnection.serverInfo(at: server.address(), identity: Self.identity)
        }
        let missing = StubServer("no-path") { _, _ in .json(404, "Not found") }
        await #expect(throws: RemoteError.notJellyfin) {
            try await RemoteConnection.serverInfo(at: missing.address(), identity: Self.identity)
        }
    }

    @Test func nothingIsSentOverPlainHTTPToTheInternet() async throws {
        let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: Self.identity)
        let address = RemoteAddress(host: "jellyfin.example.com", port: 80)
        await #expect(throws: RemoteError.needsHTTPS) {
            try await store.signIn(address: address, username: "viewer", password: "x")
        }
        await #expect(throws: RemoteError.needsHTTPS) {
            try await store.startQuickConnect(at: address)
        }
        let remote = Remote(address: address, serverID: "s", serverName: "", userID: "u", username: "", deviceID: "d")
        #expect(throws: RemoteError.needsHTTPS) {
            try RemoteConnection(credential: Credential(remote: remote, token: "t"), identity: Self.identity)
        }
    }

    @Test func aPasswordSignInWorksOverHTTPSWithAPath() async throws {
        let server = StubServer("https-path") { key, _ in
            switch key {
            case "https:443/jellyfin/System/Info/Public": .ok(StubServer.serverInfo)
            case "https:443/jellyfin/Users/AuthenticateByName":
                .ok(#"{"AccessToken":"token-pw","User":{"Id":"user1","Name":"viewer"}}"#)
            default: .json(404, "")
            }
        }
        let store = RemoteStore(credentials: InMemoryCredentialStore(), identity: Self.identity)
        let address = server.address(.https, path: "/jellyfin")
        let remote = try await store.signIn(address: address, username: "viewer", password: "x")
        #expect(remote.addresses == [address])
        let connection = try await store.connection(for: remote.id)
        let stream = try #require(connection.directStreamURL(itemID: "item", mediaSourceID: nil))
        #expect(stream.absoluteString.hasPrefix("https://https-path.stub.local:443/jellyfin/Videos/item/stream"))
    }
}
