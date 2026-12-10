// swift-tools-version:6.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PackageDescription

// Which engines the package has: "vlc", "mpv" or both. An engine that is
// left out is not downloaded either. For measuring one engine alone:
//   POTLUCK_ENGINES=mpv xcodebuild …
// This is not how release archives leave VLC out: they do not link the
// product PlayerKitVLC, whatever this is set to (docs/release.md).
let engines = (Context.environment["POTLUCK_ENGINES"] ?? "vlc,mpv").split(separator: ",").map(String.init)
let vlc = engines.contains("vlc")
let mpv = engines.contains("mpv")

// VLCKit's library exports its own, older FFmpeg, libass, FreeType and more.
// The linker takes a symbol from the first library that has it, and it
// reaches VLCKit before mpv's static libraries, so with both engines in one
// app mpv would be handed VLC's FFmpeg and refuse to start. Naming mpv's
// libraries here puts them ahead of VLCKit on the linker's command line.
// Only needed while both engines are built in, so it is a setting of the
// VLC module: whatever links VLC gets it, and nothing else does. With VLC
// in a module of its own the tests and the Mac app also work without it;
// it is kept because that was not tried on the other platforms (AGENTS.md).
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
        // The interface and the mpv engine.
        .library(name: "PlayerKit", targets: ["PlayerKit"]),
        // The VLC engine. An app has VLCKit in it only when it links this
        // product; the app's release archives do not (docs/release.md).
        .library(name: "PlayerKitVLC", targets: ["PlayerKitVLC"]),
    ],
    // Both engines are prebuilt LGPL binaries, pinned to exact versions.
    // docs/player-engines.md explains the choice of each package.
    dependencies:
        (vlc ? [.package(url: "https://github.com/tylerjonesio/vlckit-spm", exact: "3.6.0")] : []) +
        (mpv ? [.package(url: "https://github.com/mpvkit/MPVKit", exact: "1.1.0-n9.0.2")] : []),
    targets: [
        .target(
            name: "PlayerKit",
            dependencies: mpv ? [.product(name: "MPVKit", package: "MPVKit")] : [],
            swiftSettings: mpv ? [.define("POTLUCK_MPV")] : []
        ),
        // Without "vlc" in POTLUCK_ENGINES this is an empty module, so that
        // whatever names the product still builds.
        .target(
            name: "PlayerKitVLC",
            dependencies: ["PlayerKit"] + (vlc ? [.product(name: "VLCKitSPM", package: "vlckit-spm")] : []),
            swiftSettings: vlc ? [.define("POTLUCK_VLC")] : [],
            linkerSettings: vlc && mpv ? mpvFirst : []
        ),
        .testTarget(
            name: "PlayerKitTests",
            dependencies: ["PlayerKit", "PlayerKitVLC"],
            // A four-second file with two sound tracks, two subtitle tracks
            // and two chapters, for the engines' own tests.
            resources: [.copy("Resources")]
        ),
    ]
)
