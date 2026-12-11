# Potluck Player

Everyone brings their own films. Potluck Player is an app for Mac, iPad and
iPhone that shows several Jellyfin servers as one library. When a server is
offline, its films stay listed and are greyed out until it comes back.

The servers stay stock Jellyfin. All merging happens in the app.

**Status:** scaffold only. The app shows a placeholder screen and the packages
are empty.

## Layout

| Path | What it is |
| --- | --- |
| `project.yml` | The Xcode project definition, and the source of truth for it. `PotluckPlayer.xcodeproj` is generated from it and is not committed. |
| `App/` | The SwiftUI app for macOS, iPadOS and iOS. `App/TV/` has the screens of a first Apple TV version, a target of its own (`PotluckPlayerTV`). |
| `Packages/PotluckCore/` | Swift package with no interface code: `Remotes`, `HealthChecks`, `CatalogCache`, `Merging`, `WatchHistory`. Uses [jellyfin-sdk-swift](https://github.com/jellyfin/jellyfin-sdk-swift). |
| `Packages/PlayerKit/` | Swift package with the small `Player` interface and the two playback engines behind it, VLC and mpv. See [docs/player-engines.md](docs/player-engines.md). |
| `Packages/OrfisKit/` | The Send Feedback form, a copy of the MIT-licensed Swift package of Orfis, the service feedback is sent through. Not edited here: see `Packages/OrfisKit/VENDORED.md`. |
| `dev/` | Two Jellyfin servers in Docker with free sample films. See [dev/README.md](dev/README.md). |
| `scripts/` | Repository checks; `update-licences`, which writes the licences the app shows; `make-app-icon`, which draws the app icon; `compare-engines`, which plays the dev servers' films on each engine; and `tv-remote`, which presses the remote's buttons in an Apple TV simulator. |
| `docs/` | Write-ups: the comparison of the playback engines, and [releasing to TestFlight](docs/release.md). |

## Requirements

Xcode 27 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`), and for the dev servers Docker and ffmpeg.

## Build and run

```sh
xcodegen generate            # after cloning and whenever project.yml or the file list changes
open PotluckPlayer.xcodeproj
```

Change project settings in `project.yml`, never in Xcode: the generated
project is overwritten.

From the command line:

```sh
# iPad simulator
xcodebuild -project PotluckPlayer.xcodeproj -scheme PotluckPlayer \
  -destination 'platform=iOS Simulator,name=iPad (A16)' build

# Apple TV simulator
xcodebuild -project PotluckPlayer.xcodeproj -scheme PotluckPlayerTV \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (4th generation)' build

# Mac, signed by the project's team (needs that team's account in Xcode → Settings → Accounts,
# and this Mac registered on the team; -allowProvisioningDeviceRegistration registers it)
xcodebuild -project PotluckPlayer.xcodeproj -scheme PotluckPlayer \
  -destination 'platform=macOS' -allowProvisioningUpdates build

# Mac, without the team's account: runs, but with no iCloud, Keychain sharing or sandbox
xcodebuild -project PotluckPlayer.xcodeproj -scheme PotluckPlayer \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS= build
```

The app has the iCloud (CloudKit) and Keychain sharing capabilities turned on.
To build under another Apple developer team, change `DEVELOPMENT_TEAM`, the
bundle identifier in `project.yml`, and the identifiers in
`App/PotluckPlayer.entitlements`.

## Tests

The packages are tested from the command line, with no simulator:

```sh
swift test --package-path Packages/PotluckCore
swift test --package-path Packages/PlayerKit
swift test --package-path Packages/OrfisKit
```

## CI

GitHub Actions (`.github/workflows/ci.yml`) checks every pull request to
`main` and every push to `main`:

- the licence headers (`scripts/check-license-headers`);
- the tests of both packages;
- that the app builds, unsigned, for the Mac and for an iPad simulator;
- that the release archive builds, unsigned, and has only the mpv engine.

Releases to TestFlight are built by Xcode Cloud from a `v*` tag:
[docs/release.md](docs/release.md).

CI has no Jellyfin servers and no signing certificates, so the tests against
the dev servers and the signed builds are run on a developer's machine only.

## Dev servers

```sh
dev/servers up          # two Jellyfin servers on ports 8196 and 8296, with films
dev/servers offline a   # take one offline
dev/servers online a    # and bring it back
```

More in [dev/README.md](dev/README.md).

## Licence

[MPL-2.0](LICENSE), the same as Swiftfin and jellyfin-sdk-swift. Every source
file carries the MPL header; `scripts/check-license-headers` lists any that do
not.
