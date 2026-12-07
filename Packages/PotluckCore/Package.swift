// swift-tools-version:6.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PackageDescription

let jellyfinAPI: Target.Dependency = .product(name: "JellyfinAPI", package: "jellyfin-sdk-swift")

let package = Package(
    name: "PotluckCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "PotluckCore",
            targets: ["Remotes", "HealthChecks", "CatalogCache", "Merging", "WatchHistory"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/jellyfin/jellyfin-sdk-swift.git", .upToNextMinor(from: "3.4.0")),
    ],
    targets: [
        .target(name: "Remotes", dependencies: [jellyfinAPI]),
        .target(name: "HealthChecks", dependencies: [jellyfinAPI]),
        .target(name: "CatalogCache", dependencies: [jellyfinAPI]),
        .target(name: "Merging"),
        .target(name: "WatchHistory"),
        .testTarget(
            name: "PotluckCoreTests",
            dependencies: ["Remotes", "HealthChecks", "CatalogCache", "Merging", "WatchHistory", jellyfinAPI]
        ),
    ]
)
