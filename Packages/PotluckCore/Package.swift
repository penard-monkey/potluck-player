// swift-tools-version:6.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PackageDescription

let jellyfinAPI: Target.Dependency = .product(name: "JellyfinAPI", package: "jellyfin-sdk-swift")
// The HTTP client the Jellyfin SDK is built on. Named here because Remotes
// reads its error type to tell a refused token from an unreachable server.
let get: Target.Dependency = .product(name: "Get", package: "Get")

let package = Package(
    name: "PotluckCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
        .tvOS(.v18),
    ],
    products: [
        .library(
            name: "PotluckCore",
            targets: ["Remotes", "HealthChecks", "CatalogCache", "Merging", "WatchHistory", "Search"]
        ),
        // Downloading to the device: its own product, so the Apple TV app,
        // which has no downloads, does not link it.
        .library(name: "PotluckDownloads", targets: ["Downloads"]),
        // Lists the merged catalog from the dev servers. See dev/README.md.
        .executable(name: "potluck-catalog", targets: ["PotluckCatalogTool"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jellyfin/jellyfin-sdk-swift.git", .upToNextMinor(from: "3.4.0")),
        .package(url: "https://github.com/kean/Get", from: "2.1.6"),
    ],
    targets: [
        .target(name: "Remotes", dependencies: [jellyfinAPI, get]),
        .target(name: "HealthChecks", dependencies: ["Remotes", jellyfinAPI]),
        .target(name: "CatalogCache", dependencies: ["Remotes", "HealthChecks", jellyfinAPI]),
        .target(name: "Merging", dependencies: ["Remotes", "HealthChecks", "CatalogCache"]),
        .target(name: "WatchHistory", dependencies: ["Remotes", "CatalogCache", "Merging", jellyfinAPI]),
        .target(name: "Search", dependencies: ["CatalogCache", "Merging", "WatchHistory"]),
        .target(name: "Downloads", dependencies: ["Remotes", "HealthChecks", "CatalogCache", "Merging", "WatchHistory"]),
        .executableTarget(
            name: "PotluckCatalogTool",
            dependencies: ["Remotes", "HealthChecks", "CatalogCache", "Merging", "WatchHistory", "Search"]
        ),
        .testTarget(
            name: "PotluckCoreTests",
            dependencies: ["Remotes", "HealthChecks", "CatalogCache", "Merging", "WatchHistory", "Search", "Downloads", jellyfinAPI]
        ),
    ]
)
