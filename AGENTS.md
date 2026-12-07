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
  `Merging`, `WatchHistory`; one test target, `PotluckCoreTests`.
- `Packages/PlayerKit/`: the `Player` protocol, `PlayerEvent` and
  `PlayerFailure`.
- `dev/`: `dev/servers` and its Docker Compose file. See dev/README.md.

## Build, test and run

On a shared machine managed by worktrees, run every build and test run through
the shared slot: `worktrees run --slot gate -- <cmd>`.

```sh
xcodegen generate

# Tests, no simulator
swift test --package-path Packages/PotluckCore
swift test --package-path Packages/PlayerKit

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

**A picture of the Mac app.** A terminal usually has no screen-recording
permission, so a debug build can save its own window:

```sh
open -n --env POTLUCK_SNAPSHOT="$PWD/mac.png" '.build/xcode/Build/Products/Debug/Potluck Player.app'
```

It writes the PNG about two seconds after launch and keeps running. Use the
ad-hoc build above for pictures: a team-signed build is sandboxed and can only
write inside its own container (`~/Library/Containers/com.penard.potluckplayer`),
which a terminal is usually not allowed to read.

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
