// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes
import WatchHistory

/// What a row for an episode or a film says of it, on every platform.
@MainActor
enum PlayRowFacts {
    /// `2008 · 10 min · Stopped at 1:21 · 2 servers`.
    static func line(
        year: Int? = nil, runtime: TimeInterval?, watch: WatchEntry?, servers: [RemoteID], app: AppModel
    ) -> String {
        var facts: [String] = []
        if let year { facts.append(String(year)) }
        if let runtime { facts.append(runtime.formattedAsLength) }
        if let watch, !watch.isPlayed, watch.position > 0 {
            facts.append("Stopped at \(Duration.seconds(watch.position).formattedAsTime)")
        }
        if watch?.isPlayed == true { facts.append("Watched") }
        let servers = Set(servers)
        if let first = servers.first {
            facts.append(servers.count == 1 ? app.serverName(first) : "\(servers.count) servers")
        }
        return facts.joined(separator: " · ")
    }

    /// How far through it is, from 0 to 1; nil unless stopped partway.
    static func progress(_ watch: WatchEntry?, runtime: TimeInterval?) -> Double? {
        guard let watch, !watch.isPlayed, watch.position > 0, let length = watch.duration ?? runtime, length > 0 else { return nil }
        return min(1, watch.position / length)
    }
}
