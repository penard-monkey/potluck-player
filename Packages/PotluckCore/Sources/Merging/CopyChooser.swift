// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import HealthChecks
import Remotes

/// Chooses which copy of a film to play.
///
/// The nearest copy is the one on the online remote that responds fastest.
/// Copies on remotes that are offline, need sign-in or have not been checked
/// are never chosen.
public enum CopyChooser {
    /// The playable copies, nearest first, leaving out `excluded`.
    public static func ranked(
        _ copies: [MovieCopy],
        health: HealthSnapshot,
        excluding excluded: Set<CopyID> = []
    ) -> [MovieCopy] {
        copies
            .compactMap { copy -> (copy: MovieCopy, responseTime: Duration)? in
                guard !excluded.contains(copy.id), let responseTime = health[copy.remoteID]?.responseTime else {
                    return nil
                }
                return (copy, responseTime)
            }
            // Equal response times fall back to a fixed order, so the choice
            // does not flip between two runs.
            .sorted { ($0.responseTime, $0.copy.remoteID, $0.copy.itemID) < ($1.responseTime, $1.copy.remoteID, $1.copy.itemID) }
            .map(\.copy)
    }

    /// The copy to play: the nearest one that is not in `excluded`.
    ///
    /// To carry on when a copy fails, call it again with every failed copy in
    /// `excluded`. Nil means no other copy is online.
    public static func nearest(
        of copies: [MovieCopy],
        health: HealthSnapshot,
        excluding excluded: Set<CopyID> = []
    ) -> MovieCopy? {
        ranked(copies, health: health, excluding: excluded).first
    }
}
