# Releasing to TestFlight

What is ready in the repository, and the steps that need the person who owns
the Apple developer account. Nothing here has been uploaded, and no App Store
Connect record exists yet. Written on 2026-12-08, with Xcode 27.2.

The parts about licences and export rules are a reading of them, not legal
advice.

## What the repository already has

| Thing | Where | Notes |
| --- | --- | --- |
| Version and build number | `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` | 0.1.0 (1). Shown in About & Licences. |
| App icon | `App/Assets.xcassets/AppIcon.appiconset` | A placeholder, drawn by `scripts/make-placeholder-icon`. |
| Export compliance | `ITSAppUsesNonExemptEncryption: false` in `project.yml` | See [Export compliance](#export-compliance). |
| Privacy manifest | `App/PrivacyInfo.xcprivacy` | Collected only when a person sends feedback: their message, diagnostics, an optional email. No tracking, four reasons for system calls. |
| Licences screen | Servers → About & Licences; on the Mac also the app menu | Written by `scripts/update-licences`. See [Licences](#licences). |
| Entitlements | `App/PotluckPlayer.entitlements` | Sandbox, outgoing network, iCloud (CloudKit), Keychain sharing. No push. |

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
| App icon and Top Shelf image | Missing. A TV icon is layered images in a brand asset (`App Icon & Top Shelf Image`), which `scripts/make-placeholder-icon` does not draw. App Store Connect refuses a TV build without it. |
| Entitlements | `App/TV/PotluckPlayerTV.entitlements`: iCloud (CloudKit, the same container) and Keychain sharing (the same group). No sandbox entry: that is the Mac's. In the simulator the app finds its Keychain group and opens the iCloud container. |
| A signed build | Not tried. Needs an Apple TV registered on the team, or an archive for TestFlight. |
| iCloud Keychain on a real Apple TV | Not tried. The servers are meant to arrive from the person's other devices this way; if they do not on a device, adding one in the Servers tab still works. |
| Local network | The same `NSLocalNetworkUsageDescription` and plain-http settings as the other app. The question appears the first time a server on the local network is reached. |
| The platform in App Store Connect | For the account's owner: the app's page → **Add Platform** → tvOS, once there is a build to upload. |
| Engines | Both are built in, as elsewhere. Build with `POTLUCK_ENGINES=mpv` for an upload, for the reasons in [Licences](#licences). |

## Before every upload

```sh
scripts/check-license-headers
scripts/update-licences --check     # the licences screen matches the packages
swift test --package-path Packages/PotluckCore
swift test --package-path Packages/PlayerKit
swift test --package-path Packages/OrfisKit
```

Then raise the build number. App Store Connect refuses a build number it has
already seen for the same version, so every upload needs a new one: change
`CURRENT_PROJECT_VERSION` in `project.yml`, or pass it to the one build as
below. Change `MARKETING_VERSION` when the version people see changes.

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
history to iCloud: the servers screen shows "Failed" next to Watch history.

1. Make sure development knows every field. Start the team-signed build from
   Xcode or the command line (AGENTS.md), play a film for a few seconds and
   press Sync Now in the servers screen. A build from before the `origin`
   field existed never saved one, so do this with a current build.
2. Open the [CloudKit Console](https://icloud.developer.apple.com) → the
   container `iCloud.com.penard.potluckplayer` → Schema → Record Types, in
   Development. The record type `WatchEntry` must have exactly these fields:

   | Field | Type |
   | --- | --- |
   | `position` | Double |
   | `duration` | Double |
   | `isPlayed` | Int(64) |
   | `updatedAt` | Date/Time |
   | `origin` | String |

   If `origin` is missing, repeat step 1 with a current build.
3. Press **Deploy Schema Changes…** and confirm.

Things to know:

- A field deployed to production can never be removed or change its type.
  New fields can be added later, and are deployed the same way.
- No indexes are needed: the app reads changes to its zone and never runs a
  query. (To browse records in the console, add a Queryable index on
  `recordName`.)
- The zone `WatchHistory` is not part of the schema. The app creates it in
  each person's own database the first time it saves.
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

### 4. Archive

Build release archives with mpv only. docs/player-engines.md recommends it
(a third of the size), and About & Licences only covers VLC's own licence,
not those of the many libraries inside VLCKit (see [Licences](#licences)).
The variable must be in the environment of `xcodebuild`, so archive from a
terminal, not from Xcode's menu. A build folder of its own keeps the choice
of engines from mixing with the debug builds.

```sh
xcodegen generate

# iPad and iPhone
POTLUCK_ENGINES=mpv xcodebuild archive -project PotluckPlayer.xcodeproj -scheme PotluckPlayer \
  -destination 'generic/platform=iOS' -derivedDataPath .build/release \
  -archivePath .build/archives/PotluckPlayer-iOS \
  -allowProvisioningUpdates CURRENT_PROJECT_VERSION=2

# Mac
POTLUCK_ENGINES=mpv xcodebuild archive -project PotluckPlayer.xcodeproj -scheme PotluckPlayer \
  -destination 'generic/platform=macOS' -derivedDataPath .build/release \
  -archivePath .build/archives/PotluckPlayer-macOS \
  -allowProvisioningUpdates CURRENT_PROJECT_VERSION=2
```

Both platforms may use the same build number. `-allowProvisioningUpdates`
needs the team's account in Xcode → Settings → Accounts.

To check that the release configuration still builds, without signing
anything, as CI would:

```sh
xcodebuild -project PotluckPlayer.xcodeproj -scheme PotluckPlayer -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath .build/xcode CODE_SIGNING_ALLOWED=NO build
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

**If VLC is ever built into a release**, the screen lists VLCKit itself
(LGPL 2.1) and where its source is, but not the dozens of libraries inside
it, each with its own notice. That list would have to be written first.

## Export compliance

`ITSAppUsesNonExemptEncryption` is `false`, so App Store Connect does not ask
about encryption at each upload.

The reasoning: the app has no encryption of its own design. What it has is
standard: the system's TLS for `https` and iCloud, and the TLS libraries
inside mpv's FFmpeg (OpenSSL, GnuTLS), which only come into play if a
server is ever reached over `https`; today every server is reached over
plain `http`. Apple treats an app that only uses standard encryption for
ordinary purposes like this as exempt.

One thing to know before a public App Store release, not for TestFlight:
because mpv brings its own copies of those standard algorithms instead of
only using the system's, Apple's questionnaire may count the app under
"standard encryption algorithms instead of, or in addition to, Apple's",
which can require a declaration for distribution in France. Answer the
questionnaire once by hand in App Store Connect at that point, and change
the key if its answer differs.

## Not done, and why

- **No upload, no App Store Connect record, no distribution signing.** They
  need the account's owner.
- **No run on a real iPad or iPhone.** It needs a device registered on the
  team.
- **The iPhone layout does not exist yet**, but the build installs on
  iPhones (`TARGETED_DEVICE_FAMILY` is `1,2`). TestFlight will offer it to
  testers' iPhones. To hold it back, set that to `"2"` in `project.yml`.
- **A real icon.** The placeholder is enough for TestFlight.
