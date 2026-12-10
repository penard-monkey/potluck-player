// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes

/// Why signing in to a server did not work, in a sentence for the person.
enum SignInProblem {
    static func describe(_ error: any Error, address: String) -> String {
        switch error {
        case RemoteError.unauthorized:
            "The server did not accept that name and password."
        case RemoteError.unreachable:
            "No answer from \(address). Check the address and port, and that the server is on."
        case RemoteError.invalidAddress:
            "That address cannot be used."
        case let RemoteError.server(status):
            "The server answered with an error (\(status))."
        case let RemoteError.differentServer(name):
            "\(address) is another server, \(name)."
        case RemoteError.lastAddress:
            "A server needs at least one address."
        case RemoteError.invalidResponse, RemoteError.notJellyfin:
            "Something answered at \(address), but not a Jellyfin server. If Jellyfin is under a path, such as /jellyfin, add it."
        case RemoteError.needsHTTPS:
            needsHTTPS
        case RemoteError.untrustedCertificate:
            """
            \(address) has a certificate this device does not trust, such as a self-signed one. Potluck Player \
            only uses https with a certificate from a known authority, like Let's Encrypt or Tailscale's own. \
            On your own network, plain http works too.
            """
        case RemoteError.secureConnectionFailed:
            "No secure connection could be made to \(address). If the server takes plain http there, choose http."
        case RemoteError.wrongScheme(expected: .https):
            "\(address) only takes https. Choose https."
        case RemoteError.wrongScheme(expected: .http):
            "\(address) takes plain http, not https. Choose http."
        case RemoteError.quickConnectDisabled:
            "Quick Connect is off on this server. Sign in with a password, or turn it on in Jellyfin's Dashboard, under General."
        case RemoteError.quickConnectExpired:
            "The code was not approved in time. Ask for a new one."
        case is KeychainCredentialStore.KeychainError:
            "Signed in, but the login could not be saved to the Keychain."
        default:
            error.localizedDescription
        }
    }

    static let needsHTTPS = "Plain http only goes to your own network and Tailscale. Use https for an address on the internet."

    /// What the address fields say while they do not make an address.
    static func describe(_ problem: AddressEntry.Problem) -> String? {
        switch problem {
        case .empty: nil
        case .invalidHost: "That is not an address. Type a name or an IP address, or paste the server's web address."
        case .invalidPort: "The port is a number from 1 to 65535."
        case .needsHTTPS: needsHTTPS
        }
    }

    /// Where the person approves a Quick Connect code.
    static let quickConnectHelp = """
    In Jellyfin on another device where you are signed in, open your user settings, choose Quick Connect, \
    and enter this code.
    """
}
