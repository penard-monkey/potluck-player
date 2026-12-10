// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// Identifies a remote: one account on one server.
///
/// It is made from the server's own ID and the account's ID on it, so the
/// same sign-in on two of the person's devices gives the same remote, and
/// everything keyed by it (cached catalogs, history of films with no TMDB or
/// IMDb ID) lines up between them.
public struct RemoteID: RawRepresentable, Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(serverID: String, userID: String) {
        self.rawValue = "\(serverID)-\(userID)"
    }

    public var description: String { rawValue }

    public static func < (lhs: RemoteID, rhs: RemoteID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Where a server is: a scheme (`http` or `https`), a host (an IP address or
/// a name), a port, and the path Jellyfin is served under, if any (a server
/// behind a reverse proxy at `example.com/jellyfin`).
///
/// An address saved before addresses had a scheme or a path is `http` with
/// none: both are left out of the saved form when they are the defaults, so
/// such an address is saved exactly as before.
public struct RemoteAddress: Hashable, Sendable, CustomStringConvertible {
    public enum Scheme: String, Codable, Sendable, CaseIterable {
        case http, https

        /// The port an address of this scheme gets when none is given:
        /// Jellyfin's own for `http`, the usual one for `https`, which is
        /// where a server behind a reverse proxy is.
        public var defaultPort: Int {
            switch self {
            case .http: 8096
            case .https: 443
            }
        }
    }

    public var scheme: Scheme
    public var host: String
    public var port: Int
    /// Empty, or a path from the root with no slash at the end (`/jellyfin`).
    public var path: String {
        didSet { path = Self.normalizedPath(path) }
    }

    public init(scheme: Scheme = .http, host: String, port: Int, path: String = "") {
        self.scheme = scheme
        self.host = host
        self.port = port
        self.path = Self.normalizedPath(path)
    }

    /// `scheme://host:port/path`, or nil when the host cannot form a URL. An
    /// IPv6 address is put in brackets if it has none.
    public var url: URL? {
        var components = URLComponents()
        components.scheme = scheme.rawValue
        components.host = Self.urlHost(host)
        components.port = port
        components.path = path
        return components.url
    }

    /// The address as a person would type it: `host:port` for plain http,
    /// as it was always shown, and `https://host` with the port only when it
    /// is not 443; the path after either.
    public var description: String {
        switch scheme {
        case .http: "\(host):\(port)\(path)"
        case .https: "https://\(host)\(port == 443 ? "" : ":\(port)")\(path)"
        }
    }

    /// True for an address an older version of the app, which knows only a
    /// host and a port and always uses plain http, reaches as it is.
    public var isUnderstoodByOlderBuilds: Bool {
        scheme == .http && path.isEmpty
    }

    /// True for plain http to an address on the internet. The app does not
    /// send a login, or anything else, over plain http beyond the local
    /// network and Tailscale (App Transport Security blocks it too), so such
    /// an address must use https.
    public var needsHTTPS: Bool {
        scheme == .http && network == .other
    }

    private static func normalizedPath(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.isEmpty ? "" : "/" + parts.joined(separator: "/")
    }

    private static func urlHost(_ host: String) -> String {
        guard !host.hasPrefix("["), host.contains(":") else { return host }
        // A zone's `%` is written `%25` inside a URL.
        return "[\(host.replacingOccurrences(of: "%", with: "%25"))]"
    }
}

extension RemoteAddress: Codable {
    private enum CodingKeys: String, CodingKey {
        case scheme, host, port, path
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            scheme: try container.decodeIfPresent(Scheme.self, forKey: .scheme) ?? .http,
            host: try container.decode(String.self, forKey: .host),
            port: try container.decode(Int.self, forKey: .port),
            path: try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        if scheme != .http { try container.encode(scheme, forKey: .scheme) }
        if !path.isEmpty { try container.encode(path, forKey: .path) }
    }
}

extension RemoteAddress {
    /// What kind of network an address is on, as far as its form tells.
    public enum Network: Sendable, Hashable, Comparable {
        /// This machine or the local network: a loopback address, a
        /// `.local` or plain host name, a private or link-local range.
        case local
        /// Tailscale: `100.64.0.0/10`, `fd7a:115c:a1e0::/48` or a MagicDNS
        /// name under `ts.net`.
        case tailscale
        /// Anything else.
        case other
    }

    /// The kind of network the address is on. Addresses on the local network
    /// are preferred whenever they answer.
    public var network: Network {
        var name = host.lowercased()
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        if name.hasSuffix(".") { name.removeLast() }

        if let octets = Self.ipv4Octets(name) {
            switch (octets[0], octets[1]) {
            case (127, _), (10, _), (192, 168), (169, 254): return .local
            case (172, 16 ... 31): return .local
            case (100, 64 ... 127): return .tailscale
            default: return .other
            }
        }
        if let words = Self.ipv6Words(name) {
            if words == [0, 0, 0, 0, 0, 0, 0, 1] { return .local }
            if words[0] == 0xFD7A, words[1] == 0x115C, words[2] == 0xA1E0 { return .tailscale }
            // Link-local (fe80::/10) and unique local (fc00::/7).
            if words[0] & 0xFFC0 == 0xFE80 || words[0] & 0xFE00 == 0xFC00 { return .local }
            return .other
        }
        if name == "ts.net" || name.hasSuffix(".ts.net") { return .tailscale }
        if name == "localhost" || name.hasSuffix(".local") || !name.contains(".") { return .local }
        return .other
    }

    static func ipv4Octets(_ name: String) -> [Int]? {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let octets = parts.compactMap { part -> Int? in
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isASCII), let value = Int(part), value <= 255
            else { return nil }
            return value
        }
        return octets.count == 4 ? octets : nil
    }

    static func ipv6Words(_ name: String) -> [UInt16]? {
        // A zone (`fe80::1%en0`) does not change the kind.
        let address = name.split(separator: "%", maxSplits: 1).first.map(String.init) ?? name
        guard address.contains(":") else { return nil }
        var storage = in6_addr()
        guard inet_pton(AF_INET6, address, &storage) == 1 else { return nil }
        return withUnsafeBytes(of: storage) { bytes in
            (0 ..< 8).map { UInt16(bytes[$0 * 2]) << 8 | UInt16(bytes[$0 * 2 + 1]) }
        }
    }
}

/// One of the profile's servers: the addresses it is reached at and the
/// account used on it.
///
/// A server can have several addresses (its name on the local network, its
/// Tailscale address). Which one is in use is decided by the health checks
/// and kept by `RemoteStore`; it is not part of this value.
///
/// The token is not part of this value. It stays in the `CredentialStore`.
public struct Remote: Identifiable, Hashable, Sendable {
    public let id: RemoteID
    /// Every address the server was reached at, the one first signed in at
    /// first. Never empty.
    public private(set) var addresses: [RemoteAddress]
    /// The server's own ID and name, as it reports them.
    public let serverID: String
    public var serverName: String
    /// The account on that server.
    public let userID: String
    public var username: String
    /// The device ID the token was issued to. It travels with the token, so a
    /// login synced to another of the person's devices is used as the same
    /// device on the server.
    public let deviceID: String

    public init(
        address: RemoteAddress,
        serverID: String,
        serverName: String,
        userID: String,
        username: String,
        deviceID: String
    ) {
        self.init(
            addresses: [address], serverID: serverID, serverName: serverName,
            userID: userID, username: username, deviceID: deviceID
        )!
    }

    /// Nil when `addresses` is empty.
    public init?(
        addresses: [RemoteAddress],
        serverID: String,
        serverName: String,
        userID: String,
        username: String,
        deviceID: String
    ) {
        var unique: [RemoteAddress] = []
        for address in addresses where !unique.contains(address) { unique.append(address) }
        guard !unique.isEmpty else { return nil }
        self.id = RemoteID(serverID: serverID, userID: userID)
        self.addresses = unique
        self.serverID = serverID
        self.serverName = serverName
        self.userID = userID
        self.username = username
        self.deviceID = deviceID
    }

    /// The address first signed in at. The one an older version of the app
    /// knows the remote by.
    public var firstAddress: RemoteAddress { addresses[0] }

    /// Adds an address at the end. False when the remote already has it.
    @discardableResult
    public mutating func add(_ address: RemoteAddress) -> Bool {
        guard !addresses.contains(address) else { return false }
        addresses.append(address)
        return true
    }

    /// Removes an address. False when the remote does not have it, or when it
    /// is the only one: a remote always keeps one.
    @discardableResult
    public mutating func remove(_ address: RemoteAddress) -> Bool {
        guard addresses.count > 1, let index = addresses.firstIndex(of: address) else { return false }
        addresses.remove(at: index)
        return true
    }
}

extension RemoteAddress {
    /// A short name for the address, for when a server gives no readable
    /// name of its own: the first part of a host name (`nas` for
    /// `nas.tailnet.ts.net`), or an IP address as it is. The port is added
    /// when it is not the scheme's usual one (8096 for http, 443 for https).
    public var shortName: String {
        var name = host
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        if name.hasSuffix(".") { name.removeLast() }
        let lowered = name.lowercased()
        let isIP = Self.ipv4Octets(lowered) != nil || Self.ipv6Words(lowered) != nil
        if !isIP, let label = name.split(separator: ".").first, !label.isEmpty {
            name = String(label)
        }
        return port == scheme.defaultPort ? name : "\(name):\(port)"
    }
}

extension Remote {
    /// The name to show for the server. Jellyfin names a server after its
    /// machine unless someone renames it, and in Docker the machine's name
    /// is the container's ID (`763d4ee7d9f0`), which tells a person nothing.
    /// Such a name, or none, gives way to the short name of `address`, the
    /// address in use (the first one when nil).
    ///
    /// The fallback can hold an address, so it never goes in the log; log
    /// `serverName` instead.
    public func displayName(at address: RemoteAddress? = nil) -> String {
        Self.isReadable(serverName) ? serverName : (address ?? firstAddress).shortName
    }

    /// False for a name that is empty or only an ID: hexadecimal digits and
    /// dashes, eight digits at least and one of them a number, as a Docker
    /// container's ID or a GUID is.
    public static func isReadable(_ name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        let digits = name.filter { $0 != "-" }
        let looksLikeID = digits.count >= 8
            && digits.allSatisfy(\.isHexDigit)
            && digits.contains(where: \.isNumber)
        return !looksLikeID
    }
}

/// Saved logins are shared through iCloud Keychain with devices that may run
/// an older version of the app. TestFlight build 10 knows a single
/// `address`; build 11 also reads `otherAddresses`. Both know an address as
/// a host and a port only, and reach it over plain http.
///
/// So those two fields hold only the addresses an older build can use as
/// they are (`isUnderstoodByOlderBuilds`: http, no path), in order, which an
/// older build reads as it always did. When the remote has any other address
/// (https, or a path), the whole list, in order, also goes in `addressList`,
/// which older builds ignore and this one reads first.
///
/// A remote with no address an older build can use still needs an
/// `address`, or an older build could not read the login at all. It gets
/// `placeholder`, on the reserved `.invalid` domain: App Transport Security
/// stops an older build's requests to it before they are sent, and the name
/// never resolves anyway. An older build shows the server offline, and never
/// sends its token over plain http to an address meant for https.
extension Remote: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, address, otherAddresses, addressList, serverID, serverName, userID, username, deviceID
    }

    /// What an older build finds in `address` when the remote has no address
    /// it can use. Never one of a remote's addresses once read.
    public static let placeholder = RemoteAddress(host: "update-potluck-player.invalid", port: 8096)

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var read: [RemoteAddress]
        if let list = try container.decodeIfPresent([RemoteAddress].self, forKey: .addressList), !list.isEmpty {
            read = list
        } else {
            let first = try container.decode(RemoteAddress.self, forKey: .address)
            let others = try container.decodeIfPresent([RemoteAddress].self, forKey: .otherAddresses) ?? []
            read = [first] + others
        }
        // An older build that saved the login again dropped `addressList`
        // and may have kept the placeholder. It is not an address; only when
        // nothing else is left is it kept, so the remote is shown, offline.
        let real = read.filter { $0 != Self.placeholder }
        if !real.isEmpty { read = real }
        var unique: [RemoteAddress] = []
        for address in read where !unique.contains(address) { unique.append(address) }
        id = try container.decode(RemoteID.self, forKey: .id)
        addresses = unique
        serverID = try container.decode(String.self, forKey: .serverID)
        serverName = try container.decode(String.self, forKey: .serverName)
        userID = try container.decode(String.self, forKey: .userID)
        username = try container.decode(String.self, forKey: .username)
        deviceID = try container.decode(String.self, forKey: .deviceID)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        // Only what an older build understands goes where it looks.
        let legacy = addresses.filter(\.isUnderstoodByOlderBuilds).map { RemoteAddress(host: $0.host, port: $0.port) }
        try container.encode(legacy.first ?? Self.placeholder, forKey: .address)
        if legacy.count > 1 {
            try container.encode(Array(legacy.dropFirst()), forKey: .otherAddresses)
        }
        if legacy.count < addresses.count {
            try container.encode(addresses, forKey: .addressList)
        }
        try container.encode(serverID, forKey: .serverID)
        try container.encode(serverName, forKey: .serverName)
        try container.encode(userID, forKey: .userID)
        try container.encode(username, forKey: .username)
        try container.encode(deviceID, forKey: .deviceID)
    }
}

/// How the app introduces itself to a server.
public struct ClientIdentity: Sendable, Hashable {
    public var name: String
    public var version: String
    public var deviceName: String

    public init(name: String = "Potluck Player", version: String = "0.1.0", deviceName: String) {
        self.name = name
        self.version = version
        self.deviceName = deviceName
    }

    /// Uses the machine's host name as the device name.
    public static var current: ClientIdentity {
        ClientIdentity(deviceName: ProcessInfo.processInfo.hostName)
    }
}

/// Why a request to a remote failed.
public enum RemoteError: Error, Sendable, Equatable {
    /// The address cannot form a URL.
    case invalidAddress
    /// No answer: refused, timed out, or the connection dropped.
    case unreachable(String)
    /// The server refused the token, or the name and password at sign-in.
    case unauthorized
    /// The server answered with another failing status.
    case server(status: Int)
    /// The answer was missing something the app needs.
    case invalidResponse(String)
    /// No such remote in the profile.
    case unknownRemote
    /// The address answers, but as another server than the remote's.
    /// `name` is the server that answered.
    case differentServer(name: String)
    /// A remote cannot lose its only address.
    case lastAddress
    /// Plain http to an address on the internet, which the app does not
    /// send (`RemoteAddress.needsHTTPS`).
    case needsHTTPS
    /// The server's certificate is not one the device trusts: self-signed,
    /// from an authority the device does not know, expired or for another
    /// name. There is no way around it in the app.
    case untrustedCertificate
    /// No secure connection could be made: what answers at the port does
    /// not speak https.
    case secureConnectionFailed
    /// The port answers with the other scheme: https was asked of a plain
    /// http port, or the reverse. `expected` is the one that answered.
    case wrongScheme(expected: RemoteAddress.Scheme)
    /// Something answers, but not as a Jellyfin server: another web site,
    /// or Jellyfin under a path the address does not have.
    case notJellyfin
    /// The server has Quick Connect turned off.
    case quickConnectDisabled
    /// The Quick Connect code was not approved in time, or the server
    /// forgot it.
    case quickConnectExpired
}
