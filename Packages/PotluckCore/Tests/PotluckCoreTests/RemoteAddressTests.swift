// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import HealthChecks
import Remotes
import Testing

/// A login exactly as TestFlight build 10 writes it to iCloud Keychain, and
/// reads it: one `address`. Its types are copied from that build, with the
/// decoding the compiler wrote for them, so the tests below read new logins
/// the way that build does.
private enum Build10 {
    struct Address: Codable, Equatable {
        var host: String
        var port: Int
    }

    struct Remote: Codable, Equatable {
        let id: String
        var address: Address
        let serverID: String
        var serverName: String
        let userID: String
        var username: String
        let deviceID: String
    }

    struct Credential: Codable, Equatable {
        var remote: Remote
        var token: String
    }

    /// A login saved by build 10. Placeholder values: no real server.
    static let json = """
    {"remote":{"id":"server1-user1","address":{"host":"192.168.1.20","port":8096},\
    "serverID":"server1","serverName":"Living room","userID":"user1","username":"viewer",\
    "deviceID":"device-1"},"token":"token-1"}
    """
}

/// A login as TestFlight build 11 reads it: `address` and `otherAddresses`,
/// each a host and a port.
private enum Build11 {
    struct Remote: Codable, Equatable {
        let id: String
        var address: Build10.Address
        var otherAddresses: [Build10.Address]?
        let serverID: String
        var serverName: String
        let userID: String
        var username: String
        let deviceID: String
    }

    struct Credential: Codable, Equatable {
        var remote: Remote
        var token: String
    }
}

@Suite struct RemoteAddressTests {
    private static let lan = RemoteAddress(host: "192.168.1.20", port: 8096)
    private static let tailscale = RemoteAddress(host: "100.101.102.103", port: 8096)
    private static let name = RemoteAddress(host: "media.local", port: 8096)

    private static func remote(_ addresses: [RemoteAddress]) -> Remote {
        Remote(
            addresses: addresses, serverID: "server1", serverName: "Living room",
            userID: "user1", username: "viewer", deviceID: "device-1"
        )!
    }

    // MARK: Kinds of address

    @Test(arguments: [
        "127.0.0.1", "localhost", "media.local", "media.local.", "media", "10.0.0.5", "172.16.0.1", "172.31.255.1",
        "192.168.1.20", "169.254.3.4", "::1", "[::1]", "fe80::1", "fe80::1%en0", "fd12:3456::1",
    ])
    func localAddresses(_ host: String) {
        #expect(RemoteAddress(host: host, port: 8096).network == .local)
    }

    @Test(arguments: ["100.64.0.1", "100.127.255.254", "media.tail1234.ts.net", "MEDIA.TAIL1234.TS.NET", "fd7a:115c:a1e0::1"])
    func tailscaleAddresses(_ host: String) {
        #expect(RemoteAddress(host: host, port: 8096).network == .tailscale)
    }

    @Test(arguments: ["8.8.8.8", "172.32.0.1", "100.128.0.1", "100.63.0.1", "jellyfin.example.org", "2001:db8::1", "1.2.3"])
    func otherAddresses(_ host: String) {
        #expect(RemoteAddress(host: host, port: 8096).network == .other)
    }

    // MARK: A remote's addresses

    @Test func aRemoteAddsAndRemovesAddressesButKeepsOne() {
        var remote = Self.remote([Self.lan])
        let addedNew = remote.add(Self.tailscale)
        let addedAgain = remote.add(Self.lan)
        #expect(addedNew && !addedAgain)
        #expect(remote.addresses == [Self.lan, Self.tailscale])
        let removedFirst = remote.remove(Self.lan)
        #expect(removedFirst)
        #expect(remote.firstAddress == Self.tailscale)
        let removedLast = remote.remove(Self.tailscale)
        #expect(!removedLast)
        #expect(remote.addresses == [Self.tailscale])
        #expect(Remote(addresses: [], serverID: "s", serverName: "", userID: "u", username: "", deviceID: "d") == nil)
    }

    // MARK: A server's name

    @Test(arguments: ["Living room", "nas", "Media 2", "cafe", "deadbeefcafe", ""])
    func aNameIsReadableUnlessItIsAnID(_ name: String) {
        // "deadbeefcafe" has no number, so it could be a word; "" is not readable.
        #expect(Remote.isReadable(name) == !name.isEmpty)
    }

    @Test(arguments: ["763d4ee7d9f0", "54aee63c2f2c47eea0b8eb6061d7c2f7", "54AEE63C-2F2C-47EE-A0B8-EB6061D7C2F7", "  3ee6d251559a "])
    func anIDIsNotReadable(_ name: String) {
        #expect(!Remote.isReadable(name))
    }

    @Test func aServerNamedByAnIDIsShownByTheAddressInUse() {
        var remote = Self.remote([Self.lan, Self.tailscale])
        remote.serverName = "763d4ee7d9f0"
        #expect(remote.displayName() == "192.168.1.20")
        #expect(remote.displayName(at: Self.tailscale) == "100.101.102.103")
        #expect(remote.displayName(at: RemoteAddress(host: "nas.tail1234.ts.net", port: 8096)) == "nas")
        #expect(remote.displayName(at: RemoteAddress(host: "127.0.0.1", port: 8196)) == "127.0.0.1:8196")
        #expect(remote.displayName(at: RemoteAddress(host: "[fd7a:115c:a1e0::1]", port: 8096)) == "fd7a:115c:a1e0::1")
        remote.serverName = "Living room"
        #expect(remote.displayName(at: Self.tailscale) == "Living room")
    }

    // MARK: Logins shared with build 10

    @Test func aLoginWrittenByBuild10IsReadWithOneAddress() throws {
        let credential = try JSONDecoder().decode(Credential.self, from: Data(Build10.json.utf8))
        #expect(credential.remote.addresses == [Self.lan])
        #expect(credential.remote.id == RemoteID(serverID: "server1", userID: "user1"))
        #expect(credential.remote.username == "viewer")
        #expect(credential.remote.deviceID == "device-1")
        #expect(credential.token == "token-1")
    }

    @Test func aLoginWithOneAddressIsWrittenAsBuild10WroteIt() throws {
        let credential = try JSONDecoder().decode(Credential.self, from: Data(Build10.json.utf8))
        let written = try JSONEncoder().encode(credential)
        let object = try #require(JSONSerialization.jsonObject(with: written) as? [String: Any])
        let remote = try #require(object["remote"] as? [String: Any])
        #expect(remote["otherAddresses"] == nil)
        #expect(Set(remote.keys) == ["id", "address", "serverID", "serverName", "userID", "username", "deviceID"])
        #expect(try JSONDecoder().decode(Build10.Credential.self, from: written)
            == JSONDecoder().decode(Build10.Credential.self, from: Data(Build10.json.utf8)))
    }

    @Test func aLoginWithSeveralAddressesIsReadByBuild10AtItsFirst() throws {
        let credential = Credential(remote: Self.remote([Self.lan, Self.tailscale, Self.name]), token: "token-1")
        let written = try JSONEncoder().encode(credential)

        let old = try JSONDecoder().decode(Build10.Credential.self, from: written)
        #expect(old.remote.address == Build10.Address(host: "192.168.1.20", port: 8096))
        #expect(old.remote.id == "server1-user1")
        #expect(old.token == "token-1")

        let new = try JSONDecoder().decode(Credential.self, from: written)
        #expect(new == credential)
    }

    @Test func build10ReSavingALoginLeavesItsFirstAddress() throws {
        // Build 10 knows nothing of the other addresses: signing in again
        // there writes the login back without them.
        let written = try JSONEncoder().encode(Credential(remote: Self.remote([Self.lan, Self.tailscale]), token: "t"))
        let old = try JSONDecoder().decode(Build10.Credential.self, from: written)
        let rewritten = try JSONEncoder().encode(old)
        #expect(try JSONDecoder().decode(Credential.self, from: rewritten).remote.addresses == [Self.lan])
    }

    // MARK: Schemes and paths, shared with builds 10 and 11

    private static let https = RemoteAddress(scheme: .https, host: "jellyfin.example.com", port: 443)
    private static let proxied = RemoteAddress(host: "media.local", port: 8096, path: "/jellyfin")

    @Test func anHTTPSOnlyLoginShowsOlderBuildsAPlaceholderTheyCannotReach() throws {
        let credential = Credential(remote: Self.remote([Self.https]), token: "token-1")
        let written = try JSONEncoder().encode(credential)

        let build10 = try JSONDecoder().decode(Build10.Credential.self, from: written)
        let build11 = try JSONDecoder().decode(Build11.Credential.self, from: written)
        let placeholder = Build10.Address(host: Remote.placeholder.host, port: Remote.placeholder.port)
        #expect(build10.remote.address == placeholder)
        #expect(build11.remote.address == placeholder && build11.remote.otherAddresses == nil)
        #expect(build10.token == "token-1" && build10.remote.id == "server1-user1")
        // The placeholder is not on any network an older build sends plain
        // http to: App Transport Security stops it there, and it never
        // resolves.
        #expect(Remote.placeholder.network == .other && Remote.placeholder.host.hasSuffix(".invalid"))

        #expect(try JSONDecoder().decode(Credential.self, from: written) == credential)
    }

    @Test func olderBuildsSeeOnlyThePlainHTTPAddresses() throws {
        let credential = Credential(remote: Self.remote([Self.https, Self.lan, Self.proxied, Self.tailscale]), token: "t")
        let written = try JSONEncoder().encode(credential)

        let build10 = try JSONDecoder().decode(Build10.Credential.self, from: written)
        #expect(build10.remote.address == Build10.Address(host: "192.168.1.20", port: 8096))
        let build11 = try JSONDecoder().decode(Build11.Credential.self, from: written)
        #expect(build11.remote.otherAddresses == [Build10.Address(host: "100.101.102.103", port: 8096)])

        let new = try JSONDecoder().decode(Credential.self, from: written)
        #expect(new.remote.addresses == [Self.https, Self.lan, Self.proxied, Self.tailscale])
        #expect(new.remote.addresses[2].path == "/jellyfin")
    }

    @Test func aLoginOfPlainHTTPAddressesIsWrittenAsBuild11WroteIt() throws {
        let written = try JSONEncoder().encode(Credential(remote: Self.remote([Self.lan, Self.tailscale]), token: "t"))
        let object = try #require(JSONSerialization.jsonObject(with: written) as? [String: Any])
        let remote = try #require(object["remote"] as? [String: Any])
        #expect(remote["addressList"] == nil)
        let address = try #require(remote["address"] as? [String: Any])
        #expect(Set(address.keys) == ["host", "port"])
    }

    @Test func build11ReSavingALoginKeepsWhatItKnew() throws {
        // Build 11 writes back the plain http addresses only.
        let mixed = try JSONEncoder().encode(Credential(remote: Self.remote([Self.https, Self.lan]), token: "t"))
        let rewritten = try JSONEncoder().encode(JSONDecoder().decode(Build11.Credential.self, from: mixed))
        #expect(try JSONDecoder().decode(Credential.self, from: rewritten).remote.addresses == [Self.lan])

        // With none it could use, the placeholder comes back, and stays the
        // remote's only address: offline, but still listed.
        let httpsOnly = try JSONEncoder().encode(Credential(remote: Self.remote([Self.https]), token: "t"))
        let rewrittenOnly = try JSONEncoder().encode(JSONDecoder().decode(Build11.Credential.self, from: httpsOnly))
        #expect(try JSONDecoder().decode(Credential.self, from: rewrittenOnly).remote.addresses == [Remote.placeholder])
    }

    @Test func anAddressWithNoSchemeIsHTTP() throws {
        let address = try JSONDecoder().decode(RemoteAddress.self, from: Data(#"{"host":"media.local","port":8096}"#.utf8))
        #expect(address == RemoteAddress(scheme: .http, host: "media.local", port: 8096, path: ""))
        let https = try JSONDecoder().decode(
            RemoteAddress.self, from: Data(#"{"host":"a.example.com","port":8920,"scheme":"https","path":"/jf"}"#.utf8)
        )
        #expect(https == RemoteAddress(scheme: .https, host: "a.example.com", port: 8920, path: "/jf"))
    }

    @Test func urlsAndNamesCarryTheSchemeAndPath() {
        #expect(Self.https.url?.absoluteString == "https://jellyfin.example.com:443")
        #expect(Self.proxied.url?.absoluteString == "http://media.local:8096/jellyfin")
        #expect(RemoteAddress(host: "fd7a:115c:a1e0::1", port: 8096).url?.absoluteString == "http://[fd7a:115c:a1e0::1]:8096")
        #expect(Self.https.description == "https://jellyfin.example.com")
        #expect(RemoteAddress(scheme: .https, host: "a.example.com", port: 8920, path: "jf/").description == "https://a.example.com:8920/jf")
        #expect(Self.proxied.description == "media.local:8096/jellyfin")
        #expect(Self.lan.description == "192.168.1.20:8096")
        #expect(Self.https.shortName == "jellyfin")
        #expect(RemoteAddress(scheme: .https, host: "nas.tail1234.ts.net", port: 8920).shortName == "nas:8920")
    }

    @Test func httpsOnTheInternetIsOtherAndHTTPThereIsRefused() {
        #expect(Self.https.network == .other && !Self.https.needsHTTPS)
        #expect(RemoteAddress(host: "jellyfin.example.com", port: 80).needsHTTPS)
        #expect(RemoteAddress(scheme: .https, host: "nas.tail1234.ts.net", port: 443).network == .tailscale)
        #expect(!Self.lan.needsHTTPS && !Self.tailscale.needsHTTPS && !Self.proxied.needsHTTPS)
    }

    @Test func theSameServerAtTwoSchemesIsOneRemoteWithTwoAddresses() {
        var remote = Self.remote([Self.name])
        let https = RemoteAddress(scheme: .https, host: "media.local", port: 8920)
        let added = remote.add(https)
        #expect(added)
        #expect(remote.addresses == [Self.name, https])
        #expect(remote.id == RemoteID(serverID: "server1", userID: "user1"))
    }

    @Test func theLocalNetworkStillWinsOverHTTPS() {
        let chosen = HealthMonitor.choose(from: [
            (Self.https, .answered(in: .milliseconds(5)), 0),
            (Self.lan, .answered(in: .milliseconds(40)), 1),
        ])
        #expect(chosen?.address == Self.lan)
    }

    // MARK: The store

    @Test func theStoreAddsAndRemovesAddressesAndKeepsTheOneInUse() async throws {
        let credentials = InMemoryCredentialStore()
        credentials.save(Credential(remote: Self.remote([Self.lan, Self.tailscale]), token: "t"))
        let store = RemoteStore(credentials: credentials, identity: ClientIdentity(deviceName: "tests"))
        let id = RemoteID(serverID: "server1", userID: "user1")

        #expect(await store.currentAddress(of: id) == Self.lan)
        await store.use(Self.tailscale, for: id)
        #expect(await store.currentAddress(of: id) == Self.tailscale)
        #expect(try await store.connection(for: id).address == Self.tailscale)
        // An address the remote does not have is not used.
        await store.use(Self.name, for: id)
        #expect(await store.currentAddress(of: id) == Self.tailscale)

        // Removing the address in use goes back to the first.
        try await store.removeAddress(Self.tailscale, from: id)
        #expect(await store.currentAddress(of: id) == Self.lan)
        #expect(credentials.all().first?.remote.addresses == [Self.lan])
        await #expect(throws: RemoteError.lastAddress) { try await store.removeAddress(Self.lan, from: id) }
    }

    @Test func reloadingKeepsTheOneInUseUnlessItWasRemovedElsewhere() async throws {
        let credentials = InMemoryCredentialStore()
        credentials.save(Credential(remote: Self.remote([Self.lan, Self.tailscale]), token: "t"))
        let store = RemoteStore(credentials: credentials, identity: ClientIdentity(deviceName: "tests"))
        let id = RemoteID(serverID: "server1", userID: "user1")
        await store.use(Self.tailscale, for: id)

        // Another device (or build 10) saved the login with one address.
        credentials.save(Credential(remote: Self.remote([Self.lan]), token: "t2"))
        try await store.reload()
        #expect(await store.currentAddress(of: id) == Self.lan)
        #expect(await store.remote(id)?.addresses == [Self.lan])
    }

    // MARK: Choosing an address

    @Test func theLocalNetworkIsChosenOverAFasterAddress() {
        let chosen = HealthMonitor.choose(from: [
            (Self.tailscale, .answered(in: .milliseconds(5)), 0),
            (Self.lan, .answered(in: .milliseconds(40)), 1),
        ])
        #expect(chosen?.address == Self.lan)
    }

    @Test func amongTheSameKindTheFastestIsChosen() {
        let chosen = HealthMonitor.choose(from: [
            (Self.name, .answered(in: .milliseconds(30)), 0),
            (Self.lan, .answered(in: .milliseconds(10)), 1),
            (Self.tailscale, .noAnswer, 2),
        ])
        #expect(chosen?.address == Self.lan)
    }

    @Test func anAnswerIsChosenOverARefusedTokenAndNothingOverNoAnswer() {
        let chosen = HealthMonitor.choose(from: [
            (Self.lan, .refusedToken, 0),
            (Self.tailscale, .answered(in: .milliseconds(30)), 1),
        ])
        #expect(chosen?.address == Self.tailscale)
        #expect(HealthMonitor.choose(from: [(Self.lan, .noAnswer, 0)]) == nil)
    }
}

/// Answers checks per address, in place of real servers, and counts them.
private final class FakeAddresses: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [RemoteAddress: ProbeResult] = [:]
    private var probed: [RemoteAddress] = []
    private var used: [RemoteAddress] = []
    let id = RemoteID(rawValue: "server1-user1")
    let addresses: [RemoteAddress]

    init(_ addresses: [RemoteAddress]) {
        self.addresses = addresses
    }

    func set(_ address: RemoteAddress, _ result: ProbeResult) {
        lock.withLock { results[address] = result }
    }

    /// The addresses probed since the last call, and clears them.
    func takeProbed() -> Set<RemoteAddress> {
        lock.withLock {
            defer { probed = [] }
            return Set(probed)
        }
    }

    var lastUsed: RemoteAddress? { lock.withLock { used.last } }

    func monitor(recheck: Duration = .seconds(60)) -> HealthMonitor {
        HealthMonitor(
            settings: .init(addressRecheckInterval: recheck),
            remoteAddresses: { [id, addresses] in [id: addresses] },
            probe: { _, address in
                self.lock.withLock {
                    self.probed.append(address)
                    return self.results[address] ?? .noAnswer
                }
            },
            use: { _, address in self.lock.withLock { self.used.append(address) } }
        )
    }
}

@Suite struct AddressFallbackTests {
    private static let lan = RemoteAddress(host: "192.168.1.20", port: 8096)
    private static let name = RemoteAddress(host: "media.local", port: 8096)
    private static let tailscale = RemoteAddress(host: "100.101.102.103", port: 8096)

    @Test func everyAddressIsTriedFirstAndTheLocalOneUsed() async {
        let fake = FakeAddresses([Self.tailscale, Self.lan])
        fake.set(Self.tailscale, .answered(in: .milliseconds(5)))
        fake.set(Self.lan, .answered(in: .milliseconds(20)))
        let monitor = fake.monitor()

        await monitor.checkAll()
        #expect(fake.takeProbed() == [Self.tailscale, Self.lan])
        #expect(await monitor.address(of: fake.id) == Self.lan)
        #expect(fake.lastUsed == Self.lan)
        #expect(await monitor.health(of: fake.id) == .online(responseTime: .milliseconds(20)))

        // While it answers, only the one in use is checked.
        await monitor.checkAll()
        #expect(fake.takeProbed() == [Self.lan])
    }

    @Test func whenTheAddressInUseStopsTheNextIsTriedBeforeReconnecting() async {
        let fake = FakeAddresses([Self.name, Self.tailscale])
        fake.set(Self.name, .answered(in: .milliseconds(10)))
        fake.set(Self.tailscale, .answered(in: .milliseconds(60)))
        let monitor = fake.monitor()
        await monitor.checkAll()
        #expect(await monitor.address(of: fake.id) == Self.name)
        _ = fake.takeProbed()

        // Away from home: the name on the local network goes.
        fake.set(Self.name, .noAnswer)
        await monitor.checkAll()
        #expect(await monitor.health(of: fake.id) == .online(responseTime: .milliseconds(60)))
        #expect(await monitor.address(of: fake.id) == Self.tailscale)
        #expect(fake.lastUsed == Self.tailscale)

        // Both gone: reconnecting (offline only after the grace window), and
        // the next check tries both at once.
        fake.set(Self.tailscale, .noAnswer)
        await monitor.checkAll()
        guard case .reconnecting = await monitor.health(of: fake.id) else {
            Issue.record("should be reconnecting")
            return
        }
        #expect(await monitor.address(of: fake.id) == nil)
        _ = fake.takeProbed()
        fake.set(Self.tailscale, .answered(in: .milliseconds(50)))
        await monitor.checkAll()
        #expect(fake.takeProbed() == [Self.name, Self.tailscale])
        #expect(await monitor.address(of: fake.id) == Self.tailscale)
    }

    @Test func comingHomeTheLocalAddressIsUsedAgainAfterARecheck() async {
        let fake = FakeAddresses([Self.name, Self.tailscale])
        fake.set(Self.tailscale, .answered(in: .milliseconds(5)))
        let monitor = fake.monitor()
        await monitor.checkAll()
        #expect(await monitor.address(of: fake.id) == Self.tailscale)

        // Home again. Tailscale still answers, so a plain check stays on it…
        fake.set(Self.name, .answered(in: .milliseconds(30)))
        await monitor.checkAll()
        #expect(await monitor.address(of: fake.id) == Self.tailscale)

        // …and the network change brings the local address back.
        await monitor.recheckAddresses()
        #expect(await monitor.address(of: fake.id) == Self.name)
        #expect(fake.lastUsed == Self.name)
        #expect(await monitor.health(of: fake.id) == .online(responseTime: .milliseconds(30)))
    }

    @Test func everyAddressIsTriedAgainNowAndThen() async throws {
        let fake = FakeAddresses([Self.name, Self.tailscale])
        fake.set(Self.tailscale, .answered(in: .milliseconds(5)))
        let monitor = fake.monitor(recheck: .milliseconds(50))
        await monitor.checkAll()
        fake.set(Self.name, .answered(in: .milliseconds(30)))
        try await Task.sleep(for: .milliseconds(80))
        await monitor.checkAll()
        #expect(await monitor.address(of: fake.id) == Self.name)
    }
}
