# Potluck Player: instructions for agents

Potluck Player is a SwiftUI app for Mac, iPad and iPhone, with a first
version for the Apple TV, that merges several stock Jellyfin servers into one
catalog. All merging and all state live in the
app; servers are only a library. README.md has the overview.

## Rules

- **The repository is public.** Never commit IP addresses, tokens, logins or
  Tailscale details. Real servers are configured on devices only. The dev
  servers' throwaway accounts on localhost (dev/README.md) are the one
  exception, and no real password goes anywhere in the repository. The
  Orfis product keys in `App/Model/Feedback.swift` are not secrets: see
  "Feedback (Orfis)".
- **Swiftfin, jellyfin-sdk-swift and Jellyswarrm are references only.** Read
  them; never work in them or send changes to them.
- **Servers stay stock Jellyfin.** Nothing in this repository changes a server
  beyond the dev servers' own setup.
- **`Packages/PotluckCore` has no interface code** (no SwiftUI, UIKit or
  AppKit) and its tests run with `swift test`, with no simulator.
- **Playback engines stay behind `PlayerKit`'s `Player` protocol.** Nothing
  outside the player package imports an engine's library.
- **A release has no VLC in it.** The scheme archives the target
  `PotluckPlayerRelease`, which must never link `PlayerKitVLC`. See
  "Playback engines".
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
- **`Packages/OrfisKit` is a vendored MIT package** that keeps its own
  header (`// SPDX-License-Identifier: MIT`). Never give its files the MPL
  header; the check skips the folder.
- `scripts/check-license-headers` lists tracked source files with no header.
  Run it before committing.

## Licences of the libraries

The app shows its own licence and every library's in About & Licences (the
servers screen; on the Mac also the app menu). The LGPL libraries in the
playback engines make this a condition of giving the app to anyone.

- `App/Resources/Licences/` (`licences.json` and `texts/`) is written by
  `scripts/update-licences`. Never edit it by hand.
- **After copying `Packages/OrfisKit` again, run `scripts/update-licences`
  too.** OrfisKit is in no `Package.resolved`; the script lists it from its
  `LICENSE` and the revision in `Packages/OrfisKit/VENDORED.md`, and
  `--check` fails when that revision is not the one the list was written
  from.
- **After any change to a `Package.resolved`, run `scripts/update-licences`
  and commit what it writes.** It needs the network and the package
  checkouts (build the app once). CI runs `scripts/update-licences --check`
  and fails when the list no longer matches the pins.
- The script also writes `ci_scripts/Package.resolved`, every package's pin
  in one file, which Xcode Cloud and CI's release archive build from (see
  "Xcode Cloud"). Never edit it by hand either.
- The libraries inside MPVKit's binaries have no licence files, so the
  script has a table of them (`LIBRARIES`). It stops when MPVKit links a
  binary the table does not know or takes one from a different build; look
  up what the new build is made from (the build repository's own
  `main.swift` names the version) and update the entry.
- **Thanks**, in the same screen, come from `App/Resources/Acknowledgements.json`
  (edited by hand, read by both targets): each project names the libraries
  of `licences.json` it covers, and `notThanked` the rest. `--check` fails
  when a library is in neither, so a new library means a line there too.
  The screen's In Use section gives the engine's version from
  `licences.json` and each server's Jellyfin version
  (`RemoteStore.jellyfinVersion`, `/System/Info/Public` with no token).
- The screen leaves out the libraries of an engine that is not built in.
  For VLC it lists VLCKit only, not the libraries inside it: see
  docs/release.md before putting VLC in a build that goes to other people.

## Layout

- `project.yml`: Xcode project definition (XcodeGen).
- `ci_scripts/`: what Xcode Cloud runs. See "Xcode Cloud" under CI.
- `App/`: the app, for macOS, iPadOS and iOS, built by two targets that
  differ only in the engines they link: `PotluckPlayer`, for every day, and
  `PotluckPlayerRelease`, for archives (see "Playback engines"). Bundle ID
  `com.penard.potluckplayer`; iCloud (CloudKit) and Keychain sharing are on in
  `App/PotluckPlayer.entitlements`.
  - `App/Model/`: `AppModel` wires the core together and holds what the
    screens show (`Shows.swift` has its part for shows and the "Continue
    Watching" row, `Favourites.swift` its part for favourites,
    `Playlists.swift` its part for playlists);
    `Feedback.swift` configures Send Feedback and is the only place with
    Orfis's keys and addresses; `LoginStorage` picks the
    Keychain or, in a debug build without entitlements, a file;
    `PosterLoader` keeps posters on the device.
  - `App/Playback/`: `PlaybackModel` plays the nearest copy and carries on
    from another when it fails; `Engine.swift` is where the app's screens get
    a player and its picture, on the engine chosen in the servers screen
    (`EngineSetting`, mpv unless changed).
  - `App/Screens/`: the home screen's rows, the grids of films, shows and
    search with their filters, the genre, person and collection pages, a
    film's page, a show's page with its seasons and episodes, the servers
    screen, the player, About & Licences. See "Browsing". Screens say
    "server" where the code says "remote".
  - `App/Assets.xcassets`: the app icon, a cooking pot with a play button
    cut out of it, drawn by `scripts/make-app-icon` (never edit its PNGs
    by hand; `design/icon/` keeps the other concepts). The iPad and iPhone
    icon has dark and tinted versions. `App/PrivacyInfo.xcprivacy`: the
    privacy manifest App Store Connect asks for.
- `App/TV/`: the Apple TV app's own screens and entry point, built by the
  `PotluckPlayerTV` target. See "Apple TV" below.
- `Packages/PotluckCore/`: modules `Remotes`, `HealthChecks`, `CatalogCache`,
  `Merging`, `WatchHistory`, `Search`, each building on the ones before it,
  and `Downloads` (its own product, `PotluckDownloads`, which the TV leaves
  out); one test target, `PotluckCoreTests`; and `potluck-catalog`, a command-line
  tool that lists the merged catalog, films and shows.
- `Packages/PlayerKit/`: two modules. `PlayerKit` has the `Player`
  protocol, `PlayerEvent` and `PlayerFailure`; the mpv engine in
  `Engines/MPV` (MPVKit); `PlayerEngine.makePlayer()` to create a player,
  `PlayerView` to show its picture, and `FallbackPlayback` to play the file
  as it is first and the server's converted version second. `PlayerKitVLC`
  has the VLC engine (VLCKit) and `VLCEngine.install()`, which adds it to
  `PlayerEngine`. Both engines are prebuilt LGPL binaries. `AirPlay` and
  `AirPlayPlayer` (`Engines/AVFoundation`) are AirPlay's: the button, the
  device chosen, and the AVPlayer used while sending (not on the Apple TV);
  `PictureInPicture` there is the iPhone's and iPad's Picture in Picture
  window, which the same AVPlayer feeds.
- `Packages/OrfisKit/`: the Send Feedback form and what sends it, a copy of
  Orfis's Swift package. Only the app target uses it. Never edited here: see
  "Feedback (Orfis)".
- `App/Debug/`: debug builds only. The Debug menu with the engine switch, the
  player test screen, and the run behind `scripts/compare-engines`.
- `cloudkit/schema.ckdb`: the iCloud schema, and `scripts/cloudkit-schema`
  to compare it with the container. See "iCloud schema".
- `docs/player-engines.md`: the engine comparison and how to repeat it.
- `docs/release.md`: what is ready for TestFlight and the steps that need
  the Apple account's owner. The version and build number are in
  `project.yml` only.
- `dev/`: `dev/servers` and its Docker Compose file, and `dev/vm-servers`
  with its example config. See dev/README.md. `dev/tv/` is the code behind
  `scripts/tv-remote`.

## Build, test and run

On a shared machine managed by worktrees, run every build and test run through
the shared slot: `worktrees run --slot gate -- <cmd>`.

```sh
xcodegen generate

# Tests, no simulator
swift test --package-path Packages/PotluckCore
swift test --package-path Packages/PlayerKit
swift test --package-path Packages/OrfisKit

# The first, plus the tests against the dev servers (they must be up)
POTLUCK_DEV_SERVERS=1 swift test --package-path Packages/PotluckCore

# The same, plus the tests of shows against the servers on the virtual
# machine (they must be up, with `dev/vm-servers tunnel` open)
POTLUCK_VM_SERVERS=1 swift test --package-path Packages/PotluckCore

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

# App on an Apple TV simulator (its own scheme; see "Apple TV")
xcodebuild -project PotluckPlayer.xcodeproj -scheme PotluckPlayerTV \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (4th generation)' -derivedDataPath .build/xcode build
```

The signed Mac build needs the team's Apple account in Xcode → Settings →
Accounts, and the Mac registered as a device on the team (ask the person
before adding `-allowProvisioningDeviceRegistration`: it uses a device slot). Without it, add `CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS=` in
place of `-allowProvisioningUpdates`: the app runs, with no iCloud, Keychain
sharing or sandbox.

**Tests against the dev servers** are skipped unless `POTLUCK_DEV_SERVERS=1`
is set. They take server a offline twice, for under a minute in all, and
bring it back; other sessions using the servers will notice. One sets the
`viewer` account's played state on a few films and clears it afterwards, so
never point them at a server someone watches films on. They look for
the films in dev/README.md by title and ignore any others, so adding films to
a dev server does not break them.

**Tests against the servers on the virtual machine** are skipped unless
`POTLUCK_VM_SERVERS=1` is set. They are the only tests with real shows
(servers a and b have none), and they only read: no server is taken offline
and nothing is written to one. They reach the servers through the tunnel and
name no show; they check what holds for any library split between servers.

**What `swift test` cannot reach.** The Keychain store
(`KeychainCredentialStore`) and iCloud sync (`CloudKitWatchHistorySync`) need
the app's entitlements, so they only work in a team-signed app. Tests use
`InMemoryCredentialStore` and a stand-in for iCloud instead.

**A picture of the Mac app.** A terminal usually has no screen-recording
permission, so a debug build can save its own window:

```sh
open -n --env POTLUCK_SNAPSHOT="$PWD/mac.png" '.build/xcode/Build/Products/Debug/Potluck Player.app'
```

It writes the PNG about two seconds after launch and keeps running. It
draws the window itself, without what the window server adds: a selected
sidebar row or segment comes out solid black. The simulators'
`xcrun simctl io booted screenshot` has no such gap, and neither has a macOS
virtual machine's own screen capture (Parallels: copy the ad-hoc app in with
`tar … | prlctl exec <vm> 'tar -x …'`, start it as the logged-in user with
`launchctl asuser`, then `prlctl capture <vm> --file mac.png`). Use the
ad-hoc build above for pictures: a team-signed build is sandboxed and can only
write inside its own container (`~/Library/Containers/com.penard.potluckplayer`),
which a terminal is usually not allowed to read.

## Driving the app from a terminal

A debug build does things at launch when asked through its environment
(`App/Model/LaunchRequests.swift` lists them all). With `open`, pass each as
`--env NAME=value`; with `xcrun simctl launch`, export it as
`SIMCTL_CHILD_NAME`.

```sh
# Both dev servers added, Big Buck Bunny playing from second 60, and a picture
open -n --env POTLUCK_DATA_DIR=/tmp/potluck-data \
  --env POTLUCK_REMOTES='127.0.0.1:8196:viewer:potluck-dev;127.0.0.1:8296:viewer:potluck-dev' \
  --env POTLUCK_OPEN='Big Buck' --env POTLUCK_AUTOPLAY=1 --env POTLUCK_START=60 \
  --env POTLUCK_SNAPSHOT="$PWD/mac.png" --env POTLUCK_SNAPSHOT_DELAY=10,30 \
  --stdout /tmp/potluck.log '.build/xcode/Build/Products/Debug/Potluck Player.app'
```

- **Only launch an app you built in your own place**, never one from
  another place's or (main)'s `.build`. **Before launching with
  `POTLUCK_REMOTES`, run `codesign -dv` on the app**: it must say
  `Signature=adhoc` and show no `TeamIdentifier`. A team-signed build saves
  the servers it signs in to in the person's iCloud Keychain, and from there
  they reach all of their devices. Build ad-hoc (`CODE_SIGN_IDENTITY=-
  CODE_SIGN_ENTITLEMENTS=`) or use a simulator.
- `POTLUCK_SECTION=shows` shows the grid of shows. `POTLUCK_OPEN_SHOW='<part
  of a show's name>'` opens its page; with `POTLUCK_AUTOPLAY=1` and
  `POTLUCK_EPISODE=s1e3` it plays that episode. `POTLUCK_START=-20` starts 20
  seconds before the end, which reaches the countdown into the next episode.
  Servers a and b have no shows: use the servers on the virtual machine,
  through `dev/vm-servers tunnel`, and keep their titles out of the
  repository.
- `POTLUCK_VOLUME=25` (100, 50, 25 or 10) and `POTLUCK_NIGHT=1` set the
  player's own volume and night mode once playback starts;
  `POTLUCK_VOLUME_MENU=1` shows the Volume choices for pictures, as
  `POTLUCK_QUALITY_MENU` does. The setting goes in as launch arguments:
  `-playerVolume 50 -nightMode 1`.
- `POTLUCK_RATE=1.5`, `POTLUCK_SLEEP=<minutes>|end` and `POTLUCK_CHAPTER=3`
  set the speed, the sleep timer and a chapter once playback starts. The
  languages setting goes in as launch arguments: `-preferredLanguages es,en
  -subtitleMode always` (`off`, `forcedOnly`, `foreignAudio`, `always`).
- `POTLUCK_SERVER_ENCODING=videotoolbox` pretends every server's
  Transcoding settings, for the colour warnings of HDR films (see "HDR and
  Dolby Vision").
- `POTLUCK_QUALITY=3mbps` (`original`, `20mbps`, `10mbps`, `6mbps`,
  `3mbps`, `1.5mbps`, `720kbps`, `audio`) plays at that quality whatever the
  network, as if chosen from a Play button or the player: every playback
  until the app quits. The setting per network goes in as
  launch arguments: `-qualityAtHome 3mbps -qualityAway 720kbps`.
  `POTLUCK_QUALITY_AT=15:original` changes it 15 seconds after playback
  starts, as the menu would (`automatic` too); several go joined by `,`
  (`15:3mbps,30:audio`). `POTLUCK_PLAY_MENU=1` shows a film's (or a collection's) Play
  button's "Play At" choices in a popover, for pictures; on the TV, hold
  Select on Play (`hold:select`), and with `scripts/touch`, `press=Play`.
  `POTLUCK_QUALITY_MENU=1` shows the Quality choices once a stream plays,
  for pictures: a SwiftUI menu cannot be opened from code, so on the Mac,
  iPad and iPhone they come in a popover beside the Quality button, with
  the menu's own items; on the TV it is the panel's Quality tab.
- `POTLUCK_REMOTES` also takes addresses with a scheme or a path: an entry
  that starts with `http://` or `https://` is `<address>|name|password`
  (`https://demo.example/jellyfin|review|pw`), the old
  `host:port:name:password` still works, and entries are joined by `;`.
- `POTLUCK_ADD_SERVER='https://jellyfin.example.com/jellyfin'` opens the
  add-server form with that in Host, as if pasted. With
  `POTLUCK_QUICK_CONNECT=1` it starts Quick Connect and shows the code, and
  `POTLUCK_QUICK_CONNECT_APPROVE='viewer:potluck-dev'` approves it after
  eight seconds (`POTLUCK_QUICK_CONNECT_APPROVE_DELAY`) in a dev account's
  sign-in of its own, so the code never leaves the app. Dev servers only.
- `POTLUCK_SCREEN=about` opens About & Licences, and `=servers` the servers
  screen; `=addresses` the addresses of the first server that has several
  (sign in to server a at `127.0.0.1` and at `localhost` for two).
  `=feedback` opens Send Feedback, when the build is pointed at a laptop's
  Orfis (see "Feedback (Orfis)").
- The app's log goes to standard output in a debug build, and always to the
  system log: `/usr/bin/log show --last 5m --info --predicate 'subsystem ==
  "com.penard.potluckplayer"'` (in zsh, plain `log` is a shell command).
  The developers also read it when a person sends a bug report, so it never
  holds a token, a password, a stream address, a username or a title; keep
  it that way. A film, show or episode is named by `Log.labels` (`film
  tmdb-3fa2c1`, `episode s1e3 of show tvdb-91be07`: the kind of ID and a
  hash salted per launch, `LogLabels` in the core), a server by
  `AppModel.logName`, never by an address. An engine's own failure text is
  left out too: it can hold the stream's address or the file's name.
  `scripts/check-log-titles` flags log lines that interpolate a suspect
  name; CI runs it.
- **No window after `open`?** macOS may be restoring a saved state with no
  windows. Add `--args -ApplePersistenceIgnoreState YES` at the end.
- **Which engine played** is in the log (`Engine: VLC`). `-playerEngine vlc`
  or `mpv` as a launch argument picks it for the app's own player too.
- **Showing failover with mpv** takes a seek: it buffers minutes ahead, so
  after stopping a server use `POTLUCK_SEEK=<seconds after launch>:<position>`
  to jump past what it already holds.
- **Logins in an ad-hoc build** go to a file in the data folder
  (`debug-logins.json`), since the Keychain needs the team's entitlements. A
  release build without entitlements keeps them in memory only.
- **The team-signed build** uses the Keychain and CloudKit, and the log's
  first line says so (`Logins: iCloudKeychain. iCloud history: on.`). To
  start it from nothing, point `POTLUCK_DATA_DIR` at a new folder inside its
  container (`~/Library/Containers/com.penard.potluckplayer/Data/tmp/…`); the
  remotes still arrive from the Keychain and the history from iCloud, which
  is the check that both work.
- **Local network.** A server on the local network or in a virtual machine
  is only reachable after the person allows "Potluck Player" under System
  Settings → Privacy & Security → Local Network. Until then requests fail
  with "The Internet connection appears to be offline".

**Touching the iPad or iPhone app from a terminal.** `scripts/touch` starts
the app in a booted iPad or iPhone simulator through a UI test
(`dev/touch/`), taps, drags the player's time bar and saves pictures:
the way to check a gesture, which launch requests cannot make.

```sh
worktrees run --slot gate -- scripts/touch 'iPad (A16)' \
  wait=14,tap=0.5:0.4,tap=0.5:0.495,hold=thumb>0.55:0.89 \
  .worktrees-attachments/agent POTLUCK_DATA_DIR=/tmp/potluck-touch \
  POTLUCK_REMOTES='127.0.0.1:8196:viewer:potluck-dev' POTLUCK_OPEN='Big Buck' POTLUCK_AUTOPLAY=1
```

- The runner waits for the app to settle before each touch, long enough
  for the player's controls to hide while a film plays: pause it first
  (the second tap above) when a step needs them.
- A drag on the time bar acts from where it starts: `thumb` starts on the
  thumb. A point as `x:y` in the window, above or below the bar, slows
  the drag (fine scrubbing).
- The log says `Seek to <time>` when a seek is asked for.
- `player=paused` and `player=playing` check the player's own button,
  `moving` and `still` its time, `expect=<name>` that something shows;
  `scripts/touch` lists every step.
- **User stories**: `scripts/ipad-stories <simulators> <folder> [story …]`
  plays the ones in `dev/touch/stories/` (a first launch, a server going
  away, headphones unplugged, …), each with its steps, checks and
  pictures. Two simulators share them out. Some take a dev server offline
  for under two minutes and bring it back. `data=<folder>` starts one with
  the files of `dev/touch/data/<folder>` as the app's data (0.9.3's
  downloads, a stand-in show). Steps for what a person sees or
  does with a keyboard: `picture=16:9` measures the film on the screen,
  `awake` and `asleep` say whether the screen may sleep
  (`POTLUCK_SCREEN_STATE=<file>`, which the runner sets), `key=`, `moved=30`,
  `focused=<field>`, `front=<button>` (nothing covers it). Written for the
  iPad: on an iPhone a tap can land on the keyboard over the form.
- **A server that gets things wrong**, without taking a dev server from
  other sessions: `through=a hang:Tears of Steel` has the app reach server a
  through `dev/stand-in`, a localhost proxy that refuses, hangs, slows,
  delays or spoils what is asked of it (its own help lists the faults;
  `@20-50` are seconds after the first video was asked for).
  `logged=`, `logged*1=` and `unlogged=` check the app's log, kept as
  `app.log` with `stand-in.log` beside the pictures. `damage=30` and
  `remove=30` spoil the downloaded files at that second. Such a story resets
  the simulator's keychain before and after.
- **A show without the virtual machine**: `through=a show` gives the server a
  pretend one, "Potluck Test Show", two seasons of two episodes, each
  playing Big Buck Bunny (`show=1` on one server and `show=2` on the other
  split it by season).
- `row=Sintel>left` swipes a list's row, `row=Sintel>Big Buck` drags it while
  the list is edited, `order=Big Buck>Sintel` checks which is above.
- `slide=0.5:0.3>0.5:0.75` slides over the picture, `mini=playing` (or
  `paused`, `none`, `tap`) checks the mini player in the corner; while it is
  there `mark`, `moved`, `moving` and `still` read its time.
- `button=<name>` taps a button by its accessibility label (`button=Picture
  in Picture`), `home` sends the app to the background (the home
  gesture; this is how automatic Picture in Picture is checked) and
  `activate` brings it back.
- `POTLUCK_WINDOW=third|half|twothirds|<points>` lays a debug build out at
  a Split View width on the iPad, beside a stand-in for the other app,
  with Split View's size class: a terminal cannot open Split View in a
  simulator. Menus can spill over the stand-in, which a real split would
  not let them. `full,15:third,20:half` changes it 15 and 20 seconds after
  launch, as dragging the divider would.

## Apple TV

The Apple TV app is the target `PotluckPlayerTV` (scheme of the same name),
with the same bundle ID as the app for the other platforms. The first
TestFlight is for the iPad, iPhone and Mac only: **nothing done for the TV
may change how the other app builds or behaves.**

- **It shares everything but the screens.** `AppModel`, `PlaybackModel`,
  the core and `PlayerKit` are the same code. `project.yml` lists the files
  of `App/` the TV target leaves out (the other platforms' entry point,
  screens and debug screens); the other target leaves out `App/TV`. A view
  both need goes in a file both build (`App/Screens/Posters.swift`,
  `Formatting.swift`, `SignInProblem.swift`, `FlowLayout.swift`,
  `FilterForm.swift`), and what both browsing screens say of the catalog
  (`PersonCredits`, the count lines) in `App/Model/Browse.swift`.
- **It browses as the other platforms do.** Tabs along the top: Home,
  Films, Shows, Search, Servers (`TVTab`, kept in `AppModel.tvTab`;
  `AppModel.tab` stays at home on the TV, since one navigation, `path`,
  goes over every tab). Home has the other app's rows from
  `BrowseSnapshot`, each ending in a "See All" card, and the genres as
  buttons. Films, Shows and Search are grids with a Sort menu and a
  Filters button above them (`TVGridControls`); the filters are the other
  platforms' `FilterForm` in a sheet (age ratings on a page of their own,
  since tvOS has no disclosure groups), kept per grid as there. Search is
  `.searchable` over `AppModel.searchText`. Every `Route` has a TV screen
  (`App/TV/TVBrowseScreens.swift`); `.downloads` says downloads are kept
  elsewhere. A film's and a show's page end with its collections, genres,
  directors and writers as buttons, the cast and More Like This.
- **Everything is reached by moving the focus with the remote.** Something
  that cannot take the focus cannot be scrolled to or pressed: text that
  must be read in full is made focusable (the licence texts), and a row
  narrower than the screen gets `.focusSection()` on a full-width frame, or
  moving down from the far right misses it. A disabled button cannot take
  the focus, so an episode that cannot be played stays enabled and does
  nothing when pressed; holding it still offers "Mark as Watched".
- **The player has one thing in focus, the picture** (`TVPlayerScreen`):
  press to pause, left and right to skip 10 seconds back and 30 forward
  (five minutes each way while paused), down for subtitles, the back button
  to hide what is over the picture and then to close. A message with
  buttons (a server that stopped, the next episode) takes the focus while
  it is up. It is a full-screen cover so that the remote's back button
  belongs to it.
- **An Apple TV app may only keep files in its caches**, which the system
  may empty while the app is not running. `AppModel.dataDirectory` uses the
  caches there. Nothing is lost for good: logins are in the Keychain, watch
  history comes back from iCloud, catalogs from the servers.
- **Servers arrive by themselves.** Remotes added on the person's other
  devices come through iCloud Keychain, which is what the empty library and
  the Servers tab say first. The Servers tab can also add one; an address
  and a password typed with the remote are slow, and the TV offers a nearby
  iPhone's keyboard for them.
- **No browser.** About & Licences shows addresses as text.
- **No Send Feedback.** OrfisKit is not built for tvOS. The TV target
  leaves out `App/Model/Feedback.swift` and `App/TV/TVFeedback.swift`
  stands in for it, sending nothing; the licence list leaves OrfisKit out
  on the TV (`platforms` in `scripts/update-licences`).
- **No downloads.** The TV target does not link `PotluckDownloads` and
  leaves out `App/Model/Downloads.swift` and `App/Screens/DownloadViews.swift`;
  the code it shares with them (`AppModel`, `PlaybackModel`) has the
  download parts under `#if !os(tvOS)`. See "Downloads".
- **When the app goes to the background** (the TV button), playback is
  closed and the place saved.
- **Both engines are built in, as on the other platforms**, and both play
  in the simulator; mpv is the default. docs/player-engines.md has what was
  tried.
- **Its icon is layered**: `App/TV/Assets.xcassets` has the brand asset
  `App Icon & Top Shelf Image`, drawn by `scripts/make-app-icon` with the
  other platforms' icon. The background, the pot (its play button cut
  through to the background) and the lid are three layers that move apart
  under the focus; the Top Shelf images are the pot on the background.

**Pressing the remote from a terminal.** `scripts/tv-remote` starts the app
in a booted Apple TV simulator, presses the buttons it is given and saves
pictures. It is the way to check focus, which launch requests cannot show.
The launch requests work too, through `xcrun simctl launch` or as
`NAME=value` after the script's other arguments.

```sh
xcrun simctl boot 'Apple TV 4K (4th generation)'
worktrees run --slot gate -- scripts/tv-remote 'Apple TV 4K (4th generation)' \
  wait:8,shot:films,down,down,select,wait:2,shot:title,select,wait:8,shot:playing,select,right,wait:2,shot:paused \
  .worktrees-attachments/agent \
  POTLUCK_REMOTES='127.0.0.1:8196:viewer:potluck-dev;127.0.0.1:8296:viewer:potluck-dev'
```

- At the top of the first screen, `menu` leaves the app for the TV's home
  screen. Reach the tabs with `up`.
- Logins are in the simulator's Keychain, not in `POTLUCK_DATA_DIR`: a new
  data folder still has the remotes of earlier runs. `xcrun simctl keychain
  <simulator> reset` removes them (only on a simulator you booted).
- The simulator reaches the servers on the virtual machine at their own
  address, without the tunnel. Use that to show failover: through the
  tunnel a stopped server still accepts connections, and the engine does
  not see it go.
- The dev servers' Big Buck Bunny files are small enough for an engine to
  hold whole, so stopping their server changes nothing. Use the "Large
  File" film (server a only) for a server that stops and comes back.
- A machine may have the tvOS SDK without a simulator for it:
  `xcodebuild -downloadPlatform tvOS` installs one.

## Playback engines

- **An app has VLC only when it links `PlayerKitVLC`.** The targets
  `PotluckPlayer` and `PotluckPlayerTV` do, and set `POTLUCK_VLC_ENGINE`,
  which makes `App/Playback/Engine.swift` call `VLCEngine.install()`.
  `PotluckPlayerRelease` does neither, and it is what the `PotluckPlayer`
  scheme archives: from Xcode's Archive menu, from `xcodebuild archive` and
  in Xcode Cloud, a release has mpv only with nothing to remember. Its
  build ends with a check that fails if anything of VLC's is in the app.
  `xcodebuild … build` builds `PotluckPlayer`, with both engines, in the
  Release configuration too.
- **A change to the app's target goes in the `App` template in
  `project.yml`**, which both targets are made from. Only the VLC engine
  may differ between them.
- **AVPlayer also plays while in Picture in Picture**: see "Picture in
  Picture". It is an `AirPlayPlayer` made `forPictureInPicture`, which
  never sends to a device.
- **AirPlay has a third engine, AVPlayer (`AirPlayPlayer`), used only
  while sending to an AirPlay device**: never a `PlayerEngine` case, never
  in the engine picker. `PlaybackModel` hands over to it when a device takes
  the picture and back when it is let go of; it plays the server's converted
  version (`RemoteConnection.airPlayStreamURL`), since the TV fetches it
  itself. **A download is sent as a server's copy of the same title**, when
  one is online (`PlaybackModel.onlineCopy`), and its file plays again when
  the picture is handed back or that server stops with no other left. With
  none online the AirPlay button is hidden (`offersAirPlay`); with a device
  already chosen it then plays here, except a file AVPlayer opens (MP4),
  which is given to AVPlayer as before. Not on the Apple TV.
  `POTLUCK_AIRPLAY='Living Room TV'` (and
  `POTLUCK_AIRPLAY_AT=15:40`) pretends a device in a debug build; never cast
  to a real receiver on the network without asking its owner.
  docs/player-engines.md, "AirPlay".
- **The app asks `Engine.available` for the engines it has**, never
  `PlayerEngine.available`: the first look at it is what installs VLC.
- **mpv starts no script, its own built-in ones included.** `load-scripts`
  covers only the scripts folder; mpv's built-in scripts (stats, console,
  auto_profiles, select, …) each have an option, all set to `no` in
  `MPVCore.scriptOptions`. On the Mac this build of mpv runs them under
  LuaJIT, and the hardened runtime of a signed build kills the app with
  `CODESIGNING` / `Invalid Page` the first time compiled Lua code runs: 0.6.0
  from TestFlight died seconds into a film. Debug and plain ad-hoc builds
  have no hardened runtime, so they never showed it. Never add `allow-jit`
  or `allow-unsigned-executable-memory` instead. The iPad, iPhone and TV
  builds of mpv have no Lua and none of these options. `MPVScriptTests`
  fails when an MPVKit update brings a script back; after updating MPVKit,
  also check its new built-in scripts against the list. To try a signed
  build's runtime locally: `xcodebuild archive -scheme PotluckPlayer
  -configuration Debug … CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS=
  OTHER_CODE_SIGN_FLAGS=--options=runtime` (`codesign -dv` says
  `flags=0x10002(adhoc,runtime)`).
- **mpv does not follow its layer's size by itself.** With this build
  (moltenvk) it reads the size only when the video is set up again, so
  after a turn or a resized window it went on drawing for the old one:
  small, off centre, or off the screen. `MPVSurfaceView` says when its size
  changes and `MPVCore.fit(to:)` has mpv set the video up again (a change
  of `video-aspect-override` too small to see), until `osd-width` and
  `osd-height` match. MoltenVK may give the layer its new size first, so
  the view compares with the size it last gave, never the layer's.
  `SurfaceSizeTests` and the stories 09, 26, 27 and 30 check it. VLC is
  not covered by them.
- **The linker setting `mpvFirst` in `Packages/PlayerKit/Package.swift`
  stays while both engines are built in.** VLCKit's library exports its own
  old FFmpeg; when both engines were one module, mpv was linked against it
  without the setting and quit the app the moment a player was created. It
  is now a setting of the `PlayerKitVLC` module, so whatever links VLC gets
  it. Since VLC moved to its own module, `swift test` for PlayerKit and the
  Mac's debug app both worked without it (tried on 2026-12-09, mpv playing
  a film); the iPad and the Apple TV were not tried, so it is kept. The
  test no longer catches its loss: after touching it, play a film on mpv in
  a debug build on each platform.
- `POTLUCK_ENGINES=vlc` or `=mpv` in the environment of a build leaves the
  other engine out of the package entirely (for measuring size, or once one
  is dropped). Releases do not depend on it.
- The Debug menu (the menu bar; on the iPad and iPhone also the ladybug
  button halfway down the right edge, which `POTLUCK_DEBUG_BUTTON=hidden`
  leaves out for pictures) switches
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
push to `main`, in four kinds of job:

- **Licence headers:** `scripts/check-license-headers`,
  `scripts/check-log-titles` (no titles or addresses in the log), and
  `scripts/update-licences --check` for the list of licences the app shows.
- **Tests:** `swift test` for `PotluckCore`, for `PlayerKit` and for
  `OrfisKit`, with `POTLUCK_DEV_SERVERS` and `ORFIS_TEST_API` unset.
- **App:** `xcodegen generate`, then `xcodebuild` with
  `CODE_SIGNING_ALLOWED=NO` for the Mac, for an iPad simulator, and for an
  Apple TV simulator (the `PotluckPlayerTV` scheme, `generic/platform=tvOS
  Simulator`, which needs the SDK only).
- **Release archive:** `ci_scripts/ci_post_clone.sh`, then `xcodebuild
  archive` for iOS, unsigned, from the pins in `ci_scripts/Package.resolved`
  with automatic resolution off, as Xcode Cloud builds. It is the only job
  that builds `PotluckPlayerRelease`, and it fails if VLC is in the app.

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

### Xcode Cloud

Xcode Cloud archives the app for iOS and the Mac and hands both to
TestFlight, on a `v*` tag or when started by hand. Its workflow lives in
App Store Connect and is the account owner's: never try to create, change
or start one. docs/release.md has the owner's steps. The repository's part:

- **`ci_scripts/ci_post_clone.sh`** is all Xcode Cloud runs of ours: it
  installs XcodeGen if it is missing, generates the project and copies
  `ci_scripts/Package.resolved` into it. Xcode Cloud only builds from pins
  inside the project, and a generated project has none. The script must stay
  executable, and it also runs on a Mac: `ci_scripts/ci_post_clone.sh`.
- **No environment variables and no secrets.** The workflow needs none, and
  the script reads none. Do not make a release depend on one: that an
  archive has mpv only comes from the scheme (see "Playback engines").
- **Build numbers are Xcode Cloud's own.** Nothing in the repository sets
  one for it; `CURRENT_PROJECT_VERSION` is for uploads by hand.
- **Not run there yet.** The script and an unsigned archive were tried on a
  Mac in a fresh clone; the first real run is the owner's.
- The Apple TV is not in it: docs/release.md, "Adding the Apple TV".

## Feedback (Orfis)

Send Feedback, in the servers screen beside About & Licences, sends a
person's message to the developers through Orfis, a separate service
(`https://orfis.otterly.digital`). The form is OrfisKit's `OrfisFeedbackView`.
A report holds the message, an optional reply email, the app's version and
the device type. A bug report also holds the last ten minutes of the app's
own log, which the form shows and lets the person leave out. A report that
cannot be sent is kept on the device and sent later.

- **`App/Model/Feedback.swift` owns the configuration**: the keys, the
  address, the log subsystem. Nothing else names them.
- **The two product keys in it are publishable and committed on purpose.**
  They route a report to Potluck Player and scope its rate limit; they
  unlock nothing. Do not move them out of the source or treat them as
  tokens. Anything else of Orfis's (admin logins, its `.env`, a development
  key) never goes in the repository.
- **A debug build never sends to the real Orfis**, and neither does a test.
  In a debug build the entry is hidden unless `POTLUCK_ORFIS_URL` and
  `POTLUCK_ORFIS_KEY` point it at an Orfis on this machine. A release build
  always shows it and sends to the real Orfis with the production keys.
- **`Packages/OrfisKit` is never edited here.** If the form or the sending
  needs a change, it is a change to Orfis, copied again as
  `Packages/OrfisKit/VENDORED.md` says.
- **A report never carries watch history, the list of servers, logins,
  posters or catalog files**, and no `licenseRef` or `userRef` is set.
- **Changing what is sent changes the privacy answers**: the collected data
  in `App/PrivacyInfo.xcprivacy` and the App Privacy step in docs/release.md.
- **The privacy policy** is `site/privacy.html`, published at
  `https://potluck-player.davidpena.online/privacy.html`. The app links to
  it beside About & Licences and, on the Mac, in the app menu; the Apple TV
  shows the address. `App/Model/PrivacyPolicy.swift` holds the address; App
  Review asks for the link inside the app (guideline 5.1.1(i)). The policy,
  the privacy manifest and docs/app-store.md's App Privacy answers say the
  same thing.

To try it against an Orfis on this machine (its API on
`http://localhost:4100`, with a development key made in its own database):

```sh
open -n --env POTLUCK_DATA_DIR=/tmp/potluck-data \
  --env POTLUCK_ORFIS_URL=http://localhost:4100 --env POTLUCK_ORFIS_KEY='pk_potluck-player_…' \
  --env POTLUCK_SCREEN=feedback '.build/xcode/Build/Products/Debug/Potluck Player.app'
```

On a simulator, whose form a terminal cannot type into,
`POTLUCK_FEEDBACK_SEND='bug:<message>'` (or `feedback:<message>`) sends a
report without the form and logs what became of it. An ad-hoc Mac build
keeps reports that are waiting in `~/Library/Application
Support/com.penard.potluckplayer/Orfis`, whatever `POTLUCK_DATA_DIR` says.

## A server's addresses

A remote can have several addresses: the server's name on the local network
at home and its Tailscale address away, say. A remote is still the server's
ID and the account's (`RemoteID`), never an address.

- **An address is a scheme, a host, a port and a path** (`RemoteAddress`):
  `http` or `https`, and the path Jellyfin is served under behind a reverse
  proxy (`/jellyfin`), empty for none. An address saved with no scheme is
  `http`; scheme and path are left out of the saved form when they are the
  defaults. The same server at http and at https is one remote with two
  addresses. Everything that builds a URL (connections, posters, streams,
  the AirPlay stream, health checks) takes them from `RemoteAddress.url`.
- **The form** (`AddressEntry`, in the core and tested there): a scheme
  picker, Host, Port (8096 for http, 443 for https, following the scheme
  until the person changes it) and Path. Host also takes a whole address,
  typed or pasted (`https://jellyfin.example.com`, `mac-mini.local:8096/jellyfin`,
  `[fd7a::1]:8096`, a browser's `…/web/#/home.html`); what it holds beyond a
  host wins over the other fields and is moved into them on a paste, on
  Return and on sending. The line under the fields says what it connects to.
  `RemoteAddress.parse` reads it. Port's keyboard on the iPad is the full
  one at its numbers: the number pad there is a popover, whose first tap
  outside only closes it.
- **Plain http to the internet is refused before anything is sent**
  (`RemoteAddress.needsHTTPS`: http to an address of kind `.other`), by the
  form, the store and `RemoteConnection`, so no token goes there: the form
  says to use https. See "Plain http".
- **What a failed sign-in says** (`SignInProblem`): a certificate the device
  does not trust (self-signed: said plainly; there is no way around it in the
  app, and none is to be added), the wrong scheme (the port is asked again
  with the other scheme, with no token, and the message says which one
  answers), something that is not Jellyfin (or Jellyfin under a path not
  given).
- **`Remote.addresses` is ordered, the first signed in at first**, and never
  empty. Signing in again to the same server and account at a new address
  adds it (and refreshes the token); signing in where another server answers
  is another remote. `RemoteStore.addAddress` adds one without a password,
  once the server there answers with the remote's server ID. The last
  address cannot be removed.
- **The local network wins.** `HealthMonitor` checks the address in use; when
  it stops answering, every address is tried before the remote counts as
  not answering (reconnecting, then offline: see "Offline after a grace
  window"). Every address is also tried each minute
  (`addressRecheckInterval`), and at once on `recheckAddresses()`, which the
  app calls when the network changes (`NetworkChanges`, `NWPathMonitor`) and
  when it comes to the front. Of the addresses that answer, one on the local
  network (`RemoteAddress.network == .local`: loopback, a `.local` or plain
  host name, 10/8, 172.16/12, 192.168/16, link-local, IPv6 unique local) is
  chosen over any other, even a faster one; Tailscale (`100.64.0.0/10`,
  `fd7a:115c:a1e0::/48`, `*.ts.net`) and anything else only when no local
  address answers. Among the same kind, the fastest. The response time shown
  is the chosen address's.
- **Everything goes through the address in use**: `RemoteStore.connection(for:)`
  (catalogs, history, playback) and posters (`AppModel.address(of:)`). Posters
  are kept on the device by path, not host, so they survive a change of
  address. A stream that stalls or fails is first carried on from the same
  server at another address, then from another copy as before.
- **Logins are shared with older builds through iCloud Keychain.**
  TestFlight build 10 reads one `address`; build 11 also `otherAddresses`.
  Both know an address as host and port, always over http. So those two
  fields hold only the addresses an older build can use as they are (http,
  no path), in order; when the remote has any other, the whole list goes in
  `addressList` too, which older builds ignore and this one reads first. A
  remote with no such address gets `Remote.placeholder`
  (`update-potluck-player.invalid`) in `address`: App Transport Security
  stops an older build's requests to it before they leave, so an older build
  shows the server offline and never sends its token over http to an https
  address. Keep every direction readable (`RemoteAddressTests`). An older
  build that signs in again writes back only what it knows, dropping
  `addressList`; the placeholder is never read back as an address unless
  nothing else is left.
- The log names the kind of network a server is reached on, never the
  address it switched to.

## Offline after a grace window

A server that stops answering is not offline at once: networks blip, above
all on an iPad away from home over Tailscale.

- **`HealthMonitor` checks every 5 s; a remote that answered and then does
  not is `.reconnecting(since:lastResponseTime:)`** for
  `Settings.offlineAfter` (45 s), checked every 2 s
  (`reconnectingInterval`), every address tried as usual, local first. Only
  when it has not answered for the whole window is it `.offline`. An answer
  ends the window at once, with no step through offline. `recheckAddresses()`
  (the app coming to the front, the network changing) starts the window the
  same way. Tests set the clock (`now:`), never sleep through a window.
- **No window without an answer first.** A remote that has not answered since
  launch (`.unknown`), or needs sign-in, goes straight to offline, so startup
  is what it was. There is no shortcut for a refused connection either: a
  server restarting or waking refuses for a moment too.
- **`isOnline` means answering at the last check; `isAvailable` also counts
  reconnecting.** A reconnecting remote's titles stay playable
  (`nearestCopy`, `isPlayable`), it stays a download source
  (`CopyChooser.ranked`, after every online remote), and Continue Watching
  keeps it. The catalog is not fetched from it, posters are not asked of it,
  and its blip does not make the catalog fetch again.
- **Failover does not wait for the window, and never goes to a reconnecting
  remote.** `MergedLibrary.nextCopy` asks `CopyChooser` with
  `answeringOnly`: after a copy fails, playback carries on from another
  address, then another copy on a server answering now, or waits for one
  (a playlist only for a while: see "A playlist skips what will not play"). The
  stall check and "another address" use `isOnline` too.
- **On screen** it is "Reconnecting…" with a yellow dot: the servers screen,
  the banner on Home (and the TV's), a title's server line. The servers
  toolbar button and the TV's Servers tab stay quiet. A switch over
  `RemoteHealth` must handle `.reconnecting`.
- **The log** says a server stopped answering and is reconnecting, answers
  again, or went offline after the window, with the kind of network only.

## Quick Connect

Jellyfin's Quick Connect (10.8 and later) signs in without a password: the
app shows a code, and the person approves it in Jellyfin on another device
where they are signed in (user settings → Quick Connect). It matters most on
the Apple TV, where typing a password with the remote is slow.

- **Offered when the server says it is on** (`GET /QuickConnect/Enabled`,
  asked with no token once the address has stayed the same for a moment);
  the password stays available beside it.
- **The flow is in the core** (`RemoteConnection.startQuickConnect`,
  `waitForApproval`, `finishQuickConnect`; `RemoteStore.startQuickConnect`
  and `finishQuickConnect`), tested against a stand-in server
  (`QuickConnectTests`) and, with `POTLUCK_DEV_SERVERS=1`, against server a.
  The code is asked for with the device ID the token will belong to (a
  remote's own when signing in to it again), the approval checked every
  three seconds until approved, cancelled (the person leaves the form or
  presses Cancel: the task is cancelled and the checks stop) or expired
  (the server forgets the code, or ten minutes), then the token is fetched
  with the secret and saved like a password sign-in: the same account on a
  server the profile has is that remote, with the address added.
- **The code and the secret never go in the log**, nor anywhere but the
  screen (the code) and the request (the secret).
- The dev servers have it on (Jellyfin's default). A debug build approves
  its own code as a dev account with `POTLUCK_QUICK_CONNECT_APPROVE` (see
  "Driving the app from a terminal"); `RemoteConnection.approveQuickConnect`
  is what does it. Never approve codes on the virtual machine's or a real
  server.

## Paused from outside

The play/pause button, Now Playing and the Picture in Picture window show
`PlaybackModel.phase`, which the app sets when it is asked to pause. The
system also stops playback without asking: headphones unplugged, a call,
Siri, an alarm, another app taking the sound.

- **mpv is not told.** It plays its sound through an
  `AVSampleBufferRenderSynchronizer`; the system sets that clock's rate to
  zero, the picture stands still, and mpv (its `pause` and `core-idle`)
  goes on calling itself playing. Until 0.9.0 the button did too.
- **The engine says so**: `PlayerEvent.paused` (and `.resumed`, when an
  AirPlay device's own remote starts it again). `MPVPlayer` watches its
  clock (`watchTheClock`): stopped, with nothing mpv knows of to explain it
  and the position standing still, it pauses mpv and sends the event. The
  position creeps on for the two seconds of sound mpv is ahead by, so this
  takes up to about three seconds. Every engine's clock is told of, and the
  one of the entry before stops up to two seconds into the next one in the
  background, where it used to pause it (story 114). So a clock known to be
  another's is left out (`ClockOwner`): one heard of before this player was
  made, or any other while this player's own runs. **A clock nothing is
  known of counts**: 0.9.7 heeded only a clock whose start it had heard, and
  a missed start would have hidden every stop after it.
  `AirPlayPlayer` compares AVPlayer's `timeControlStatus` with what the app
  asked for.
- **The system says so too, at once** (iPhone and iPad): `AirPlay` follows
  `AVAudioSession`'s route changes and interruptions and gives them to the
  playback as `SoundEvent`s; `SoundPolicy` (tested with `swift test`)
  decides. A lost output pauses for good. An interruption pauses, and plays
  on when it ends only if the system says so, the person has pressed
  nothing meanwhile, and it is not a picture in the background. An AirPlay
  device let go of is not a lost output: playback is handed back.
- **The screen** stays on while something plays, loads, waits for a server
  or counts down to the next entry (`PlaybackModel.keepScreenOn`, which
  follows `phase`, `ending` and `isAudioOnly`), and may sleep once paused,
  by whoever paused it, ended, failed or closed. Do not set it anywhere
  else by hand. Stories 15, 16, 19 and 24 check it.
- **VLC (debug builds) is not covered by the first**: it takes a pause
  nobody asked for as the end of the stream.
- **Trying it**: `POTLUCK_SYSTEM_PAUSE=15:unplug,25:interrupt,30:interruptionEnds`
  (also `interruptionEndsForGood`, and `halt`, the clock alone) stops the
  engine's clock from outside (`SystemPauseRehearsal`, debug builds) and
  posts the system's notifications, since a simulator has no headphones or
  calls. `SystemPauseTests` does the same to mpv. **Untried on a device**:
  real headphones, calls and Siri.

## Picture in Picture

On the iPhone and iPad (not the Mac, not the Apple TV), a film or episode
carries on in the system's Picture in Picture window when the app goes to
the background while it plays, or from the button in the player's top
bar.

- **mpv and VLC cannot be in the window**: they draw into layers of their
  own, and libmpv's render API has no Metal target (OpenGL or software
  only), so feeding it mpv's frames would mean drawing every frame in
  software. So the window is a sample-buffer layer
  (`PictureInPicture`, in PlayerKit), armed under the picture while
  something plays here, and when it opens `PlaybackModel` hands over to an
  AVPlayer, as for AirPlay: the stream is readied while mpv plays on, then
  playback moves at the position reached (about a quarter of a second on
  the dev servers) and AVPlayer's frames are copied into the window.
- **What AVPlayer plays**: the file as it is when it opens it (MP4, M4V,
  QuickTime), else the server's conversion at the quality in use (or 20
  Mbps when Original was asked for), else the conversion for TVs
  (`airPlayStreamURL`). A download plays from its file when it is an MP4;
  an original in another container cannot go into the window, and the
  player says so. A conversion is stopped as usual when it is left.
- **Back to the everyday engine** when the window closes, from where it
  got to, once the app is in front: its button for the full player, the
  "Show Here" button on the player, or the app coming back to the front
  after the window opened by itself. Opened with the button, it stays
  open while the person browses. Closed with its own close button, it
  pauses.
- **While in the window**: play, pause and skip from the window, Now
  Playing and the remote commands, the sleep timer (it pauses), history
  and failover (the next copy is asked for AVPlayer's kind of stream) all
  work. A list goes on to its next entry in the same window, with no
  countdown: the window outlives its `PlaybackModel`
  (`passOnPictureInPicture`, `adopt`), and the next entry starts on
  AVPlayer, its last frame staying up meanwhile. A file AVPlayer does not
  open after all is asked for again as the server's conversion. See "Next
  and Previous".
- **The background**: `UIBackgroundModes` `audio` is in the `App`
  template's Info only (YAML merge in `project.yml`; the Apple TV's
  Info.plist is unchanged). Without the window, going to the background
  pauses playback; being only inactive (Split View, Control Center, a
  notification) does not. A film on an AirPlay device plays on in the
  background and with the device locked (the TV fetches its own stream);
  a device let go of there leaves it paused here, since nobody sees the
  picture that comes back (`PlaybackModel.mayPlayHere`,
  `handBack(unseen:)`; stories 31 and 32, with the pretend device).
  **Untried on a device**: a real TV with the iPad locked.
- **No window while on an AirPlay device**, as with audio only: it is let
  go of and made again when the picture is handed back
  (`windowNeedChanged`). An armed one opened as the app left, and the
  list went on in it instead of on the TV.
- **The log** says when the window opens and closes and which engine
  plays; `Picture in Picture did not open (<domain> <code>)` gives the
  system's reason. A layer with nothing in it is refused
  (`PGPegasusErrorDomain -1003`), which is why the layer always holds at
  least a black frame on a clock.
- Tried in the iPad simulator only (button, home gesture, back to the
  app, an MKV through the conversion); not on a device.

## The mini player

Slid down (iPad, iPhone; a Minimize button on the Mac), the player is a
small picture in the bottom right corner that plays on, and the page behind
can be used. Not on the Apple TV.

- **`AppModel.isPlayerMini`** is all there is to it: `PlayerScreen` shows the
  same `PlaybackModel` either way. Only a person starting something, or
  bringing it back, makes it full: a list goes on in the corner.
- **The picture is one `Engine.view`, always in the same place in the view
  tree and drawn for the whole window.** On the way to the corner and in it
  the drawing is cut to the film's shape and scaled down
  (`PlayerScreen.picture(on:)`), so mpv is never set up again. Never give it
  another frame, or a second view: it would hiccup.
- **Where it goes is the core's** (`PlayerStage`, tested with `swift test`):
  the corner's size and place, how the picture follows the finger, and
  whether letting go minimizes (far enough, or a flick) or springs back.
  Only the view over the picture takes the slide, never the time bar, a
  button or a menu.
- **The full player's controls are never laid out from the window's
  measure**, only the picture and the corner are: inside the
  `GeometryReader` a menu opened on an iPad on its side hung the app
  (story 56).
- **It keeps clear of the tab bar and the keyboard** (`ContentView`'s
  `pageBottoms`), and every page gets room at its end to scroll out from
  under it (`cornerRoom`).
- **Everything that starts a title asks `AppModel.makeWay(for:)`**, never
  `playback == nil`: Play on what is in the corner brings it back full;
  another title closes it, its place saved, and plays full. In Downloads, a
  version picked by its name (`AppModel.play(_:isNamed:)`) takes the place of
  another version of the same title, at the place it had got to; Play on the
  title brings back whichever is in the corner. Removing the download that
  plays leaves it playing to its end: the file is open.
- In the corner `PlayerKeys` is gone and the keyboard is the page's; the
  status bar and the Mac's toolbar are back. What the full player says with
  a card (waiting, failed, the countdown, an AirPlay device) it says in a
  few words (`MiniPlayer`).
- VoiceOver minimizes with the escape gesture or an action on Close. With
  Reduce Motion nothing is animated.
- Stories 41 to 46, 51 to 53, 56 and 57.

## Coming back after a close

What was open in the player when the app was closed or ended comes back at
the next launch, **paused** at its place, full or in the corner as it was
(`App/Model/ComingBack.swift`). Not on the Apple TV.

- **`OpenPlayback`** (in the core) is what is kept, in `open-playback.json`
  in the data folder: IDs, the list with its shuffle's seed, the place,
  full or small. It is this device's own, never synced, and no part of the
  CloudKit schema. It is written on every start, pause, seek and change of
  size, and every two seconds of play.
- **Closing the player and reaching the end clear it.** Going to the
  background does not.
- **Nothing is opened until Play is pressed** (`PlaybackModel.waitsForPlay`):
  no stream, no engine at work, no server told, since a paused engine would
  take the sound from another app. The poster stands in for the picture.
- It waits up to ten seconds for the title to be playable; if it is not (its
  server is offline, the title is gone) the app opens as usual, with no
  message, and it may come back at a later launch. Watched further on
  another device since, it comes back there; finished there, not at all.
  Over a page the person has gone to already, it comes back in the corner.
- **A download** comes back too: the version the person had picked by its
  name (`OpenPlayback.version`), else the one that plays first; and one whose
  title no server has any more, from its file. Removed meanwhile, the title
  comes back from a server, or not at all when none has it.
- A launch request that asks for anything beyond a data folder and servers
  turns it off (`AppModel.mayBringBack`).
- Stories 48 to 50, 54, 58 and 59.

## The player's keys

Space, the arrows, ⌘← and ⌘→ and Escape are `PlayerKeys`'s, a view that is
there as long as the player is, never `keyboardShortcut`s on the buttons:
those go when the controls fade, and iPadOS gives plain arrows to its focus
system first. On the iPad they are `UIKeyCommand`s with priority over the
system; Escape alone is a SwiftUI shortcut (the system hands it to no
`UIKeyCommand`), and `pressesBegan` where a search behind the player takes
that. The stories 11, 22, 23, 25 and 28 check them.

## Split View, Slide Over and Stage Manager

The iPad app runs beside another app: there is no `UIRequiresFullScreen`,
every orientation is supported and it has one scene. Narrow, the browsing
screens use the tab bar (`.sidebarAdaptable`), and below 640 points the
player's top bar keeps Close, the title, Picture in Picture and AirPlay
and puts chapters, tracks, quality, volume, speed and the sleep timer in one More
menu. `POTLUCK_WINDOW` (above) shows it in a simulator.

## Next and Previous

What plays may be part of an ordered list, which the player goes through
with Next and Previous and with the countdown at the end of each entry.

- **One queue for the sitting** (`PlaybackQueue`, in the core, tested
  with `swift test`; `PlaybackSitting` in the app, its source `.playlist`,
  `.show` or `.collection`). A playlist (in order or shuffled once); a
  show's episodes, for every numbered episode outside the specials however
  it was started (made again from the catalog at each step, so new
  episodes join); a collection's films, in the collection's order (or shuffled
  once), when played from the collection's page (`AppModel.play(_:in:)`,
  `shuffle`) or from a film's page opened from it (the route before
  `.title` is `.collection`, `AppModel.collectionSitting`). A film started
  anywhere else plays alone: no buttons, no countdown.
- **Previous** (`PlaybackQueue.back`): more than five seconds in
  (`previousRestartsAfter`; `PlaybackModel.positionForPrevious`, which
  until the person seeks is no more than the time since the picture
  showed: an entry resumed from its place has only just begun), back
  to the start; else the entry before that
  can be played, stepping over what cannot and the other episodes of the
  file playing. Greyed at the first entry near its start.
- **Next** goes on at once to the next entry that can be played, or says
  why it cannot; greyed at the last. `covered` keeps the episodes a file of
  several has played, never an entry played as itself, so Next after
  Previous plays it again.
- Leaving an entry saves its place as closing the player does
  (`AppModel.playOn`); `Carryover` keeps the languages, speed, volume,
  night mode and sleep timer, and the quality lasts until the app quits (`sessionQuality`).
- **Where**: buttons either side of the skips on the Mac, iPad and iPhone
  (narrower in a narrow window, so five fit a third of an iPad), ⌘← and
  ⌘→ on a keyboard; next and previous track in Now Playing (AirPods, the Lock
  Screen, Control Center, the Mac's media keys) while there is a list; the
  Up Next tab of the Apple TV's panel. The Apple TV has no remote command
  for them: its app does not take Now Playing, and the remote's left and
  right stay the 10 and 30 second skips.
- **Away from the player** (iPhone, iPad) `EntryChange`, in the core, says
  how the list goes on. **Audio only or an AirPlay device with the app in
  the background or locked**, and **Picture in Picture**: an entry's end
  starts the next at once, with no countdown, and Next and Previous work (Lock Screen, headphones). An
  entry that cannot be played is stepped over there, since nobody sees the
  message; in front the player still says so and stops. **On an AirPlay
  device in the background** a download no server online holds is stepped
  over too (`PlaybackModel.nextStep`), since the device cannot fetch it; when
  nothing else is left, the list waits there for the app. The next entry
  goes to the same device even if the system names none between two streams
  (`Carryover.wasOnDevice`), and is paused here if it does not take the
  picture. **A picture in the background without the window**, which is
  paused, waits until the app is in front, and so does a window whose next
  entry is a download AVPlayer cannot open with no server online. The
  window's own controls have no next or previous. The sleep timer's "end
  of this" stops there as it does in front.
- **The silence between two entries is the danger**: in the background the
  app runs only because it plays sound. `BackgroundTime` holds a system
  background task from an entry's end until the next plays; leaving an
  entry (`finish(goingOn:)`) waits for no server and keeps Now Playing up;
  and mpv and VLC both make the audio session inactive as a stream closes,
  so it is made active again at the next one's first sound
  (`AirPlay.keepSoundActive`; the log gives the code if it is refused).
- **After audio only, the background takes sound alone**: the next entry
  is asked for at audio only whatever the setting for its server's
  network, and a download with a picture plays its sound (mpv made in the
  background has its picture off) until the app is in front.
- Tried in the iPad simulator, in the background by the home gesture, on
  mpv and VLC, streams and downloads, and with the pretend AirPlay device
  (stories 34 and 35). The simulator suspends nothing and
  has no lock: **untried on a device** are a locked screen, the Lock
  Screen's and headphones' buttons, a slow server between entries, a real
  TV going from one entry to the next with the iPad locked, and another
  app's sound coming back in the gap.
- The log says the entry's number and the list's length, never a title.
- `POTLUCK_PRESS=12:next,24:previous` presses them, that many seconds
  after playback starts; `POTLUCK_FROM_COLLECTION=Blender` with
  `POTLUCK_OPEN` opens the film from the collection's page. Dev server a
  has the collection "Blender Open Movies" (dev/README.md).

## A playlist skips what will not play

A playlist (in order or shuffled, the shows and seasons in it too) goes on
past a title that does not play. **A lone film, and a show or a collection
played as itself, do not**: they wait for their server, or say what is wrong,
since jumping past an episode can spoil a story.

- **The decision is the core's** (`PlaybackTrouble`, tested with `swift
  test`): `Stream` says whether to leave a stream whose picture does not
  move, `Stuck` what to do once no other copy is left. `PlaybackModel`
  measures the times and acts (`checkForStall`, `copyFailed`, `noCopyLeft`,
  `actOnTrouble`). Change a rule there, never in the model.
- **Never started**: 15 seconds for each copy, those on other servers that
  answer included; 30 for a server's conversion, which it has to start (20
  with nobody looking). A file no engine opens, or a download gone from the
  device, is left at once. mpv says "unsupported media" of a server that
  refuses the connection too, so the server is asked which it is.
- **Slow is not dead**: while data comes in (`Player.intake`, or, before the
  engine has opened the stream, `RemoteConnection.sendsData`) it is waited
  for, up to 60 seconds.
- **Stopped partway**: another address, another copy, then the waiting
  message for 30 seconds (15 with nobody looking, since the system gives a
  silent app about 30 in all), and it carries on if the server is back.
  Else its place is saved and the list goes on. A title with a finished
  download plays on from it before any of this waiting or skipping. With nothing to go on to it
  waits, unless its server answers and still does not play it. Stopping
  again within 10 seconds of the same place is the same stop.
- **Asked for by hand** (`PlaybackSitting.isByHand`: Previous, or Play on a
  title brought back at launch) and never started: the player says so and
  stays, with Play Next. With nobody looking it is skipped like any other.
- **A skip has no countdown.** The next title carries the note ("“Big Buck
  Bunny” was skipped: …"), one for several in a row with their number
  (`SkipRun`, in `Carryover`), until a few seconds after its picture shows.
  The corner says "2 titles skipped".
- **After a server that does not answer, only what is ready**
  (`PlaylistEntry.isReady`: downloaded, or on a server that answers now)
  until a picture shows, so a sleeping server costs 15 seconds once, not for
  each of its titles.
- **Nothing is skipped while paused**, nor in the background with nothing
  allowed to play: a stream that fails then is asked for again on Play.
- **The sleep timer at "the end of this"** ends there too: nothing else
  starts, and the player says why. One that runs out while the player waits
  for a server pauses it.
- **Nothing left**: one message, no going round again.
- **History**: a title that never showed a picture leaves no trace
  (`PlaybackSession.started` and `stopped`, `savesPlace`), whatever it was
  played from. A skipped one stays in the playlist and is tried next time.
- Stories 66 to 87, through `dev/stand-in`, and 88 to 90 (places are still
  kept outside a playlist); 78 needs an iPad, since an iPhone simulator opens
  no Picture in Picture window. **Untried on a device**: a real
  server going to sleep, and a skip with the device locked, where the
  system may suspend the app if several titles in a row hang.

## Chapters, speed, quality, sleep timer and languages

The player has the stream's chapters, its sound and subtitle tracks, the
quality, its own volume with night mode, the speed and a sleep timer, on every platform: menus in the top bar on the
Mac, iPad and iPhone; on the TV, down opens a panel of tabs and cards.

- **Through the `Player` protocol only**: `audioTracks`, `chapters`,
  `rate`, `volume`, `nightMode`, the track's `language` and `isForced`, and the event
  `tracksLoaded`, sent once a stream has opened. Each has a default in
  `extension Player`, so an engine that cannot do it still conforms and
  the screens leave the choice out.
- **Chapters are the file's own**, as the engine reads them, not the
  server's list: Jellyfin reads the same ones from the file, there is no
  extra request, and they follow the copy that is playing after a server
  stops. No chapter pictures.
- **The person's languages and when subtitles show** are a setting in the
  servers screen (`PlaybackSettings`, kept on the device in
  `UserDefaults`). Until changed, the languages are the device's own, and
  subtitles show "when the sound is in none of my languages".
  `TrackPreferences.choose` (PlayerKit, tested with `swift test`) picks the
  tracks when `tracksLoaded` arrives. Two rules to keep: sound with no
  language said counts as the person's, and a forced track only goes with
  sound in its own language.
- **Languages are tags with region and script** (`TrackLanguage.tag`:
  "pt-BR", "zh-Hant", "es-419"), in the setting and on tracks
  (`PlayerTrack.languageTag`; `language` stays the two-letter code).
  `TrackLanguage.closeness` ranks a track for a wanted tag: the same
  region and script first, then a track giving no region, then one giving
  only the language, then another region, then another script (a region
  implies its script: zh-TW is Traditional). So "pt" takes pt-BR and
  pt-PT alike, "zh-Hant" prefers Traditional, and "es-419" takes a
  Mexican track over a Spanish one. The setting offers the common
  variants (`PlaybackSettings.addableLanguages`).
- **Subtitles with no language** are only ever full subtitles, after
  every one of the person's languages, never forced; one picked by hand
  is kept for the sitting. **SDH** (`isHearingImpaired`, from the server,
  mpv's `hearing-impaired`, or a title saying SDH or CC) is kept and
  named ("English SDH"), and chosen only when nothing plain in that
  language is there. Names come from `TrackLanguage.trackName`:
  "Portuguese (Brazil)", "Chinese (Traditional)", "(Forced)", and a
  title that only repeats a flag is left out.
- **What the person picks by hand while watching wins for the rest of the
  sitting**, by language: on another copy after a server stops and in the
  next episode (`PlaybackModel.Carryover`). So do the speed and a sleep
  timer on time. Nothing of it is remembered once the player closes. The
  volume, night mode and audio only are: they are settings.
- **The sleep timer** offers 30 and 60 minutes, 2, 3, 4 and 5 hours
  (`PlaybackSettings.sleepMinutes`, labels from `sleepTitle`), the end of
  this film or episode, and off. It counts on the clock (a deadline on
  `ContinuousClock`), so time in the background counts. Time left shows as
  `14:59` under an hour and `1 hr 52 min` past it. When it runs out it
  pauses, saves the place and lets the screen sleep; "end of this episode"
  closes the player instead of starting the next one.
- **VLCKit pauses at the end of a stream** instead of saying it ended
  ("play and pause"). `VLCPlayer` takes a pause the app did not ask for as
  the end; `EngineTrackTests` plays a four-second file with two sound
  tracks, two subtitle tracks and two chapters to its end on both engines.
- **VLC names languages** ("English") where mpv gives codes;
  `TrackLanguage.code` makes both a two-letter code.
- **Subtitle files beside the stream** (`Player.play(_:from:subtitles:)`,
  `ExternalSubtitle`): files on the device that the engine lists with the
  stream's own tracks once it opens, none of them shown until
  `TrackPreferences` or the person picks one. mpv adds them with
  `sub-add` when the stream opens, before it lists the tracks, and gives
  each the language, title and forced flag the server said
  (`EngineTrackTests`). VLC adds them as playback slaves, which VLC 3
  lists after the stream's own tracks, saying nothing of them:
  `VLCPlayer` gives those last tracks what the server said. VLC sorts
  them with `qsort`, which keeps no order among equals (with eleven files
  Darwin's swaps the first and last), so `VLCPlayer.vlcOrder` lists them
  in the order the same `qsort` gives; never assume the order added.
  AVPlayer (AirPlay, Picture in Picture) leaves them out. See
  "Subtitles". The dev servers have an `.es.srt` and a `.fr.ass` beside
  Big Buck Bunny (a and b) and Tears of Steel (a): dev/README.md.
- The dev film "Potluck Awkward - Languages and Chapters" (server a) has
  three sound tracks, full and forced subtitles and six chapters, each
  caption naming its track and its time.

### Volume and night mode

For watching at night, when the device's lowest step is still too loud:
the Volume menu (the TV's Volume tab) and the servers screen are the same
setting (`PlaybackSettings.volume`, `nightMode`, kept on the device): what is
chosen in the player stays for every title, after closing it and after
quitting (story 47). Launch requests do not write it. On a simulator a new
`POTLUCK_DATA_DIR` starts with these settings and audio only unset.

- **The volume stacks with the device's**: 100, 50, 25 and 10%, of how loud
  the sound seems (`PlayerVolume`): 10 dB down is half as loud, so 0, -10,
  -20 and -33 dB. Never pass a percentage to an engine's own scale: mpv's
  and VLC's are cubic, where 10% is -60 dB, silence.
- **Night mode is our own compressor** (`NightCompressor`, tested with
  `swift test`): dialogue stays about where it is, quiet sound comes up by
  6 dB, loud sound comes down to about -20 dB, all channels by the same
  gain. On the dev films the loudness range goes from 20-24 LU to 8-12, and
  each film to about -25 LUFS. MPVKit's FFmpeg is built with a short list
  of filters and has no `dynaudnorm`, `loudnorm` or `acompressor` (1.1.0;
  `nm` on its Libavfilter lists them); mpv has none of its own.
- **Both work where mpv hands its sound to the system** (`MPVSound`):
  `AVSampleBufferAudioRenderer`'s `enqueueSampleBuffer:` is wrapped for the
  process (method swizzling of a public class only mpv uses here), night
  mode changes the samples in the block and the volume is the renderer's
  own, set before its first sound. mpv is up to two seconds ahead, so its
  `volume` would be heard late; the renderer's acts at once, and changing
  night mode seeks to the very place playback is at. **After an MPVKit
  update, `SoundTests` must pass**: they measure what mpv hands over, and
  fail if its AVFoundation output no longer goes that way. Nothing happens
  to the sound on mpv's `audiounit` output, its fallback on iOS.
- **The settings of `MPVSound` are the process's**, so `PlaybackModel`
  gives every engine it takes both, also when they are the defaults
  (`prepare`).
- **VLC has the volume only.** Its compressor cannot be turned on through
  VLCKit: the player's list of filters does not follow the options
  (`--audio-filter`, on the instance or the media). `offersNightMode` is
  false and the choice is left out. VLC is in debug builds only.
- **AirPlay**: not offered while sending (`offersVolume`); the device has its
  own volume. **Picture in Picture** keeps the volume (AVPlayer's own) but
  has no night mode, since AVPlayer lets nobody at a stream's sound; it is
  back with mpv. **Audio only** keeps both.
- Story 40 checks the menu and that both stay for the next film, at another
  quality and with audio only. **Untried on a device**: how it sounds
  through the speaker and AirPods, and whether 10% can still be heard on
  the lowest step.

### Subtitles

Jellyfin lists a copy's subtitle streams in `/Items/<id>/PlaybackInfo`
(`SourceStream`): inside the video, or beside it on the server
(`IsExternal`), as text (SubRip, ASS, WebVTT) or pictures (PGS, DVD).
The server hands any text one over as a file of its own
(`RemoteConnection.subtitleURL`:
`/Videos/<id>/<source>/Subtitles/<index>/Stream.srt`, or `.ass` for ASS,
which keeps its styling).

- **The file as it is** carries the subtitles inside it. Those beside it
  on the server are fetched to a folder of the playback's own in the
  temporary folder (`PlaybackModel.subtitlesBeside`, once per copy, four
  seconds at most, so the film never waits long for them) and given to
  the engine with the stream (`SubtitleSelection.external`).
- **A converted stream** draws the chosen one into the picture, as
  before (see "Quality"), pictures included.
- **A download keeps its subtitles beside its file**, in
  `<id>.subtitles/` in the downloads folder, named by index and format
  (`Download.subtitles`, `SubtitleFile`). The original keeps those beside
  the video on the server; a converted download, which carries none,
  every text stream, inside the video or beside it
  (`SubtitleSelection.allText`). Picture subtitles in a converted
  download are lost. They are fetched in a task of their own that never
  holds the file up, from the copy the file comes from, into a new
  folder that takes the old one's place once done.
  `Download.subtitlesCopyID` says they all came from that copy; nil means
  some are still to come.
- **Downloads from before** (and those where one did not come) get them
  once their copy's server answers (`Runner.fillInSubtitles`, at launch
  and each time a server may be back): one download at a time, since
  taking them out of a long video keeps the server busy, from the copy it
  came from or, for the original, a copy with a file of the same size,
  and tried again after `subtitleRetryInterval` (ten minutes). The file
  is not fetched again.
- Played from a download, they go to the engine with the file
  (`DownloadsModel.subtitles(of:)`). AirPlay and Picture in Picture show
  none of them (AVPlayer).
- **Encodings: Jellyfin hands every text subtitle over as UTF-8**
  (12.4, tried with the dev film "Subtitle Encodings": UTF-8 with and
  without BOM, UTF-16, Windows-1252 and -1251, KOI8-R, Big5, GBK,
  Shift-JIS), so the app converts nothing. It guesses from the text, so a
  file with a few words can be guessed wrong; KOI8-U is read as KOI8-R
  (і, ї, є, ґ come out wrong). That is the server's to fix.
- **Names on the server**: `.pt-BR`, `.zh-Hant` keep their region and
  script; three-letter codes come as such (`.fre` becomes `fra`); `.sdh`,
  `.cc` and `.hi` (after a language) set `IsHearingImpaired`, `.default`
  `IsDefault`, `.forced` `IsForced`; a word Jellyfin does not know becomes
  the title; no language is no language. "Subtitle Names" on server a has
  them all.
- **Scripts**: both engines draw text with FreeType from font files, and
  find a font for a character through CoreText. Korean, Japanese, Arabic
  and Hebrew (right to left, shaped), Cyrillic, Greek, Thai and Devanagari
  come from the system's fonts on every platform ("Subtitle Scripts" on
  server a). **Chinese did not**: the system's only full Chinese font,
  PingFang, cannot be opened from its file, and came out as boxes on the
  Mac, iPad, iPhone and TV. The app carries Noto Sans SC
  (`App/Resources/SubtitleFonts`, OFL 1.1, all of GB 2312 and Big5, its
  VENDORED.md says how to copy it again; 8 MB). `SubtitleFonts` gives
  mpv the folder and makes it the font of a Chinese track only, and makes
  it VLC's font for every text subtitle (VLC takes one for the whole
  player), the system's fonts covering the rest. An ASS file that names
  its own font still asks CoreText for Chinese on mpv, and so still shows
  boxes. **Colour emoji** are boxes on both engines: FreeType here draws
  no colour glyphs.
- **On the Mac**, `POTLUCK_FRAME_SHOT` has VLC save its frame with the
  subtitles drawn (the Mac's own picture leaves the video out; this mpv
  has no image encoder). mpv's view of fonts is in its log at `debug`:
  "Glyph … not found" and "failed to find any fallback".
- **The log** says how many were kept or shown, never a title, a
  language or an address.

### Quality

- **Levels** (`StreamLevel`, in `Remotes`): Original, the file as it is
  (what the player always did), then the server's conversion at 20, 10
  and 6 Mbps (1080p), 3 Mbps (720p), 1.5 Mbps (480p) and 720 kbps (360p).
  A level the file is already lighter than plays the file as it is
  (`StreamLevel.resolved`), and the menu says so.
- **A conversion is Jellyfin's HLS** (`RemoteConnection.hlsStreamURL`:
  `/Videos/<id>/master.m3u8`, H.264 and AAC in fragmented MP4 segments of
  six seconds, both `MaxWidth` and `MaxHeight`, since a wide film ignores
  `MaxHeight` alone). mpv and VLC both play it and seek in it
  (`ConvertedStreamTests` in PlayerKit, with `POTLUCK_DEV_SERVERS=1`).
- **mpv seeks in a conversion through an offset.** FFmpeg's HLS demuxer
  drops everything after a seek until the first keyframe at or after the
  target, and Jellyfin's conversion has one only at each segment's start
  (its decoding time 0.083 s before its picture's), so every mpv seek
  landed at the next segment, the seek `start=` makes at the opening
  included: playback from 0:00 began at 0:06. `MPVPlayer`
  asks the demuxer for seven seconds earlier (`hr-seek-demuxer-offset`,
  `convertedSeekOffset`) and decodes forward to the target; within the
  first seven seconds, where no demuxer seek reaches, a stream opens with
  no seek and goes on from mpv's cache. It applies to `.m3u8` streams
  only: files and downloads (one MP4) seek as they should. Measured with
  ffprobe and with local copies of the segments, so it is mpv's, not the
  server's; MPEG-TS segments land late too. VLC lands on the keyframe
  before the target (up to six seconds early, nothing skipped).
- **A conversion keeps the film's shape** at every level. A file whose
  pixels are not square (anamorphic: 1920 × 1080 shown at 2.39:1, most
  DVDs) is converted with the same pixels, and Jellyfin cannot be asked for
  square ones: it takes `Width` and `Height` as limits. x264 writes the
  pixels' shape into the H.264; a server on a Mac (VideoToolbox) only into
  the MP4's header, which FFmpeg's HLS demuxer drops, so mpv showed such a
  film squashed to 16:9. The catalog keeps the shape the server gives
  (`VideoInfo.anamorphicAspect`, from `IsAnamorphic` and `AspectRatio`,
  which Jellyfin rounds to the common shapes: 2% off at most for the usual
  ones), and a converted stream is played with it
  (`Player.play(_:from:subtitles:shape:)`, mpv's `video-aspect-override`,
  which `MPVCore.fit` goes back to). VLC and AVPlayer read the header by
  themselves, but MPEG-TS has none: AirPlay asks for MP4 segments for
  these files. Downloads are one MP4 and keep it. The "Potluck Shape" films
  (dev/README.md) and `PictureShapeTests` in PlayerKit check it; the dev
  servers use x264, so the story 38 alone would not have shown it.
- **The setting is per kind of network**, in the servers screen beside the
  languages (`PlaybackSettings.quality(for:)`, from `RemoteAddress.network`
  of the address in use): at home Original, away (Tailscale or the
  internet) 6 Mbps, until changed.
- **Chosen, it lasts until the app quits** (`AppModel.sessionQuality`, a
  `QualityChoice` in the core, kept in memory only, except audio only,
  below): from the player's
  Quality menu, or from a Play button held ("Play At": right-click on the
  Mac, a long press on the iPad and iPhone, Select held on the TV) on a
  film's page, a show's next episode, an episode, Continue Watching, a
  playlist's Play and Shuffle, and any poster (Favourites, grids: a film,
  or a show's next episode). Every later playback asks for it: another
  title, the next episode or entry, another copy after a server stops,
  the picture handed back from AirPlay or Picture in Picture. Going to the
  background keeps it; quitting the app, or the system ending it, goes
  back to the setting. **Automatic**, first in both menus, clears it. A
  change in the player plays on from the same place. Downloads choose
  their own size; which one plays, or whether it streams, follows the
  choice: see "Which version plays" under "Downloads".
- **The Play At menu** says what Automatic is on the file's network, marks
  the choice in force "Until you quit", the sizes that play from the device
  ("Downloaded", or for a playlist or a collection "3 of 12 downloaded"),
  the sizes the file is lighter than
  ("plays as it is", `StreamLevel.playsAsItIs`) and, for an HDR film, the
  sizes whose colours the server's conversion gets wrong (see "HDR and
  Dolby Vision"). While a size is chosen, the page says so under Play
  (`SessionQualityNote`). The log says "Quality chosen for the session"
  with the level, and a playback that asked for a size its file is
  lighter than says so.
- **A converted stream carries one sound track and draws subtitles into
  the picture.** The menus then list the file's own streams (from
  `/Items/<id>/PlaybackInfo`, `SourceStream`), chosen by
  `TrackPreferences` as for the file, and picking another asks for the
  stream again from the same place. It has no chapters.
- **The server is told**: `PlaybackSession` reports with the stream's
  `PlaySessionId` and the transcode play method, and the app stops the
  conversion (`DELETE /Videos/ActiveEncodings`, `stopConverting`) when
  playback ends, the level or copy changes, or AirPlay takes over.
- **No Quality menu** for a download (the file on the device) or while
  sending to AirPlay (the device fetches its own converted stream).
- The log says the level and the network kind, never the playlist's or a
  segment's address.

### Audio only

The last level, `StreamLevel.audioOnly` (`audio` in settings and launch
requests), is the sound alone: to listen away from home on a thin
connection, or to keep a small download.

**It stays on until another quality is chosen**, unlike the other levels:
after closing the player and after quitting (`PlaybackSettings.audioOnly`,
which `AppModel.chooseQuality` writes and `sessionQualityAtLaunch` reads).
It wins over the quality per network, which is what plays again once it is
off. The player says "Audio Only: Show Picture", which turns it off, and the
servers screen has it as a switch. Story 55.
A download with a picture then plays its sound alone from the same file, and
the same button shows the picture at once; a version picked by its name in
Downloads shows its picture whatever is on (`PlaybackModel.leavesPictureOut`).
Story 60.

- **What the server sends**: the same conversion as the others, with the
  sound track `TrackPreferences` (or the person) chose, stereo AAC at 160
  kbps, and a picture of 160 by 90 at 40 kbps at most that the app never
  shows (`StreamLevel.Conversion.audioOnly`); about 187 kbps in all on the
  dev servers. No subtitles are drawn into it. It is never resolved to the
  original.
- **Not `/Audio/<id>/…`.** Measured on dev server a (2026-12-20): its
  master playlist and `universal` fail for a video item (500); its
  `main.m3u8` plays, but takes no `AudioStreamIndex` (the converter gets no
  `-map`, so ffmpeg's own pick plays), and once the server starts
  converting again after a seek, its segments' times start from zero:
  mpv and VLC took 17 to 19 seconds to settle after a seek, and a download
  carried on partway would join wrongly. `/Videos/<id>/stream.m4a` cannot
  seek. The tiny picture seeks in 2 to 3 seconds (`ConvertedStreamTests`).
- **On screen**: the poster over a blurred copy of it, with the title, in
  place of the picture (`AudioOnlyBackdrop`, shared with the TV); the
  controls stay up. Subtitles are not offered: the engines draw them into
  the picture, which is hidden, so the menu and the TV's tab leave them
  out and the Quality menu says so.
- **The background**: on the iPhone and iPad it plays on when the app goes
  to the background or the device locks (`UIBackgroundModes` `audio`,
  already there for Picture in Picture), with Now Playing and the remote
  commands, and a list goes on to its next entry ("Next and Previous").
  There is no Picture in Picture window while it plays: the
  system opened an armed one as the app left even with automatic opening
  off, so the window is let go of and made again when the picture comes
  back. The screen is allowed to sleep. Tried in the iPad simulator
  (`home` with `scripts/touch`); **untried on a device**, where mpv's
  picture layer in the background is the thing to watch.
- **AirPlay** sends the device's own stream, picture and all, as before;
  audio only is left while sending and comes back with the level when the
  picture is handed back.
- `POTLUCK_QUALITY=audio`, and `POTLUCK_QUALITY_AT=15:3mbps,30:audio` to
  switch back and forth.

### HDR and Dolby Vision

- **A conversion is always SDR H.264.** Jellyfin (12.4) tone-maps an HDR
  or Dolby Vision source to SDR whenever it converts; it never keeps HDR
  in a conversion, and its HEVC encoding is off by default. No request
  parameter changes either, so the levels ask for the same H.264 as for
  SDR. Original (the file as it is) is the only way to see HDR.
- **Whether the tone mapping happens is the server's setting.** With no
  hardware acceleration, Jellyfin's software filter (`tonemapx`) always
  does it, Dolby Vision 5 included (it reads the RPU): right colours, as
  on the dev servers. With hardware acceleration only the tone mapping
  switched on in Dashboard → Playback → Transcoding runs. On a Mac
  (VideoToolbox) "VideoToolbox tone mapping" leaves out Dolby Vision 5 and
  only "Enable tone mapping" (Metal) covers it. Without one, the picture
  goes through as it is, labelled SDR: HDR10, HLG and Dolby Vision 8.1
  look faded, and Dolby Vision 5 (IPT, no HDR10 base) turns purple and
  green, as a person saw it on an iPad.
- **The app says so, and changes nothing on the server.** Any account can
  read `/System/Configuration/encoding` (`RemoteConnection.encoding`,
  `ServerEncoding`). `VideoInfo.converted(by:)` (in `CatalogCache`,
  `ConvertedPictureTests`) mirrors Jellyfin's `EncodingHelper` and gives
  `.sdr`, `.toneMapped`, `.faded` or `.wrongColours`. The app reads it once
  a launch per server, only for an HDR title (`AppModel.convertedPicture`,
  `App/Model/ConvertedColours.swift`). When the colours would be off, the
  Quality menu's footer says so; for Dolby Vision 5, starting a conversion
  also shows a notice once a sitting; the TV's Quality tab marks the
  smaller sizes; a film's or episode's download sizes say "wrong colours"
  or "faded colours". A download made smaller keeps what the conversion
  gave it. Audio only is never marked. A season's downloads are not marked. A server that does not
  answer the question gets no warning.
- **Mirror Jellyfin when it changes.** After a Jellyfin update, check its
  `IsSwTonemapAvailable`, `IsHwTonemapAvailable`,
  `IsVideoToolboxTonemapAvailable` and `IsIntelVppTonemapAvailable`
  against `converted(by:)`.
- **Test films**: "Potluck Awkward - Dolby Vision 5" and "- Dolby Vision
  8.1" on server a (dev/README.md). At Original mpv shows both right.
  VLC 3 does not read Dolby Vision and shows profile 5 green and purple
  even at Original. VLC is in debug builds only, so this has no fix here.
  The dev servers convert them right, so the warning is shown with `POTLUCK_SERVER_ENCODING=videotoolbox` in a debug
  build (`+tonemap`, `+vttonemap` for the switches). It pretends the
  settings; the conversion is still the server's.

## Plain http

Remotes are reached over `https` wherever the address says so, which needs
nothing here: any https server with a certificate the device trusts works.
Over plain `http` they are reached only on the local network and Tailscale:
the dev servers on localhost, a server
on the local network by IP address or `.local` name, and Tailscale's `100.x`
addresses and MagicDNS names. App Transport Security blocks plain http by
default, so `project.yml` sets `NSAppTransportSecurity` to let through exactly
these:

- `NSAllowsLocalNetworking`: this machine and the local network, including
  `.local` and plain host names.
- An exception for `100.64.0.0/10`, the range Tailscale gives its machines.
  The local-networking setting does not cover it (tried on macOS 27: requests
  to a `100.x` address fail with error -1022 without this entry).
- An exception for `ts.net` with its subdomains, Tailscale's MagicDNS names
  (`machine.tailnet.ts.net`). Their traffic goes through Tailscale's own
  encrypted tunnel. Tried on macOS 27 with names that do not exist: a
  `*.ts.net` name gets as far as looking the name up, any other name is
  stopped by ATS before that.

Everything else needs `https`, and the app does not even try plain http
there: `RemoteAddress.needsHTTPS` refuses it in the form, the store and
`RemoteConnection` (the form says "Use https for an address on the
internet"), and an ATS refusal (-1022) would read the same. Do not replace this with
`NSAllowsArbitraryLoads`. If remotes ever get host names or addresses outside
these ranges, add the narrowest entry that covers them. A player engine that
opens its own connections (VLCKit, MPVKit) is not subject to any of this.

## Watch history

The app owns watch history: `WatchHistoryStore` keeps it on the device and
syncs it through iCloud. Nothing is ever written to a server's played state.

`WatchHistoryImporter` reads each remote account's own played state and
resume position, once when the remote is added and again on request
(`importAgain`). It only fills gaps. The rule, which `WatchEntry.winner`
applies wherever two versions of a film's entry meet (on the device, and when
entries arrive from another device through iCloud):

1. **An entry the app recorded beats an imported one, whatever their dates.**
   Every entry carries its `origin`, `app` or `imported`. Playing a film in
   the app, or marking it played or unplayed, makes its entry the app's own.
2. **Two entries of the same origin: the most recent wins.** For imported
   entries the date is the server's last-played date, so when servers
   disagree the most recent activity wins.

Keep to it when changing history:

- An entry with no origin is the app's own. Entries saved or synced before
  origins existed have none, and must stay readable.
- Never settle two entries by date alone; go through `WatchEntry.winner`.
- That a remote was imported is remembered in the history store and synced
  as an entry with the ID `import:<remote>` (and `import:shows:<remote>` for
  its episodes), so another device does not import again. It is not a
  film's entry and is not listed with them.

## Favourites

Films and shows can be favourites; single episodes cannot. Like watch
history they belong to the app: **nothing is imported from a server's own
favourites and nothing is ever written to a server.**

- `FavouritesStore` (in the `WatchHistory` module) keeps them on the device
  (`favourites.json` in the data folder) and syncs them through iCloud with
  `CloudKitFavouritesSync`: record type `Favourite` in its own zone,
  `Favourites`, in the same container as history.
- A favourite is keyed by a `FavouriteID`, the title's ID with its kind
  first (`film/tmdb:10378`, `show/tmdb:1399`), since a film's TMDB number
  and a show's can be the same. It is looked up under every ID of the
  merged title, as history is.
- **Taking a title out of favourites keeps its entry**, with `isFavourite`
  false, so the removal syncs. Two versions of one favourite: the most
  recent change wins (`Favourite.winner`); at the same instant, the
  favourite.
- In the app: a heart on the film's and the show's page, a Favourites row
  on the home screen, a heart on favourite posters, and
  "Add to / Remove from Favourites" in posters' menus (held on the TV).
  `POTLUCK_FAVOURITE='Big Buck;Elephants'` makes titles favourites at launch
  in a debug build.

## Playlists

A person's own lists of films, shows, seasons and episodes, played in
order or shuffled. Like favourites they belong to the app: **nothing is
imported from a server's playlists and nothing is ever written to a
server.**

- `PlaylistsStore` (in the `WatchHistory` module) keeps them on the device
  (`playlists.json` in the data folder) and syncs them through iCloud with
  `CloudKitPlaylistsSync`: record types `Playlist` and `PlaylistItem` in
  their own zone, `Playlists`, in the same container. Until the schema is
  deployed (see "iCloud schema") sync fails, and the app says so in the
  log only: playlists work on each device on their own.
- An item is keyed by a `PlaylistItemID`, the title's ID with its kind
  first (`film/tmdb:10378`, `show/tmdb:1399`, `season/tmdb:1399/s2`,
  `episode/tmdb:1399/s1e3`), and looked up under every ID of the merged
  title (`MergedMovie.playlistItemIDs` and the like). A title is in a
  playlist once; an episode with no number cannot be added.
- **Deleting a playlist or taking out an item keeps its record**
  (`isDeleted`, `isRemoved`), so the change syncs. Two versions of one
  record: the most recent change wins (`Playlist.winner`,
  `PlaylistItem.winner`). Order is a `position` per record, and a move
  changes only the records that moved (`PlaylistsStore.positions`), so
  moves on two devices mostly both survive. An item no server has now
  (or of a kind from a later build) is kept and listed as on no server.
- **What plays** (`PlaybackQueue`, in the core): the items in order, a
  show as every numbered episode outside the specials and a season as its
  episodes, from the first, not from the next unwatched; each film or
  episode resumes from its saved place. An entry met twice plays once,
  and a file of several episodes covers the others. Shuffle shuffles the
  entries once, from a seed (`SeededGenerator`). An entry nothing online
  holds and not downloaded is stepped over, and the countdown card says
  so; when nothing after it can be played, the player says that and stops.
  One that turns out not to play is skipped: see "A playlist skips what will
  not play".
- **Play from here**: the first button at the end of a row (and "Play from
  Here" in its held menu, the only way on the TV) plays the playlist in its order from
  that row on (`AppModel.playPlaylist(_:from:)`), a show or a season from its
  first episode that can be played now. The start is the core's
  (`PlaybackQueue.start`, `init(rows:from:)`): what is above the row, for
  Previous, then the row and all below it. A title both above and below keeps
  its place below, so nothing under the row is left out for having come
  before it; from the top, a repeat plays at its first place as ever. The row
  is kept in the sitting and in `OpenPlayback`, so the order is the same after
  a relaunch. The same title of the same playlist in the corner comes back
  up; playing shuffled, the playlist is put in order from the row.
- **Shuffle from here**: the second button (and the held menu's item) plays the
  row's title first, then only what comes after it, shuffled once: the rest of
  a show's or a season's episodes together with the rows below
  (`PlaybackQueue.init(rows:from:startingWith:shuffledWith:)`). What is only
  above never plays, and Previous stops at the title pressed. Pressed again it
  is a fresh shuffle. The row, what it started with and the seed are in the
  sitting and in `OpenPlayback`, so a relaunch gives the same order.
- Both buttons are gone while the list is edited and greyed when nothing of
  the row can be played now. They go under the text in very large type and on
  a narrow page (an episode's on an iPhone too), or the title has no room.
- **A show's, a season's or an episode's row opens the show's episodes in this
  playlist** (`Route.playlistShow`, `PlaylistShowScreen`,
  `TVPlaylistShowScreen`): `[PlaylistRow].episodes(of:)`, in the playlist's
  order, each once. Pressing one plays the playlist on from it, not the show;
  "Go to Show" is the way to the show's own page. A film's row opens the
  film's page. Stories 91 to 99.
- **One `PlaybackModel` plays it**, in a `PlaybackSitting` of source
  `.playlist`: see "Next and Previous". Previous goes back in the
  shuffled order of that sitting.
- In the app: Playlists in the sidebar (Mac, iPad; from Home on the
  iPhone), a Playlists row on Home, a page per playlist with Play and
  Shuffle, rows greyed with the reason, drag to reorder, swipe to take
  out; "Add to Playlist" (a list of playlists and "New Playlist…") on a
  film's and a show's page, a season, an episode's menu and posters'
  menus. On the TV: a Home row, the list and the page, Play and Shuffle,
  and "Add to Playlist" on a held poster; making and arranging is for the
  other devices.
- **A playlist can be downloaded, and is then kept downloaded** at that
  size on this device: see "A playlist, kept downloaded" under
  "Downloads".
- The log says how many entries and which number plays, never a title or
  a playlist's name.
- `POTLUCK_PLAYLIST='Night;Big Buck;Elephants;<show>@s2;<show>@s1e3'`
  makes a playlist at launch in a debug build (the first part is its
  name, the titles in the order given), `POTLUCK_OPEN_PLAYLIST=Night` opens its page, and with
  `POTLUCK_AUTOPLAY=1` plays it (`POTLUCK_SHUFFLE=1`,
  `POTLUCK_SHUFFLE_SEED=7`). `POTLUCK_START=-20` applies to every entry,
  which reaches each countdown; `POTLUCK_PLAYLIST_SKIP=8` presses Next
  eight seconds into each; `POTLUCK_PLAYLIST_MENU=1` shows the Add to
  Playlist choices in a popover on a title's page, for pictures.

## iCloud schema

The container `iCloud.com.penard.potluckplayer` has four record types of the
app's, `WatchEntry`, `Favourite`, `Playlist` and `PlaylistItem`. **`cloudkit/schema.ckdb` is their
source of truth**, in CloudKit's schema language (what `xcrun cktool
export-schema` writes); the console's schema follows it, not the other way
round.

- `CloudKitSchemaTests` builds the records `CloudKitWatchHistorySync`,
  `CloudKitFavouritesSync` and `CloudKitPlaylistsSync` write and fails when their fields or types differ
  from the file. It needs no iCloud, so it runs in CI.
- **To change a record**: the code and the file in one pull request. A field
  deployed to production can never be removed or change its type, so a
  change only adds fields or record types, and the code still reads records
  without them (older devices, older records).
- **Then, for the account's owner**: `scripts/cloudkit-schema import` (shows
  the difference with development, asks, imports into development only);
  try a team-signed build; "Deploy Schema Changes" in the CloudKit Console;
  and `scripts/cloudkit-schema diff` to confirm production matches. Deploying
  is a console click only: `cktool` has no command for it.
- The script uses a management token saved in the person's Keychain with
  `xcrun cktool save-token --type management`, and never reads, prints or
  stores one. An agent never creates a token or runs the script against the
  container; it gives the person the commands. docs/release.md, "The iCloud
  schema, to production", has the steps.

## Shows

The core knows shows as well as films, and the app shows them beside films:
the Films and Shows tabs, a show's page (`ShowDetailScreen`), and the
same player.
Films' types and behaviour are unchanged, and shows sit beside them:
`RemoteCatalog.shows`, `ShowMerger`, `MergedLibrary.shows()`, and history
under the same `WatchEntry` and `WatchHistoryStore`.

- **Shows match on a shared TMDB, TVDB or IMDb ID**, chaining like films. A
  show with none is never merged. A show's ID (`ShowID`) is not a film's:
  TMDB numbers them separately.
- **Episodes match by season and episode number** within a merged show,
  never by the episode's own IDs. A file holding several episodes
  (`EpisodeCopy.lastEpisode`) is a copy of each. An episode with no season
  or episode number is never matched: it is listed under
  `MergedShow.unnumbered`.
- **Availability is per episode** (`EpisodeEntry`); seasons and shows are
  summarised from their episodes (`SeasonEntry`, `ShowEntry`). Choosing a
  copy is the films' own code: `CopyChooser`, and `MergedLibrary.nextCopy`.
- **An episode's history ID is its show's ID with the season and episode**,
  `tmdb:1399/s1e3`, kept as a `MovieID` so history, sync and the precedence
  rule are the films' own. Look an episode's entry up through
  `WatchHistoryStore.entry(for: episode)`, which tries every ID of the show.
- **A file of several episodes**: the position is kept under the episode it
  was opened from, and once the file counts as watched every episode in it
  does (`PlaybackSession(episode:copy:…)` does this).
- **The next episode** (`WatchHistoryStore.nextEpisode(in:)`) comes from the
  app's history alone: the one stopped partway through, else the one after
  the last watched, by time. Specials (season 0) are never next and never
  count as the last watched. It is given with its availability, playable or
  not.
- **Importing** covers episodes too. A remote's films and episodes are noted
  apart (`import:<remote>` and `import:shows:<remote>`), so a remote imported
  before the app knew shows gets its episodes imported once.

In the app:

- **One `PlaybackModel` plays a film or an episode** (`PlaybackModel.Item`),
  with the same failover. Do not add a second player for episodes.
- **When an episode ends, the next one starts after a countdown**
  (`PlaybackModel.Ending`, ten seconds, can be cancelled). The episodes are
  the show's `PlaybackQueue` (its `regularEpisodes`, across seasons; a
  special or an unnumbered episode has none, so nothing follows it): an
  episode with no copy online is stepped over and the card says so; when
  none that follows can be played, the player says that and stops. After a
  file of several episodes, the next is the one after the last in the
  file. Next and Previous go through the same queue ("Next and Previous").
- **"Continue Watching"** (`AppModel.continueWatching`) is the next episode
  of every started show (`NextEpisode`, from the app's history) and films
  stopped partway through, most recently watched first.
- **Watched and stopped partway are not opposites**: watching a film or an
  episode again keeps it watched and keeps the place (`isPlayed` with a
  `position`), so it offers Resume and is in Continue Watching until it is
  finished or marked. No schema change: the entry always held both. A
  place the server has for something watched is imported too. Never hide
  a place because `isPlayed` is true: a collection's Play and a show's next
  episode resume one stopped partway even when everything is watched. With
  no place left, a collection or show watched to the end starts over from
  its first.
- A season with nothing online and an episode with no copy online are greyed
  out with the reason; marking watched works on an episode, a season or the
  whole show, and never writes to a server.

## Metadata

The catalog keeps, for films and shows (series level), original title,
genres, people, studios, tags, age rating, community and critic scores,
date added and release date (`CatalogMetadata`), and for every file its picture size, HDR
and, when its pixels are not square, its shape (`VideoInfo`). Episodes keep their date added and picture only.
Collections are the servers' BoxSets (`CollectionCopy`), with films'
`TmdbCollection` IDs. All of it is read from stock Jellyfin in the same
requests as before, plus one for BoxSets (with their overviews) and one per BoxSet for its members.

Merging (`MergedMetadata`, `CollectionMerger`) follows these rules:

- **Original titles**: every copy's, matched by `MatchName`.
- **Genres, studios and tags**: the union, matched by `MatchName` (case,
  accents and spacing set aside); the first spelling met is kept.
- **People** match by name and kind (actor, director…), never by person ID,
  which each server numbers itself. A merged person keeps every server's
  person ID and picture tag (`PersonCopy`), so a picture comes from
  whichever server is online.
- **Age rating**: the one most copies give, the first copy's on a tie; "not
  rated" only when nothing else is given. **Scores**: the average of the
  copies that have one.
- **Date added**: the earliest copy's; a title arriving on a second server
  is not new. An episode counts from its first file; a show's
  `latestEpisodeAdded` is its newest episode's, for "new episodes".
  **Release date**: the day most copies give, else the earliest.
- **Collections** match by TMDB collection ID, else by name. Members are
  merged titles; a film carrying the collection's TMDB ID joins it even on
  a server that made no collection. Two or more films sharing a TMDB
  collection no server made form a collection with no name.

`MergedLibrary.index()` (`LibraryIndex`) is what screens group by: genres
with counts, titles by genre, by person, by collection, recently added.
The catalog file's version (`CatalogCache.version`) goes up whenever what
is saved changes; a file of another version is fetched again, never read.
`potluck-catalog --stats` measures fetch time and cache size and counts the
metadata without printing a title.

## Search, filters and sorting

The `Search` module answers a `LibraryQuery` (words, `LibraryFilters`,
`LibrarySort`) over a `SearchCatalog`, which is a `LibraryIndex` made ready
once: text folded, values worked out. Every screen that searches, filters
or sorts goes through it; do not filter `entries` by hand.

- **The query is a plain `Codable` value**, so a screen can keep the last
  one. Fields added later must decode as unset from an older one.
- **Text**: every word must be found, anywhere, in the title, sort or
  original title, people, genres, studios, collections, tags or overview,
  with case, accents and punctuation set aside (`SearchText`). Titles found
  by name come first, then by a person, then the rest; the query's sort
  applies within each group.
- **Filters and sorts that read history or favourites** take them from a
  `QueryContext` (the app passes `favouriteEntries`, settled by
  `FavouritesStore.resolve`), never from a server. Play count is 1 or 0 for a film
  (history keeps whether it was played, not how often) and the number of
  played episodes for a show.
- **Missing values always sort last**, whichever the direction; equal
  values go in name order. Random is stable for a `randomSeed` (the app
  picks one per launch).
- **It must stay quick**: `SearchPerformanceTests` prints the times on
  5,000 titles. In a release build (`swift test -c release --filter
  SearchPerformance`) a query takes a few milliseconds and preparing the
  catalog about 130 ms, which the app does away from the main thread.
- The grids' sorts are kept per section in `UserDefaults`
  (`AppModel.sorts`, and `searchSort` for the Search tab); the default is
  by name, A to Z. Their filters are kept the same way
  (`AppModel.browseFilters`, one `LibraryFilters` per `BrowseScope`).
  `POTLUCK_SEARCH`, `POTLUCK_SORT` and `POTLUCK_FILTERS` drive them from a
  terminal.

## Browsing

The Mac, iPad and iPhone app opens on a home screen of rows. The Apple
TV has the same rows, grids and pages in screens of its own (see "Apple
TV").

- **Navigation is one `TabView` with `.sidebarAdaptable`**: a sidebar on
  the Mac and the iPad (Home, Films, Shows, Genres, Collections, Search),
  a tab bar on the iPhone and in a narrow iPad window (Home, Films, Shows,
  Search; genres and collections are reached from the home screen). Each
  tab has its own `NavigationStack` (`AppModel.paths`); `AppModel.path` is
  the tab on show's, and the Apple TV's only one.
- **Home** (`HomeScreen`): Continue Watching, Favourites, Recently Added
  Films, New Episodes, one row per large genre (`BrowseSnapshot.genreRows`:
  the eight with the most titles, three titles at least, each row by
  audience score), Collections, and the genres as buttons. A row with more
  than it shows has "See All". The rows are worked out once per catalog,
  away from the main thread (`BrowseSnapshot`).
- **Films, Shows and Search** are one grid (`LibraryScreen(scope:)`) with
  words, a Sort menu, and filters in an inspector beside it (a sheet on
  the iPhone). Search lists films and shows together and waits for words
  or a filter. Its field is always there on the iPad (`searchPlacement`):
  left alone, iPadOS folds it into a button when the iPad is upright.
- **Pages**: a genre (from a title's genre buttons, a home row or the
  Genres list, with its own Sort menu for the session), a person (from the
  cast row or a director's or writer's name: their picture, their films and
  shows by part, newest first), a collection ("Part of …" on a title, the
  Collections list, Home's row, or a search that finds its name:
  `SearchCatalog.collections(named:)`, shown while no filter is set).
- **A collection's page works like a show's** (`CollectionScreen`,
  `TVCollectionScreen`). Its films are rows in the collection's order
  (`PlayRow`, which a season's episodes use too): pressing one plays it and
  on through the collection; its menu has the rest, "Go to Film" for its
  page. Above them: Play for the next film (held, Play At), Shuffle, Mark
  All as Watched, and Download All (not on the TV). Shows in a collection
  follow as posters, and are in none of these.
- **The film to play next** is the core's (`CollectionSummary`, from the
  app's history alone): the one stopped partway most recently, watched
  before or not, else the first not watched, else the first again. As with
  episodes it is given even when it cannot be played now, and the page says
  why.
- **A page's buttons go in a `FlowLayout`**, never a plain `HStack`: on an
  iPhone or in a third of an iPad they take a second line, and one wider
  than a line in large type wraps between words. A menu in one may not be
  `.fixedSize()` across, or it cannot.
- **More Like This** on a title's page is `LibraryIndex.related(to:)` in
  the `Search` module: shared genres first, then shared people and
  collections, then the same kind, then the audience score.
- Every route is a `Route` case, and the Apple TV has a screen for each
  (see "Apple TV"). A new route needs one there too.
- `POTLUCK_TAB` (on the TV its own tabs: `home`, `films`, `shows`,
  `search`, `servers`), `POTLUCK_BROWSE` (`genre:<name>`, `person:<name>`,
  `collection:<part of a name>`, `genres`, `collections`, `recentlyAdded`,
  `newEpisodes`) and `POTLUCK_FILTER_PANEL=1` drive them from a terminal.

## Downloads

Films and episodes can be downloaded to the iPhone, iPad and Mac (never the
Apple TV): held on a poster or an episode, or the button on a film's page,
at 1080p (the default), 720p, 480p, Original or Audio Only. Nothing is
written to a server.

- **The core does the work** (`Downloads` module, tested with `swift test`
  against a stand-in server, and with `POTLUCK_DEV_SERVERS=1` against server
  a). `DownloadManager` takes the nearest copy (`CopyChooser`, through
  `LibrarySources`) at the address in use, fetches it in a `URLSession`
  one at a time, and keeps `DownloadStore` up to date. States: queued,
  downloading, paused (by the person), waiting (no server holding it is
  online; started again by itself), done, failed.
- **The section is the library's own look** (`App/Screens/DownloadsScreen.swift`;
  the menus that start a download are in `DownloadViews.swift`): what is on
  its way in rows at the top (four, then Show All), gone when nothing is;
  then Films and Shows as poster grids of what is on the device
  (`DownloadGroup`), with "1080p", "2 versions" or "6 episodes" under each.
  A poster opens the page of what is downloaded of it
  (`Route.downloadedFilm`, `.downloadedShow`): only what is here or on its
  way, each version to play or remove by itself, with the way to the title's
  own page and to another version. The home row's posters open it too.
- **A title may have several versions**, each a `Download` of its own with
  its file and subtitles (`DownloadVersions.swift`). A version is the size it
  comes out as (`effectiveQuality`) and its sound; the original keeps every
  track, so there is one. Asking for one that is there gives it back
  (`DownloadStore.add`). Only with the copy and its sound known, as a
  download starts, is it certain what it gives: one that would be the file a
  finished version already is leaves the list then
  (`Runner.dropIfThere`), so no file is kept twice.
- **Which version plays** is one rule in the core, `source(picking:canStream:)`
  (`PlaybackPick.swift`, tested with `swift test`), asked wherever a
  playback is chosen; never pick a version any other way.
  - **Automatic**: the best version (`versionToPlay`, below).
  - **A size picked** (Play At, the Quality menu): the version of that size
    (an original counts for a size its file is lighter than); with none, a
    stream at that size from a server that answers; with no such server, the
    closest version, the better one on a tie, sound alone only when it is all
    there is.
  - **Audio Only picked**: the version of sound alone, else the sound of the
    best. It never streams with something on the device.
  - **A stream that does not start, or stops for good**, gives way to the
    closest version, from the place reached (`carryOnFromDownload`): after
    every address and copy, before waiting, a playlist's skip or an error. A
    server known to be away costs no wait. With a version to fall back on, a
    stream with no picture is left as in a playlist, outside one too
    (`leavesDeadStream`).
  - `PlaybackModel` asks again when another size is picked for what plays
    (`followPick`), when it is handed back from AirPlay or the window, and
    on Play after waiting. A version played by its name stays, until a size
    is picked on that very title. A file that did not play is not tried again.
  - Play from Here, Shuffle from Here and the page of a show's episodes in a
    playlist follow the size picked like any other start.
  - Stories 101 to 110, 115 and 116.
- **The best version** (`versionToPlay`): the
  better picture (the file's size, or the conversion's when smaller), then
  the original before a conversion, the larger conversion, the sound earlier
  in the person's languages, the newer; Audio Only only when it is all there
  is. **A version played from its row plays that once and is not
  remembered** (`AppModel.play(_ version:)`): the page marks the one that
  "Plays First" at the size picked, or none when it would stream. `PlaybackModel` holds the one version it started with
  (`localVersion`), so that file, subtitles and sound alone always belong
  together. The place in a film is the title's, shared by its versions.
- **Any version counts as downloaded for several titles at once** (a season,
  a show, a collection, a playlist): `DownloadScope.missing`. When some are
  here in another version, the question offers both, with the count and size
  of each: the missing ones, or every title at that size (`.everyTitle`).
  A kept playlist never fetches a second version by itself: every title is
  only for what it holds when the person asks (`asksForEveryTitle`).
- **Downloads from before versions (0.9.3) load as they are**:
  `CarriedOverDownloadTests` has its files as it wrote them. Fields added to
  `Download` or `KeptPlaylist` are optional, always.
- **Original is the file as it is** (`/Videos/<id>/stream?static=true`),
  with ranges, so a paused or dropped download carries on from where it
  was when the same copy is back at the same address.
- **A smaller size is the player's HLS conversion, fetched segment by
  segment** (`SegmentDownloads.swift`): 480p is 1.5 Mbps, 720p 3 Mbps,
  1080p 6 Mbps, Audio Only the player's audio only (`DownloadQuality.level`;
  "Audio only" under "Quality": about 90 MB an hour, one MP4 whose tiny
  picture is never shown, its subtitles kept beside it as for the others;
  played from the device, it shows the poster and plays on in the
  background like the stream). Its segments are 30 seconds
  (`RemoteConnection.downloadSegmentLength`; the player's stay at 6), and
  in the front one is on its way at a time; each is kept in `<id>.parts/`
  as it arrives, with `parts.json` saying which copy, size and segment
  lengths they belong to (a download started on 0.7.1, with 6-second
  segments, starts again from nothing). A drop, a relaunch or another
  server carries on from the segments already there: another copy whose conversion starts with the same bytes
  (the same file on another server) keeps them, any other starts again.
  Like the player's, it is SDR H.264, so an HDR film comes out as the
  server's tone mapping makes it (see "HDR and Dolby Vision").
  It keeps one sound track and no subtitles of its own (they come as
  files beside it: "Subtitles" under "Chapters, speed, quality, sleep
  timer and languages"), and its size is an estimate until it ends. A size not smaller than the file
  (`DownloadQuality.resolved`) downloads the original.
- **The sound a converted download keeps** is chosen, not the server's
  default: the person's languages pick it as the player would
  (`DownloadsModel.chooseSound`, `TrackPreferences`), and the request asks
  for that stream (`AudioStreamIndex`). When the copy has sound in several
  languages, the download menus (a film's, an episode's, a season's and
  a show's) have a Sound choice, "My Languages" first, then each language;
  a batch passes it to every episode, each taking it where it has it. It
  is kept on the `Download` as `sound` (`DownloadSound`, absent in a list
  from before, meaning My Languages), and the language fetched as
  `soundLanguage`, which a version's row shows ("Spanish sound") when
  the file had several. `parts.json` keeps the stream index and language
  (`SegmentParts.audioIndex`, `audioLanguage`): segments on disk carry on
  only with the same sound (the same index on the same copy; the same
  language on another). An audio-only download takes the same choice. The joined file's sound track says no language,
  so the player shows it as unknown. Original keeps every track.
- **Joined into one MP4 at the end**, not kept as a playlist: one file
  like any other download, which both engines and AVFoundation play.
  Stream copy is off so that every job of the server cuts the segments
  alike, and the join numbers the fragments again in order: a conversion
  started again partway numbers them from 1, and AVFoundation stopped at
  that point.
- **It never gives up while a server holding it answers.** After a failed
  attempt it tries again after 1 s, doubling to at most 60 s
  (`DownloadManager.backoff`), checking the servers again each time and
  going to another address or copy; a server that refuses (an error
  status) three times running is left for the rest of that download. It
  waits only when no server holding it is online, and fails for good only
  when the device is out of space or cannot write.
- **One segment at a time, in order, because of how Jellyfin converts.**
  Measured on dev server a (Large File at 720p, 2026-12-17): Jellyfin
  starts ffmpeg again at any segment asked for more than about 24 seconds
  past where it is, which with 30-second segments is any second request
  at once. One at a time ran a whole hour of film in one ffmpeg run at
  14x real time; two at a time restarted it five times; many at once or
  out of order never failed but restarted it each time and took up to
  2.6 times as long. In the simulator, two at a time with the app
  suspended had Jellyfin end the conversion while two were waiting; they
  hung until they timed out, the system retried them at its discretion,
  and nothing more came for minutes. Do not raise the window or
  `httpMaximumConnectionsPerHost` without measuring this again.
- **On the device only**: the files and the list (`downloads.json`) are in
  the data folder's `Downloads` folder, left out of backups. Files are named
  by the download's ID, never the title. A finished download whose file is
  gone is dropped at launch. Everything there (the folder, the parts,
  `parts.json`, `downloads.json`, resume data, the joined file) is written
  with the protection `completeUntilFirstUserAuthentication`
  (`FileProtection`), so it can be written with the device locked.
- **The iPhone and iPad use a background session**
  (`DownloadsModel.sessionIdentifier`, and `AppDelegate` passes the
  system's wake-up on). **The Mac uses an ordinary one**: a Mac app keeps
  running in the background, and the system's background downloader refuses
  an app that is not sandboxed, as an ad-hoc debug build is (it fails with
  "couldn't create directory"). Quitting the Mac app stops a download; it
  starts again at the next launch.
- **A downloaded title counts as playable** in the core
  (`LibraryEntry.isDownloaded`, `EpisodeEntry.isDownloaded`, fed by
  `MergedLibrary.setDownloaded`), so nothing greys it out and the next
  episode can be a downloaded one with every server offline.
  `PlaybackModel` plays the file through the same engines, with a
  `PlaybackSession` that has no connection: history is kept as usual and
  no server is told. If the file does not play, a server's copy takes over.
  An AirPlay device gets a server's copy instead (see "Playback engines").
- **On the iPhone and iPad, every remaining segment is handed to the
  background session when the app leaves the front**
  (`DownloadManager.setQueuesAhead`, from the scene going inactive, not
  background: a transfer asked for while the app is in the background is
  left to the system's discretion, which is what made 0.7.1 crawl with the
  display off). The session runs them one at a time
  (`httpMaximumConnectionsPerHost` 1, a request timeout of 180 s), so the
  server sees what it sees in the front, and the app is woken once they
  have all ended, to join the file and start the next download. At most
  400 are handed over at once (`queueAheadLimit`). Back in the front,
  what was handed over stays with the session. A download that starts
  while the app is in the background hands over all of its segments at
  once, but those are at the system's discretion. Segments the system
  still has at a relaunch are taken over by the download they belong to
  (each task's label names its parts' `generation`, in `parts.json`), and
  one it finishes before that is put in the parts on disk; those of
  0.7.1, or of parts started again since, are cancelled. Tried in the
  iPad simulator (2026-12-17): Large File at 720p, the app sent to the
  background at segment 21 of 245, all 224 handed over finished there at
  5.4 MB/s and the app was woken to join the file, which mpv, VLC and
  AVFoundation play. The simulator does not throttle the background as a
  device does: **untried on a device** are a display that is off or
  locked, the system ending a suspended app, and a download starting in
  the background.
- **iOS 26's continued processing** (`ContinuedDownloads`): when the
  person starts a download, a season, Resume or Resume All, the app asks
  for a `BGContinuedProcessingTask` (identifier
  `com.penard.potluckplayer.downloads.continued.<random>`, matching the
  wildcard in `BGTaskSchedulerPermittedIdentifiers`, project.yml), whose
  progress the system shows: each download covered counts the same, fed
  from the list each second. Stopping it there, or the system ending it,
  pauses the downloads it covers. It ends itself when nothing is left
  and after 30 seconds with nothing downloading (every server offline),
  before the system takes it for stalled. Not on iOS 18 to 25, where the
  background session carries on alone. The iPad simulator refuses it
  (`BGTaskSchedulerErrorDomain 1`, unavailable): **untried anywhere**.
  The app never plays silent sound or uses the `audio` background mode
  to keep downloading; App Review rejects that.
- **The log** names a download by the start of its own ID and the network
  kind, never a title, a file or the address (which carries the token). It
  says how many segments it carries on with and the throughput in bytes a
  second, every 30 seconds and on average at the end, never a playlist's
  or a segment's address.
- **The speed on screen** comes from the same measuring as the log:
  `TransferMeter`, one per attempt, fed by every byte as it arrives (the
  original's, and every segment on its way, not only whole ones). It is
  the last 8 seconds, not an average since the start, and after 15
  seconds with no bytes the download is stalled. Each row of the
  Downloads page says the speed and the time left, or "Stalled: nothing
  for …"; the heading over them has the total (or "Stalled" when
  every download is). `DownloadManager.speeds()` gives it, asked each
  second by `DownloadsModel` while anything downloads; it is never saved.
  Tests set the clock (`clock:`), never wait. To see a stall,
  `dev/servers offline a --hang` for half a minute during a download of
  "Large File" at 720p, then bring it back.
- **Pause All and Resume All** on the Downloads page
  (`DownloadManager.pauseAll`, `resumeAll`); a show's and a season's
  menu pauses and resumes its episodes. Pausing keeps what each has (resume
  data, segments on disk), and nothing paused starts again by itself: not
  at a relaunch, not when the background session wakes the app. Resume
  All puts them back in the list's order, which is the queue's; failed
  downloads stay failed. A converted download that finishes starts the
  next in the queue at once.
- **A season or a whole show in one go**: on a show's page, the season's
  Download menu (a tap is 1080p, held for the other sizes) and the show's
  ("All Episodes", every numbered episode outside the specials, and
  "Unwatched Episodes", those the app's history has not watched, from the
  next episode on). `EpisodeBatch` (in the core) plans it: one download
  per episode, in season and episode order, skipping what is downloaded or
  on its way; a file holding several episodes is downloaded once and
  covers them all (`Download.otherEpisodes`); specials only when their
  season is chosen; episodes with no number never. Episodes with no copy
  online are queued and wait. Before anything is queued the person is told
  how many and about how much (the file's size, or the level's bitrate
  over the length, never more than the file) and warned when that is more
  than the space left. `EpisodeDownloadState` gives the season's and the
  show's state ("4 of 10 Downloaded"), with Cancel Downloads (unfinished)
  and Remove Downloads (all); a title here in two versions counts once. The
  show's downloaded page has its episodes by season (`DownloadGroup`).
- **What is watched, in Downloads**: a tick or a bar on the poster (a
  show's bar is how many of its episodes here are watched), "Watched" or
  "Stopped at …" on the film's downloaded page and an episode's row, and
  "2 of 5 watched" for a show and for a season, of the episodes on the device (`DownloadWatch` and
  `DownloadWatchCount` in the core, `AppModel.watch(of:)`). It is the app's
  history, the entry the title's page shows, looked up under every ID the
  catalog knows and, with the title gone from the library, under the ID it
  was downloaded with, so it needs no server online. A file of several
  episodes counts as watched once all of them are.
- **A download whose title has left the library still plays**, from its
  file (`Download.entryOnItsOwn` in the core, `AppModel.entryOnItsOwn`): a
  stand-in film or episode made from what the download kept, with no
  server's copy to go to, its history under the ID it was downloaded
  with. Nothing follows it: a film plays alone, an episode in a show of
  its own, so Next is greyed and the player closes at the end.
- **A download's menu** (held, on a poster or a row) has Go to Film or Go
  to Show, Mark as Watched and Download Another Version; a show's and a
  season's have Go to Show, Mark Episodes as Watched, for the episodes
  listed only, and pausing, resuming, cancelling and removing them. Go to Show opens the page at the season
  (`Route.season`), on the navigation of the tab on show, as other links
  do. A title no longer in the library says so on its row, and Go to is
  disabled with the reason.
- **All of a collection's films** (Download All on its page) are planned
  by `FilmBatch`, in the collection's order, with the same question first;
  both batches are a `DownloadBatch`. In Downloads they are films like any
  other.
- **A playlist, kept downloaded** (the Download menu on its page, not on
  the TV): a tap asks for 1080p, held for the other sizes. `PlaylistBatch`
  plans every film and episode the playlist plays (`PlaybackQueue`, so a
  show is its numbered episodes outside the specials), with the same
  question and skipping as a season. Confirming also **keeps** the
  playlist (`KeptPlaylists`): whatever it plays later, added here or
  arriving through iCloud, downloads at the same size and sound with no
  question, a new episode of a show in it too. A season's or a show's
  downloads have no such thing.
  - **One size or two** (`KeptPlaylist.sizes`), the lighter first: every
    title at the first, then every title at the second ("Audio Only + 480p"
    in the menu, "Two Other Sizes" for the rest). With one kept, "Also Keep"
    adds a second and "Keep at Another Size Instead" replaces it. Each size
    has its own `handled`, so a second one fetches only itself. With two,
    `DownloadScope.missingSize` says what is missing (`Download.meets`):
    sound alone never passes for a picture, nor a picture for the sound,
    and a picture at least as large does for a smaller one. The page counts
    each size (`EpisodeDownloadState.kept`), and a title is downloaded once
    it is here at both.
  - **Saved as 0.9.5 did**: the first size in the fields it had, the second
    in the optional `second`, which an older version ignores.
  - **The keep is each device's own, never synced**, and no part of the
    CloudKit schema: `kept-playlists.json`, in the `Downloads` folder, so
    out of backups too.
  - `KeptPlaylists.pickUp` runs each time the playlists or the catalog
    change, once the download manager has started, and is the only thing
    that queues for a kept playlist, the first time as well. It
    remembers what it has seen to by playlist item (`handled`): a download the
    person removes or cancels on its own does not come back, unless the
    title is taken out of the playlist and added again.
  - **Taking a title out of the playlist leaves its download**: it may be
    in another playlist, or downloaded on its own. A playlist deleted, here
    or on another device, is no longer kept, and its downloads stay.
  - Cancel Downloads cancels what is unfinished and keeps on keeping;
    Remove Downloads removes everything the playlist plays and stops, and
    so does Delete All on the Downloads page. Stop Keeping Downloaded
    removes nothing. The page says "12 of 14 Downloaded" and "Kept downloaded at 1080p".
  - Stories 39 and 111 to 114.
- `POTLUCK_DOWNLOAD_PLAYLIST='Night@480p'` opens the playlist's page with
  the confirmation up (`Night@audio+480p` for two sizes);
  `POTLUCK_DOWNLOAD_CONFIRM=1` downloads and keeps it
  at once. `POTLUCK_DOWNLOAD_MENU=playlist` with `POTLUCK_OPEN_PLAYLIST`
  shows its menu in a popover. Story 39 adds a film to a kept playlist.
- `POTLUCK_DOWNLOAD_SOUND=es` gives `POTLUCK_DOWNLOAD`'s sound language;
  with `POTLUCK_DOWNLOAD_MENU=film` the popover has the Sound choices.
- `POTLUCK_DOWNLOAD='Tears of Steel@480p'` (or `@audio`) downloads at launch in a debug
  build (with `POTLUCK_EPISODE` for a show), and `POTLUCK_TAB=downloads`
  shows the list. `POTLUCK_DOWNLOAD_SEASON='<show>@s1'` (`@all`,
  `@unwatched`, then an optional `@720p`) opens the show's page with the
  confirmation up and queues nothing; `POTLUCK_DOWNLOAD_CONFIRM=1` queues
  it at once. `POTLUCK_DOWNLOAD_MENU=season` (or `show`, or `film` on a
  film's page from `POTLUCK_OPEN`) shows that menu's items in a popover,
  for pictures. Against the servers on the virtual
  machine only without `POTLUCK_DOWNLOAD_CONFIRM`.
  `POTLUCK_DOWNLOAD` takes several titles joined by `;`, and
  `POTLUCK_DOWNLOAD_PAUSE_ALL=20` (and `POTLUCK_DOWNLOAD_RESUME_ALL=40`)
  pause and resume them all that many seconds after launch.
  `POTLUCK_DOWNLOAD_BLIP=20` drops every download's
  connection 20 seconds after launch, as a network blip would (`=20,45`
  for several). The dev films are the ones to download: never download
  from the servers on the virtual machine, whose library is the person's.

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

## Servers on a virtual machine

`dev/vm-servers` runs three more servers, c, d and e, on a Linux virtual
machine, with a real library shared out between them: films on one, two or
all three servers, and shows split by season or episode. It works over ssh
from the Mac and is set up per machine in `dev/vm-servers.local.toml`; if
that file is missing, this machine has no such servers. dev/README.md has the
details.

```sh
dev/vm-servers status
dev/vm-servers offline c [--hang]
dev/vm-servers online c
dev/vm-servers sleep-vm        # the whole machine goes to sleep; all three go away
dev/vm-servers wake-vm
POTLUCK_PASSWORD=potluck-dev swift run --package-path Packages/PotluckCore \
  potluck-catalog $(dev/vm-servers remotes --all)
```

- **`dev/vm-servers.local.toml` is never committed**, and nothing from it
  goes anywhere in the repository: no ssh host, address, folder path, or film
  or show title. The same goes for output of `status` and `potluck-catalog`
  against these servers: keep it out of commits, tests and docs. Tests that
  need known titles use the Blender films on servers a and b.
- **The library belongs to the person and is only ever read.** It is mounted
  read only; never copy, move, rename or write to it.
- Like servers a and b, these are shared by every worktree: bring a server
  back, and wake the machine, when you finish.
- A program that gets "No route to host" from these servers while `curl`
  works is being refused by macOS's Local Network permission. Agents'
  terminals usually are: run `dev/vm-servers tunnel` and pass
  `$(dev/vm-servers remotes --all --tunnel)` instead, and close it with
  `tunnel --stop` when you finish. See dev/README.md.
