// swift-tools-version:6.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PackageDescription

// Which engines are built in: "vlc", "mpv" or both. An engine that is left
// out is neither downloaded for the build nor linked into the app.
//   POTLUCK_ENGINES=mpv xcodebuild …
let engines = (Context.environment["POTLUCK_ENGINES"] ?? "vlc,mpv").split(separator: ",").map(String.init)
let vlc = engines.contains("vlc")
let mpv = engines.contains("mpv")

// VLCKit's library exports its own, older FFmpeg, libass, FreeType and more.
// The linker takes a symbol from the first library that has it, and it
// reaches VLCKit before mpv's static libraries, so with both engines in one
// app mpv would be handed VLC's FFmpeg and refuse to start. Naming mpv's
// libraries here puts them ahead of VLCKit on the linker's command line.
// Only needed while both engines are built in.
let mpvFirst: [LinkerSetting] = [
    "Libmpv", "Libavcodec", "Libavdevice", "Libavfilter", "Libavformat", "Libavutil", "Libswresample", "Libswscale",
    "Libass", "Libfreetype", "Libfribidi", "Libharfbuzz", "Libunibreak", "Libplacebo", "Libshaderc_combined",
    "Libdovi", "lcms2", "Libdav1d", "Libuavs3d", "Libbluray", "Libuchardet", "Libssl", "Libcrypto",
    "gnutls", "nettle", "hogweed", "gmp",
].map { .linkedFramework($0) }

let package = Package(
    name: "PlayerKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
        .tvOS(.v18),
    ],
    products: [
        .library(name: "PlayerKit", targets: ["PlayerKit"]),
    ],
    // Both engines are prebuilt LGPL binaries, pinned to exact versions.
    // docs/player-engines.md explains the choice of each package.
    dependencies:
        (vlc ? [.package(url: "https://github.com/tylerjonesio/vlckit-spm", exact: "3.6.0")] : []) +
        (mpv ? [.package(url: "https://github.com/mpvkit/MPVKit", exact: "1.1.0-n9.0.2")] : []),
    targets: [
        .target(
            name: "PlayerKit",
            dependencies:
                (vlc ? [.product(name: "VLCKitSPM", package: "vlckit-spm")] : []) +
                (mpv ? [.product(name: "MPVKit", package: "MPVKit")] : []),
            swiftSettings:
                (vlc ? [.define("POTLUCK_VLC")] : []) +
                (mpv ? [.define("POTLUCK_MPV")] : []),
            linkerSettings: vlc && mpv ? mpvFirst : []
        ),
        .testTarget(name: "PlayerKitTests", dependencies: ["PlayerKit"]),
    ]
)
