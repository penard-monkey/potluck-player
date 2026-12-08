// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import HealthChecks
import Merging
import Remotes
import SwiftUI

extension Duration {
    /// `1:02:03`, or `2:03` under an hour.
    var formattedAsTime: String {
        let total = max(0, Int(components.seconds))
        let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    var inSeconds: TimeInterval {
        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}

extension TimeInterval {
    /// A length in words: `1 hr 32 min`, `10 min`.
    var formattedAsLength: String {
        let minutes = max(1, Int((self / 60).rounded()))
        return minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min"
    }
}

extension Date {
    /// `5 minutes ago`.
    var formattedAsAgo: String {
        if timeIntervalSinceNow > -60 { return "just now" }
        return formatted(.relative(presentation: .numeric, unitsStyle: .wide))
    }
}

extension RemoteHealth {
    /// The state in a few words, as the servers screen shows it.
    var summary: String {
        switch self {
        case .unknown:
            "Checking…"
        case let .online(responseTime):
            "Online · \(max(1, Int((responseTime.inSeconds * 1000).rounded()))) ms"
        case let .offline(lastSeen):
            lastSeen.map { "Offline · last seen \($0.formattedAsAgo)" } ?? "Offline · never reached"
        case .needsSignIn:
            "Needs sign-in"
        }
    }

    var color: Color {
        switch self {
        case .unknown: .gray
        case .online: .green
        case .offline: .red
        case .needsSignIn: .orange
        }
    }
}

extension LibraryEntry {
    /// Why the title cannot be played now, in a few words, or nil when it
    /// can. `serverName` gives the name to show for a remote.
    func unavailableReason(serverName: (RemoteID) -> String) -> String? {
        guard !isPlayable else { return nil }
        let name = copies.count == 1 ? serverName(copies[0].copy.remoteID) : "All \(copies.count) servers"
        if copies.contains(where: { $0.health == .needsSignIn }),
           !copies.contains(where: { if case .offline = $0.health { true } else { false } })
        {
            return copies.count == 1 ? "\(name) needs sign-in" : "\(name) need sign-in"
        }
        if copies.allSatisfy({ $0.health == .unknown }) { return "Checking \(copies.count == 1 ? name : "servers")…" }
        guard let lastSeen else { return "\(name) offline" }
        return "\(name) offline · last seen \(lastSeen.formattedAsAgo)"
    }
}
