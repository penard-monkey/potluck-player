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
        case RemoteError.invalidResponse:
            "Something answered at \(address), but it does not look like a Jellyfin server."
        case is KeychainCredentialStore.KeychainError:
            "Signed in, but the login could not be saved to the Keychain."
        default:
            error.localizedDescription
        }
    }
}
