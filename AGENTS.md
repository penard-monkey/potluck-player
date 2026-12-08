# Potluck Player: instructions for agents

Potluck Player is a SwiftUI app for Mac, iPad and iPhone that merges several
stock Jellyfin servers into one catalog. All merging and all state live in the
app; servers are only a library. README.md has the overview.

## Rules

- **The repository is public.** Never commit IP addresses, tokens, logins or
  Tailscale details. Real servers are configured on devices only. The dev
  servers' throwaway accounts on localhost (dev/README.md) are the one
  exception, and no real password goes anywhere in the repository.
- **Swiftfin, jellyfin-sdk-swift and Jellyswarrm are references only.** Read
  them; never work in them or send changes to them.
- **Servers stay stock Jellyfin.** Nothing in this repository changes a server
  beyond the dev servers' own setup.
- **`Packages/PotluckCore` has no interface code** (no SwiftUI, UIKit or
  AppKit) and its tests run with `swift test`, with no simulator.
- **Playback engines stay behind `PlayerKit`'s `Player` protocol.** Nothing
  outside the player package imports an engine's library.
- **`project.yml` is the source of truth for the Xcode project.** Change
  settings there and run `xcodegen generate`; never commit
  `PotluckPlayer.xcodeproj`.

## Licence headers

The project is MPL-2.0, which applies file by file.

- Every source file (Swift, scripts, YAML) starts with this header, in the
  file's comment style:

  ```swift
  // This Source Code Form is subject to the terms of the Mozilla Public
  // License, v. 2.0. If a copy of the MPL was not distributed with this
  // file, You can obtain one at https://mozilla.org/MPL/2.0/.
  //
  // Copyright (c) 2026 Potluck Player contributors
  ```

- **A file copied or changed from Swiftfin keeps its original header exactly
  as it is, with our copyright line added under it:**

  ```swift
  //
  // Swiftfin is subject to the terms of the Mozilla Public
  // License, v2.0. If a copy of the MPL was not distributed with this
  // file, you can obtain one at https://mozilla.org/MPL/2.0/.
  //
  // Copyright (c) 2026 Jellyfin & Jellyfin Contributors
  // Copyright (c) 2026 Potluck Player contributors
  //
  ```

  Keep the year and wording of the original header as found in the file you
  copied. The same goes for files taken from jellyfin-sdk-swift.
- `scripts/check-license-headers` lists tracked source files with no header.
  Run it before committing.

## Layout

- `project.yml`: Xcode project definition (XcodeGen).
- `App/`: the app target, for macOS, iPadOS and iOS. Bundle ID
  `com.penard.potluckplayer`; iCloud (CloudKit) and Keychain sharing are on in
  `App/PotluckPlayer.entitlements`.
- `Packages/PotluckCore/`: modules `Remotes`, `HealthChecks`, `CatalogCache`,
  `Merging`, `WatchHistory`, each building on the ones before it; one test
  target, `PotluckCoreTests`; and `potluck-catalog`, a command-line tool that
  lists the merged catalog.
- `Packages/PlayerKit/`: the `Player` protocol, `PlayerEvent` and
  `PlayerFailure`; the two engines in `Engines/` (VLCKit and MPVKit, both
  prebuilt LGPL binaries); `PlayerEngine.makePlayer()` to create one,
  `PlayerView` to show its picture, and `FallbackPlayback` to play the file as
  it is first and the server's converted version second.
- `App/Debug/`: debug builds only. The Debug menu with the engine switch, the
  player test screen, and the run behind `scripts/compare-engines`.
- `docs/player-engines.md`: the engine comparison and how to repeat it.
- `dev/`: `dev/servers` and its Docker Compose file. See dev/README.md.

## Build, test and run

On a shared machine managed by worktrees, run every build and test run through
the shared slot: `worktrees run --slot gate -- <cmd>`.

```sh
xcodegen generate

# Tests, no simulator
swift test --package-path Packages/PotluckCore
swift test --package-path Packages/PlayerKit

# The same, plus the tests against the dev servers (they must be up)
POTLUCK_DEV_SERVERS=1 swift test --package-path Packages/PotluckCore

# The merged catalog from both dev servers; --watch keeps printing as servers
# go offline and come back
swift run --package-path Packages/PotluckCore potluck-catalog --watch

# App on an iPad simulator
xcodebuild -project PotluckPlayer.xcodeproj -scheme PotluckPlayer \
  -destination 'platform=iOS Simulator,name=iPad (A16)' -derivedDataPath .build/xcode build
xcrun simctl boot 'iPad (A16)'
xcrun simctl install booted '.build/xcode/Build/Products/Debug-iphonesimulator/Potluck Player.app'
xcrun simctl launch booted com.penard.potluckplayer
xcrun simctl io booted screenshot ipad.png

# App on the Mac
xcodebuild -project PotluckPlayer.xcodeproj -scheme PotluckPlayer \
  -destination 'platform=macOS' -derivedDataPath .build/xcode -allowProvisioningUpdates build
```

The signed Mac build needs the team's Apple account in Xcode → Settings →
Accounts, and the Mac registered as a device on the team (ask the person
before adding `-allowProvisioningDeviceRegistration`: it uses a device slot). Without it, add `CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS=` in
place of `-allowProvisioningUpdates`: the app runs, with no iCloud, Keychain
sharing or sandbox.

**Tests against the dev servers** are skipped unless `POTLUCK_DEV_SERVERS=1`
is set. They take server a offline twice, for under a minute in all, and
bring it back; other sessions using the servers will notice. They look for
the films in dev/README.md by title and ignore any others, so adding films to
a dev server does not break them.

**What `swift test` cannot reach.** The Keychain store
(`KeychainCredentialStore`) and iCloud sync (`CloudKitWatchHistorySync`) need
the app's entitlements, so they only work in a team-signed app. Tests use
`InMemoryCredentialStore` and a stand-in for iCloud instead.

**A picture of the Mac app.** A terminal usually has no screen-recording
permission, so a debug build can save its own window:

```sh
open -n --env POTLUCK_SNAPSHOT="$PWD/mac.png" '.build/xcode/Build/Products/Debug/Potluck Player.app'
```

It writes the PNG about two seconds after launch and keeps running. Use the
ad-hoc build above for pictures: a team-signed build is sandboxed and can only
write inside its own container (`~/Library/Containers/com.penard.potluckplayer`),
which a terminal is usually not allowed to read.

## Playback engines

- **Both engines in one app need the linker setting in
  `Packages/PlayerKit/Package.swift` (`mpvFirst`).** VLCKit's library exports
  its own old FFmpeg, and without the setting mpv is linked against it and
  quits the app the moment a player is created. Do not remove it while both
  engines are built in. `swift test` for PlayerKit creates both engines, so
  it catches this.
- `POTLUCK_ENGINES=vlc` or `=mpv` in the environment of a build leaves the
  other engine out entirely (for measuring size, or once one is dropped).
- The Debug menu (menu bar, or the ladybug button in the corner) switches
  the engine and opens the player test screen. `POTLUCK_PLAY="<part of a
  film's name>"` in the environment opens the test screen playing that film,
  and `-playerEngine vlc` or `mpv` as a launch argument picks the engine: use
  both with `xcrun simctl launch` to take pictures of playback.
  `POTLUCK_PLAY_VERSION=converted` plays the server's converted version, and
  `=broken` gives a bad address first, to show the fallback.
- `scripts/compare-engines mac|ipad [folder]` plays every dev-server film on
  each engine and prints start time, seek times, processor use, energy and
  memory. It needs the dev servers up and a debug build. Nothing else heavy
  should run during it, so run it through the gate slot.

## CI

`.github/workflows/ci.yml` runs on every pull request to `main` and every
push to `main`, in three kinds of job:

- **Licence headers:** `scripts/check-license-headers`.
- **Tests:** `swift test` for `PotluckCore` and for `PlayerKit`, with
  `POTLUCK_DEV_SERVERS` unset.
- **App:** `xcodegen generate`, then `xcodebuild` for the Mac and for an iPad
  simulator with `CODE_SIGNING_ALLOWED=NO`.

The tests against the dev servers and the signed builds stay local: CI has no
Jellyfin servers, no team and no certificates. A green run does not show that
the app can be signed or that iCloud and the Keychain work.

Rules for the workflow, because the repository is public:

- No secrets, signing or uploads. `permissions: contents: read` stays at the
  top, and `pull_request_target` is never used.
- Actions are pinned to a full commit SHA with the version in a comment.
- The macOS jobs run on the `xcode-27` runner and select the Xcode named by
  `XCODE_VERSION` at the top of the file. Change it there, to a version the
  runner image has; never lower a package's `swift-tools-version` to suit CI.
- Only SwiftPM's downloads are cached (sources and binary frameworks), not
  build output. A package's cache is replaced when its `Package.swift` or
  `Package.resolved` changes.

## Plain http

Remotes are raw IP addresses over plain `http`: the dev servers on localhost,
a server on the local network, and Tailscale's `100.x` addresses. App
Transport Security blocks plain http by default, so `project.yml` sets
`NSAppTransportSecurity` to let through exactly two kinds of address:

- `NSAllowsLocalNetworking`: this machine and the local network.
- An exception for `100.64.0.0/10`, the range Tailscale gives its machines.
  The local-networking setting does not cover it (tried on macOS 27: requests
  to a `100.x` address fail with error -1022 without this entry).

Everything else still needs `https`. Do not replace this with
`NSAllowsArbitraryLoads`. If remotes ever get host names or addresses outside
these ranges, add the narrowest entry that covers them. A player engine that
opens its own connections (VLCKit, MPVKit) is not subject to any of this.

## Dev servers

```sh
dev/servers up                 # server a on :8196, server b on :8296
dev/servers status
dev/servers offline a          # refused connections
dev/servers offline a --hang   # hanging connections, like a sleeping MacBook
dev/servers online a
```

Port 8096 is left alone: a real Jellyfin server may be running there, and it
is never to be used for testing. The dev servers and their films are shared by
every worktree on the machine, so taking one offline affects other sessions
using them; bring it back when you finish. Accounts and films are listed in
dev/README.md.
