# Releasing to TestFlight

What is ready in the repository, and the steps that need the person who owns
the Apple developer account. Nothing here has been uploaded, and no App Store
Connect record exists yet. Written on 2026-12-08, with Xcode 27.2; the
parts about Xcode Cloud on 2026-12-09.

The parts about licences and export rules are a reading of them, not legal
advice.

## What the repository already has

| Thing | Where | Notes |
| --- | --- | --- |
| Version and build number | `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` | 0.8.5. Shown in About & Licences, with the build number. |
| App icon | `App/Assets.xcassets/AppIcon.appiconset` | The pot, drawn by `scripts/make-app-icon`, with dark and tinted versions for iOS 18 and later. |
| Export compliance | `ITSAppUsesNonExemptEncryption: false` in `project.yml` | See [Export compliance](#export-compliance). |
| Privacy manifest | `App/PrivacyInfo.xcprivacy` | Collected only when a person sends feedback: their message, diagnostics, an optional email. No tracking, four reasons for system calls. |
| Licences screen | Servers → About & Licences; on the Mac also the app menu | Written by `scripts/update-licences`. See [Licences](#licences). |
| Entitlements | `App/PotluckPlayer.entitlements` | Sandbox, outgoing network, iCloud (CloudKit), Keychain sharing. No push. |
| A release without VLC | The target `PotluckPlayerRelease` in `project.yml`, which the `PotluckPlayer` scheme archives | See [Which engines a release has](#which-engines-a-release-has). |
| Xcode Cloud | `ci_scripts/ci_post_clone.sh` and `ci_scripts/Package.resolved` | See [Xcode Cloud](#xcode-cloud). The workflow itself is the account owner's to create. |

Checked on 2026-12-08: the Release configuration builds unsigned for an iPad
or iPhone (`generic/platform=iOS`) and for the Mac, and the team-signed debug
build for the Mac carries the entitlements above.

## The Apple TV app

The first TestFlight is for the iPad, iPhone and Mac. The Apple TV app
(`PotluckPlayerTV` in `project.yml`, scheme of the same name) builds and
runs in the simulator and is not ready to upload. It has the same bundle ID,
so the same App Store Connect record can hold it. What it still needs:

| Thing | State |
| --- | --- |
| App icon and Top Shelf image | `App/TV/Assets.xcassets`, the brand asset `App Icon & Top Shelf Image`: the pot in three layers at 400x240 and 1280x768, and both Top Shelf images, drawn by `scripts/make-app-icon`. |
| Entitlements | `App/TV/PotluckPlayerTV.entitlements`: iCloud (CloudKit, the same container) and Keychain sharing (the same group). No sandbox entry: that is the Mac's. In the simulator the app finds its Keychain group and opens the iCloud container. |
| A signed build | Not tried. Needs an Apple TV registered on the team, or an archive for TestFlight. |
| iCloud Keychain on a real Apple TV | Not tried. The servers are meant to arrive from the person's other devices this way; if they do not on a device, adding one in the Servers tab still works. |
| Local network | The same `NSLocalNetworkUsageDescription` and plain-http settings as the other app. The question appears the first time a server on the local network is reached. |
| The platform in App Store Connect | For the account's owner: the app's page → **Add Platform** → tvOS, once there is a build to upload. |
| Engines | Both are built in, and its scheme archives the same target it runs. Before an upload it needs a target without VLC, as the other app has: see [Adding the Apple TV](#adding-the-apple-tv). |

## Before every upload

```sh
scripts/check-license-headers
scripts/update-licences --check     # the licences screen matches the packages
swift test --package-path Packages/PotluckCore
swift test --package-path Packages/PlayerKit
swift test --package-path Packages/OrfisKit
```

Then, for an upload by hand, raise the build number. App Store Connect
refuses a build number it has already seen for the same version, so every
upload needs a new one: change `CURRENT_PROJECT_VERSION` in `project.yml`,
or pass it to the one build as below. A build from Xcode Cloud gets its
number from Xcode Cloud instead: see [Build numbers](#build-numbers). Change
`MARKETING_VERSION` when the version people see changes.

## One-time steps, for the account's owner

### 1. The app's record in App Store Connect

1. In [App Store Connect](https://appstoreconnect.apple.com) → Apps → **+** →
   New App. Tick **iOS** and **macOS**, so one record holds both and testers
   get the Mac and iPad app from one TestFlight page.
2. Bundle ID: `com.penard.potluckplayer`. Xcode's automatic signing has
   already registered it, with iCloud turned on. Name: Potluck Player (the
   name must be free on the App Store; pick another if it is taken). SKU:
   anything, for example `potluck-player`.
3. App Privacy → "Data Collected", three types, each used for **App
   Functionality** only, none for tracking, and each answered as linked to
   the person (a report with a reply email ties the rest to it). They match
   `App/PrivacyInfo.xcprivacy`:
   - Contact Info → **Email Address**: optional, only to get a reply.
   - User Content → **Customer Support**: what a person writes in Send
     Feedback.
   - Diagnostics → **Other Diagnostic Data**: device model, system and app
     version, locale, time zone and memory; with a bug report, the app's
     recent log unless the person leaves it out.

   All of it is sent only when a person chooses Send Feedback, to Orfis, the
   developers' feedback service. Otherwise the app sends nothing to anyone
   but the Jellyfin servers the person adds, and iCloud. These answers are
   a proposal: they are the account owner's to give.

### 2. The iCloud schema, to production

Builds started from Xcode use CloudKit's **development** environment.
TestFlight and App Store builds use **production**, which starts empty and,
unlike development, does not learn record types and fields from what the app
saves. Until the schema is deployed, a TestFlight build cannot save watch
history or favourites to iCloud: the servers screen shows "Failed" next to
Watch history and favourites.

The schema is `cloudkit/schema.ckdb`, in the repository (see "iCloud
schema" in AGENTS.md). It has the record types `WatchEntry` (`position`
and `duration` Double, `isPlayed` Int(64), `updatedAt` Date/Time, `origin`
String), `Favourite` (`isFavourite` Int(64), `updatedAt` Date/Time),
`Playlist` (`name` String, `position` Double, `isDeleted` Int(64),
`updatedAt` Date/Time) and `PlaylistItem` (`playlist` and `item` String,
`position` Double, `isRemoved` Int(64), `updatedAt` Date/Time). Until
`Playlist` and `PlaylistItem` are deployed, playlists stay on each device:
their sync fails quietly, in the log only, and the servers screen shows
nothing for it.

1. Once, save a CloudKit management token: CloudKit Console → Settings →
   Tokens & Keys → add a Management Token, then
   `xcrun cktool save-token --type management` and paste it. It stays in the
   Keychain; `scripts/cloudkit-schema` uses it and never shows it.
2. `scripts/cloudkit-schema diff` compares the file with production and
   development. If development differs, `scripts/cloudkit-schema import`
   shows the difference, asks, and imports the file into development.
   (Without a token: start the team-signed build, play a film for a few
   seconds, add a film to Favourites and remove it, make a playlist with a
   film in it and take the film out, press Sync Now; then
   check the fields in the console, Schema → Record Types, in Development.)
3. Try a team-signed build against development: play a film, favourite one,
   add one to a playlist, Sync Now, and the servers screen shows no
   "Failed"; the log says how many playlists were synced.
4. Open the [CloudKit Console](https://icloud.developer.apple.com) → the
   container `iCloud.com.penard.potluckplayer` → **Deploy Schema
   Changes…**, and confirm. Nothing else can deploy to production: `cktool`
   has no command for it.
5. `scripts/cloudkit-schema diff` again: production must now be the same as
   the file.

Things to know:

- A field deployed to production can never be removed or change its type.
  New fields can be added later, and are deployed the same way.
- No indexes are needed: the app reads changes to its zone and never runs a
  query. (To browse records in the console, a record type needs a
  Queryable index on `recordName`: `"___recordID" REFERENCE QUERYABLE` in
  the file. Add it there and import it, so the file stays the same as the
  container.)
- The zones `WatchHistory`, `Favourites` and `Playlists` are not part of
  the schema.
  The app creates each in the person's own database the first time it saves
  to it.
- Development and production hold different data. History made with builds
  from Xcode does not appear in a TestFlight build. What was watched on the
  servers with other apps is imported again when the build first sees each
  server, and that a server was imported is itself synced (an entry named
  `import:<remote>`), so it happens once per environment.

### 3. Push notifications: not now

The app has no push entitlement and does not ask iCloud to wake it. It syncs
watch history when it starts, when it comes to the front, after a film, every
two minutes while open, and on Sync Now. So a film watched on the iPad shows
as watched on the Mac within two minutes if the Mac's app is open, and
otherwise the next time it is opened. Nothing is lost.

Recommended for the first TestFlight build: leave it. Sync as it stands needs
no extra capability, and a missing or wrong push entitlement is a common
reason for a rejected upload.

If live updates are wanted later, it takes all of these together:

- the Push Notifications capability on the App ID (the developer website, or
  Xcode's Signing & Capabilities);
- `aps-environment` in the entitlements for iPad and iPhone, and
  `com.apple.developer.aps-environment` for the Mac;
- Background Modes → Remote notifications for iPad and iPhone;
- a database subscription (`CKDatabaseSubscription`) created by
  `CloudKitWatchHistorySync`, and the app registering for remote
  notifications and syncing when one arrives.

## Each release

### Which engines a release has

A release has mpv only. docs/player-engines.md recommends it (a third of
the size), and About & Licences only covers VLC's own licence, not those of
the many libraries inside VLCKit (see [Licences](#licences)).

Nobody has to remember this. The VLC engine is a module of its own in the
player package (`PlayerKitVLC`), and VLCKit is in an app only when the app
links that module. `project.yml` has two targets for the app, the same in
everything else:

| Target | Engines | Built by the `PotluckPlayer` scheme for |
| --- | --- | --- |
| `PotluckPlayer` | mpv and VLC, with the switch between them | Run, Test, Profile, and `xcodebuild … build` in either configuration |
| `PotluckPlayerRelease` | mpv | Archive: Xcode's Product → Archive, `xcodebuild archive`, and Xcode Cloud |

`PotluckPlayerRelease` ends its build with a check that stops the archive
if anything of VLC's is in the app. About & Licences lists the engines the
app has, so a release shows no VLC there, and the servers screen has no
choice of player to offer.

`POTLUCK_ENGINES` (AGENTS.md) still leaves an engine out of the package
altogether, for measuring one alone. A release does not depend on it.

### 4. Archive

By hand, from Xcode (Product → Archive, with the `PotluckPlayer` scheme and
"Any iOS Device" or "My Mac" chosen) or from a terminal. A build folder of
its own keeps the archive apart from the debug builds.

```sh
xcodegen generate

# iPad and iPhone
xcodebuild archive -project PotluckPlayer.xcodeproj -scheme PotluckPlayer \
  -destination 'generic/platform=iOS' -derivedDataPath .build/release \
  -archivePath .build/archives/PotluckPlayer-iOS \
  -allowProvisioningUpdates CURRENT_PROJECT_VERSION=2

# Mac
xcodebuild archive -project PotluckPlayer.xcodeproj -scheme PotluckPlayer \
  -destination 'generic/platform=macOS' -derivedDataPath .build/release \
  -archivePath .build/archives/PotluckPlayer-macOS \
  -allowProvisioningUpdates CURRENT_PROJECT_VERSION=2
```

Both platforms may use the same build number. `-allowProvisioningUpdates`
needs the team's account in Xcode → Settings → Accounts.

To check that the release still builds, without signing anything, as CI
does (the "Release archive" job):

```sh
ci_scripts/ci_post_clone.sh
xcodebuild archive -project PotluckPlayer.xcodeproj -scheme PotluckPlayer \
  -destination 'generic/platform=iOS' -derivedDataPath .build/release \
  -archivePath .build/release/PotluckPlayer-iOS \
  -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO
```

### 5. Upload

1. `open .build/archives/PotluckPlayer-iOS.xcarchive` shows it in Xcode's
   Organizer. Distribute App → **TestFlight & App Store** (or TestFlight
   Internal Only, for a build that can never go further). Xcode signs it for
   distribution and uploads it. Repeat for the Mac archive.
2. The first upload makes Xcode create a distribution certificate and
   provisioning profiles for the team. It may ask for the account's
   password or a second factor.
3. A few minutes later the build appears under TestFlight in App Store
   Connect. Apple's automatic checks send an email if something in the build
   is refused (a missing icon size, a privacy reason, an entitlement).

### 6. Testers

- **Internal testers** are people on the developer team in App Store Connect
  (up to 100). They get the build as soon as it has been processed, with no
  review. This is the route for the owner's own devices.
- **External testers** (friends who are not on the team) need the build to
  pass Beta App Review first. Two things to settle before asking for it:
  - The reviewer has to be able to use the app, which means a Jellyfin
    server they can reach and a login for it, given in the review notes.
    The app only allows plain `http` to the local network and to Tailscale
    addresses (AGENTS.md, "Plain http"), so a demo server on the internet
    would need `https` or a change there.
  - Giving the app to other people is distribution under the LGPL. See the
    next section.

## Xcode Cloud

Xcode Cloud can do steps 4 and 5: archive for iOS and the Mac and hand both
to TestFlight, when a tag is pushed or when asked. The repository is ready
for it; the workflow is the account owner's to create, once, in Xcode.
Nothing here has been run in Xcode Cloud yet: the script was run on a Mac,
in a fresh clone, and the archives built from what it made.

### What the repository does for it

- **`ci_scripts/ci_post_clone.sh`** runs right after Xcode Cloud clones the
  repository. The Xcode project is not in the repository, so the script
  makes it: it installs XcodeGen with Homebrew (the latest version, as the
  GitHub workflow does; it is skipped when XcodeGen is already there), runs
  `xcodegen generate`, and prints the versions of everything.
- **`ci_scripts/Package.resolved`** holds the version of every package the
  app is built from. Xcode Cloud does not choose versions itself: it builds
  from the `Package.resolved` inside the Xcode project, which a generated
  project does not have, so the script copies this one in.
  `scripts/update-licences` writes the file from the packages' own pins and
  `--check` fails when it no longer matches them, so a build in Xcode Cloud
  has exactly the versions About & Licences lists.
- **The archive has mpv only** because of what the scheme archives
  ([above](#which-engines-a-release-has)). No environment variable is
  involved, and the workflow needs none.
- There is no `ci_pre_xcodebuild.sh` or `ci_post_xcodebuild.sh`: nothing
  needs them.

### Build numbers

Xcode Cloud numbers its builds itself, from 1 upwards, one for every build
of any workflow, and App Store Connect uses that number for a build Xcode
Cloud hands to TestFlight, whatever `CURRENT_PROJECT_VERSION` says. The
repository leaves it at that: no script touches the build number.

The first upload by hand was build 1, which is also where Xcode Cloud
starts, and App Store Connect refuses a number it has seen. So before the
first run, set where Xcode Cloud counts from (step 5 below). Once Xcode
Cloud is in use, an upload by hand needs a number higher than Xcode
Cloud's latest.

### Creating the workflow, once

It needs the Admin or App Manager role on the team, the app's record in
App Store Connect (step 1 above), and the branch with `ci_scripts/` merged
to `main` and pushed.

1. `xcodegen generate`, open `PotluckPlayer.xcodeproj` in Xcode, and choose
   the `PotluckPlayer` scheme.
2. Product → Xcode Cloud → **Create Workflow…**. Choose the app, Potluck
   Player. If Xcode lists the two targets separately, choose
   `PotluckPlayerRelease`; they are one app with one bundle ID.
3. Xcode shows a first workflow. Choose **Edit Workflow…** before going on
   and set it up:
   - **General**: name it `TestFlight`. Leave "Restrict editing" as it is.
   - **Environment**: Xcode 27.2 (the version in
     `.github/workflows/ci.yml`), the latest macOS it offers. Leave "Clean"
     off. **No environment variables.**
   - **Start Conditions**: delete "Branch Changes". Add **Tag Changes**,
     with Custom Tags → "Tags beginning with" `v`. Starting it by hand
     needs no condition: any workflow can be started from Xcode or App
     Store Connect.
   - **Actions**: add **Archive**, platform iOS, scheme `PotluckPlayer`,
     Deployment Preparation **TestFlight (Internal Testing Only)**. Add a
     second **Archive**, platform macOS, the same scheme and the same
     preparation. Delete any other action (Build, Test, Analyze). There is
     no configuration to choose: the scheme archives in Release.
   - **Post-Actions**: add **TestFlight Internal Testing** for the iOS
     archive and choose the group of internal testers; add it again for
     the macOS archive.
4. Go on to **Grant Access**: Xcode opens GitHub to install the Xcode Cloud
   app on `penard-monkey/potluck-player`. Only this repository is needed:
   every package comes from a public repository or is in this one. Finish
   with **Complete**. Do not tick "Start a build" if it is offered: the
   build number comes first.
5. In App Store Connect → the app → **Xcode Cloud** → Settings → **Build
   Number** → Edit next to Next Build Number: set it higher than every
   build uploaded by hand. `10` leaves room.
6. Start the workflow by hand once, to see it through: in Xcode, the Report
   navigator → Cloud → the workflow → **Start Build…**, on `main`. The log
   of the post-clone script is under the build's "Run ci_post_clone.sh
   script" step.

Things to know:

- The workflow is kept in App Store Connect, not in the repository.
- A first build takes longer: Xcode Cloud downloads the engines' binaries,
  VLCKit's among them even though no archive links it, because the package
  names it.
- Xcode Cloud signs for distribution itself. Nothing about signing changes
  in the repository, and no certificate or key is given to anyone.
- It does not run the tests or the checks under
  [Before every upload](#before-every-upload). GitHub's CI runs them on
  every push to `main`, so tag a commit of `main` whose CI run is green.
- CloudKit's production schema (step 2) must be deployed before a
  TestFlight build can sync, wherever the build was made.

### Cutting a release

1. If the version people see changes, change `MARKETING_VERSION` in
   `project.yml` in a pull request, and merge it. The tag does not set the
   version: it only starts the build.
2. Tag the commit of `main` to release, and push the tag:

   ```sh
   git switch main && git pull
   git tag v0.8.5        # the version, or v0.8.5-2 for another build of it
   git push origin v0.8.5
   ```

3. Xcode Cloud archives both platforms and gives them to the internal
   testers. App Store Connect → the app → Xcode Cloud shows the build, and
   TestFlight shows it a few minutes after it finishes.

To build without a tag, start the workflow by hand, as in step 6 above.

### Adding the Apple TV

Not yet: see what is left in [The Apple TV app](#the-apple-tv-app). When
that table is done:

1. In `project.yml`, give the TV app a release target the way the other
   app has one: move what `PotluckPlayerTV` has into a template, keep
   `PotluckPlayerTV` with `PlayerKitVLC` and `POTLUCK_VLC_ENGINE`, add
   `PotluckPlayerTVRelease` without them and with the same "No VLC in a
   release" check, and have the `PotluckPlayerTV` scheme archive it.
2. Add the tvOS platform to the app's record (App Store Connect → the app
   → Add Platform).
3. In the workflow, add a third **Archive** action, platform tvOS, scheme
   `PotluckPlayerTV`, and its TestFlight post-action.

## Licences

About & Licences lists the app's own licence (MPL 2.0) and every library in
the build with its licence text and a link to the source of that exact
version. It is written from the resolved packages:

```sh
scripts/update-licences            # after any change to a Package.resolved; needs the network
scripts/update-licences --check    # CI runs this
```

The mpv engine's libraries come as prebuilt binaries with no licence files,
so the script holds a table of them (licence, version, source). It reads
which binaries MPVKit links from MPVKit's own `Package.swift` and stops when
one is new or comes from a different build, so the table cannot silently go
out of date. Updating MPVKit therefore means looking up what its new builds
are made from; the script's messages say where.

What the LGPL asks for once the app is given to others, and where it stands:

| What | State |
| --- | --- |
| Say that the app uses the library, and under which licence | Done: About & Licences |
| Include the licence texts (LGPL and the GPL it refers to) | Done |
| Offer the library's source, with build scripts | Links to each project at the version used, and to MPVKit's build scripts at the tag used. See below. |
| Let people swap in their own build of the library | mpv is linked statically, so this needs everything to link the app again: the app's source is public under MPL 2.0, with build instructions |
| LGPL 3.0: devices that refuse changed software | Anyone can build the app from source and install it with their own Apple account. Lawyers disagree on whether that is enough for an iPad; see docs/player-engines.md |

**To decide: where the source is offered from.** The links go to other
people's repositories. The LGPL puts the duty on whoever distributes: if
MPVKit or a build repository disappears, the offer breaks. The safe course,
before the first build goes to anyone outside the team, is to fork (or keep
an archive of) `mpvkit/MPVKit` and its build repositories at the tags used,
and FFmpeg and mpv at theirs, and point the links at those copies. For
builds that only go to the owner's own devices nothing is needed.

**If VLC is ever built into a release** (it is not: see
[Which engines a release has](#which-engines-a-release-has)), the screen
lists VLCKit itself
(LGPL 2.1) and where its source is, but not the dozens of libraries inside
it, each with its own notice. That list would have to be written first.

## Export compliance

`ITSAppUsesNonExemptEncryption` is `false`, so App Store Connect does not ask
about encryption at each upload.

The reasoning: the app has no encryption of its own design. What it has is
standard TLS, used only to reach the person's own servers and iCloud:

- the system's, through `URLSession`, for the app's own requests to a
  server at `https://` (catalogs, posters, history, sign-in) and for
  iCloud. Apple counts encryption built into the operating system as
  exempt;
- **mpv's own, for the video itself** from a server at `https://`: MPVKit
  builds FFmpeg with GnuTLS (and links OpenSSL), so the stream is fetched
  over a TLS library bundled with the app, not the system's. Servers have
  been reachable over `https` since addresses gained a scheme (PR #27), so
  this code runs whenever a person adds an `https` server, including the
  demo servers App Review uses. Over plain `http` on the local network or
  Tailscale nothing of it runs.

**Open, for the account's owner:** whether that bundled TLS keeps the app
under `ITSAppUsesNonExemptEncryption: false`. Apple's table counts "an
industry standard algorithm, not provided within the Apple operating
system" apart from the system's, which can call for the French encryption
declaration when the app is sold in France. The owner decided (2026-12-13)
to leave France out of availability instead of filing it. Before the first
App Store submission, answer the App
Encryption Documentation questionnaire once by hand in App Store Connect
and change the key in `project.yml` if its answer differs.
docs/app-store.md, "8. Export compliance", has Apple's wording and the
steps.

## Not done, and why

- **No upload, no App Store Connect record, no distribution signing.** They
  need the account's owner.
- **No run on a real iPad or iPhone.** It needs a device registered on the
  team.
- **The iPhone layout does not exist yet**, but the build installs on
  iPhones (`TARGETED_DEVICE_FAMILY` is `1,2`). TestFlight will offer it to
  testers' iPhones. To hold it back, set that to `"2"` in `project.yml`.
