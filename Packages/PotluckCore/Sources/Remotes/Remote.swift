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

/// Where a server is: a raw IP address (or host name) and a port, reached
/// over plain `http`.
public struct RemoteAddress: Hashable, Codable, Sendable, CustomStringConvertible {
    public var host: String
    public var port: Int

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    /// `http://host:port`, or nil when the host cannot form a URL.
    public var url: URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port
        return components.url
    }

    public var description: String { "\(host):\(port)" }
}

/// One of the profile's servers: an address and the account used on it.
///
/// The token is not part of this value. It stays in the `CredentialStore`.
public struct Remote: Identifiable, Hashable, Codable, Sendable {
    public let id: RemoteID
    public var address: RemoteAddress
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
        self.id = RemoteID(serverID: serverID, userID: userID)
        self.address = address
        self.serverID = serverID
        self.serverName = serverName
        self.userID = userID
        self.username = username
        self.deviceID = deviceID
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
}
