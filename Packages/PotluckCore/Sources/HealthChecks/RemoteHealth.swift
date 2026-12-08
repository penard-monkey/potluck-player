// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes

/// The state of one remote, as the last check found it.
public enum RemoteHealth: Sendable, Equatable {
    /// Not checked yet, and never seen before.
    case unknown
    /// It answered. `responseTime` is the middle value of the last few
    /// checks, so one slow answer does not change which copy is nearest.
    case online(responseTime: Duration)
    /// No answer. `lastSeen` is when it last answered, if it ever did.
    case offline(lastSeen: Date?)
    /// It answers but refuses the token: the token was revoked or the
    /// account removed. Signing in again repairs it.
    case needsSignIn

    public var isOnline: Bool {
        if case .online = self { return true }
        return false
    }

    public var responseTime: Duration? {
        if case let .online(responseTime) = self { return responseTime }
        return nil
    }

    /// True when both are the same kind of state, whatever the response time.
    public func isSameState(as other: RemoteHealth) -> Bool {
        switch (self, other) {
        case (.unknown, .unknown), (.online, .online), (.needsSignIn, .needsSignIn):
            true
        case let (.offline(a), .offline(b)):
            a == b
        default:
            false
        }
    }
}

/// What one check of a remote found.
public enum ProbeResult: Sendable, Equatable {
    case answered(in: Duration)
    case refusedToken
    case noAnswer
}

/// The health of every remote, by ID. A remote that is missing has not been
/// checked yet.
public typealias HealthSnapshot = [RemoteID: RemoteHealth]
