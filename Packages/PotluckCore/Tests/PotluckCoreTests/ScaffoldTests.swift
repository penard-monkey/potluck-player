// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import HealthChecks
import JellyfinAPI
import Merging
import Remotes
import Testing
import WatchHistory

/// Placeholder tests: they prove the package builds, links the Jellyfin SDK
/// and runs with `swift test`, with no simulator. Replace them as the modules
/// gain code.
@Suite struct ScaffoldTests {
    @Test func jellyfinSDKIsLinked() throws {
        let url = try #require(URL(string: "http://localhost:8196"))
        let configuration = JellyfinClient.Configuration(
            url: url,
            client: "Potluck Player Tests",
            deviceName: "test",
            deviceID: "test",
            version: "0"
        )
        #expect(configuration.url == url)
    }
}
