# Submitting to the App Store

The owner's checklist for the first App Store release: iPhone, iPad and Mac
as one universal purchase at $0.99. The Apple TV comes in a later update.
docs/release.md covers what comes before this (the app's record, the iCloud
schema, archives, TestFlight, Xcode Cloud); this file starts where TestFlight
ends.

Written on 2026-12-10, from Apple's pages as they read that day; each rule
links to its source. Nothing here has been sent to App Store Connect. The
parts about licences and export rules are a reading of them, not legal
advice.

**Addresses.** The information site (the `site/` folder) is published at
`https://potluck-player.davidpena.online/`; the two demo Jellyfin servers
are `https://demo.potluck-player.davidpena.online` and
`https://demo2.potluck-player.davidpena.online` (docs/demo-server.md).
**One placeholder is left**: `<support email>`, the address people write
to, in `site/` and here, until the owner gives one.

**Waits for** the lane `app/server-address-quick-connect` (https addresses,
pasted addresses, Quick Connect). Until it is merged the app cannot reach a
demo server on the internet, and App Review cannot use the app.

## In order

1. [Agreements, tax and banking](#1-agreements-tax-and-banking)
2. [Price, availability and universal purchase](#2-price-availability-and-universal-purchase)
3. [What the app itself still needs](#3-what-the-app-itself-still-needs)
4. [The demo servers and the site](#4-the-demo-servers-and-the-site)
5. [Metadata](#5-metadata)
6. [Age rating](#6-age-rating)
7. [App Privacy](#7-app-privacy)
8. [Export compliance](#8-export-compliance)
9. [Screenshots](#9-screenshots)
10. [App Review information](#10-app-review-information)
11. [Guidelines worth answering before they are asked](#11-guidelines-worth-answering-before-they-are-asked)
12. [Submit](#12-submit)
13. [The LGPL: a decision for the owner](#13-the-lgpl-a-decision-for-the-owner)
14. [Later](#14-later)

## 1. Agreements, tax and banking

A paid app needs the **Paid Apps Agreement**, which only the Account Holder
can accept, in App Store Connect → Business (Agreements, Tax, and Banking).
Without it "you can only offer your app for free", and it "must be active in
order for you to submit or update paid apps".
([Set a price](https://developer.apple.com/help/app-store-connect/manage-app-pricing/set-a-price),
[Sign and update agreements](https://developer.apple.com/help/app-store-connect/manage-agreements/sign-and-update-agreements))

- [ ] Accept the Paid Apps Agreement (Account Holder).
- [ ] Add a bank account for payments.
- [ ] Fill in the tax forms: the U.S. tax form (W-8BEN-E for a company
      outside the United States, W-9 inside it) and any others App Store
      Connect asks for.
- [ ] Wait until the agreement shows **Active**. It can take a day or more
      after banking and tax are in.

## 2. Price, availability and universal purchase

**Universal purchase.** The app's record was made with iOS and macOS ticked
(docs/release.md, step 1), and both builds carry the bundle ID
`com.penard.potluckplayer`, so one record holds both platforms. "Once App
Store Review approves at least two platform versions, your app becomes
available as a universal purchase", and that cannot be undone. One purchase
then gives the iPhone, iPad and Mac app. The Apple TV joins the same record
later with Add Platform.
([Add platforms](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-platforms))

- [ ] App Store Connect → the app → **Pricing and Availability** → Price
      Schedule → base country (the owner's own, or the United States) →
      the price point of **$0.99** (USD). App Store Connect works out every
      other storefront's price from it. Pricing must be set before
      submitting.
- [ ] Availability: all countries and regions **except France**. The
      owner's decision (2026-12-13): France is left out rather than filing
      the French encryption declaration; see
      [export compliance](#8-export-compliance).
- [ ] Check that both the iOS and the macOS version are submitted together
      (step 12), so both are reviewed and the purchase is universal from the
      first day.
- [ ] Leave "Make this app available on Apple Vision Pro" and "iPhone and
      iPad apps on Apple silicon Macs" **off**: the Mac has its own app, and
      the iPad app running on a Mac would compete with it.

## 3. What the app itself still needs

Changes to the app before the build that is submitted.

| What | State |
| --- | --- |
| **A link to the privacy policy inside the app** | Done: Servers → Privacy Policy, beside About & Licences and Send Feedback, and in the Mac's app menu, opening `https://potluck-player.davidpena.online/privacy.html`; the Apple TV shows the address as text (`App/Model/PrivacyPolicy.swift`). Guideline 5.1.1(i): "All apps must include a link to their privacy policy in the App Store Connect metadata field **and within the app** in an easily accessible manner." |
| **https addresses** (`app/server-address-quick-connect`) | Done (PR #27), so the reviewer can reach `demo.potluck-player.davidpena.online`. |
| **No titles in the log** | Done: the log names a film by a salted code (`film tmdb-3fa2c1`), never by its title; see [App Privacy](#7-app-privacy). |
| **A launch request that hides the debug button** | Done: `POTLUCK_DEBUG_BUTTON=hidden`, which `scripts/app-store-screenshots` passes. |
| **A real app icon** | Done: the pot, drawn by `scripts/make-app-icon`, for the iPad, iPhone and Mac (with dark and tinted versions) and the Apple TV. Guideline 2.1 asks for final versions. |
| **The iPhone layout** | To check. docs/release.md says the iPhone layout does not exist yet. Check it on a 6.9" simulator before submitting: App Review tests the iPhone app too. |

## 4. The demo servers and the site

- [ ] Put the demo servers up and check them: docs/demo-server.md. Sign in
      from a TestFlight build on a phone **on mobile data**, not on the home
      network, at both addresses, and play a film from each.
- [ ] Publish `site/` at `https://potluck-player.davidpena.online/` (docs/demo-server.md,
      "The information site"). Fill in `<support email>` first, and check
      the date at the top of the privacy policy.
- [ ] Open the three URLs below in a private browser window: each must
      load, with no placeholder text left (guideline 2.1: "fully functional
      URLs … placeholder text, empty websites, and other temporary content
      should be scrubbed").

## 5. Metadata

Limits from [App information](https://developer.apple.com/help/app-store-connect/reference/app-information)
and [Platform version information](https://developer.apple.com/help/app-store-connect/reference/platform-version-information).
The description, promotional text, keywords and screenshots are **not
copied between platforms**: enter them for iOS and again for macOS.

| Field | Limit | Proposed |
| --- | --- | --- |
| Name | 2–30 characters | `Potluck Player` |
| Subtitle | 30 characters | `Your servers, one library` (25). Chosen by the owner; `All your Jellyfin, one library` (30) was not, to keep the trademark out of it. |
| Promotional text | 170 characters, optional, can change without review | See below |
| Description | 4000 characters | See below |
| Keywords | 100 **bytes**, commas, each keyword longer than two characters | `jellyfin,media server,home server,self-hosted,video player,movies,tv shows,mkv,library,merge,stream` (99) |
| Primary category | | **Entertainment** (what `LSApplicationCategoryType` already says in `project.yml`) |
| Secondary category | optional | **Photo & Video** |
| Copyright | | `2026 Potluck Player contributors` (App Store Connect adds the ©) |
| Support URL | required | `https://potluck-player.davidpena.online/support.html` |
| Marketing URL | optional | `https://potluck-player.davidpena.online/` |
| Privacy Policy URL | required for iOS and macOS | `https://potluck-player.davidpena.online/privacy.html` |
| What's New | 4000 characters | Not shown for the first version |

**On "Jellyfin" in the subtitle and keywords.** Guideline 5.2.1 forbids
using another's trademark in a way that suggests endorsement. Naming the
server software the app works with is common (Swiftfin, Infuse and others
do), and the site and description say the app is not made by the Jellyfin
project. The subtitle leaves the name out; the keywords keep it, which is
still the owner's call.

**Promotional text** (153 characters):

> Sign in to every Jellyfin server you use and browse them as one library.
> If a server goes to sleep mid-film, Potluck Player carries on from another copy.

**Description:**

> Potluck Player brings all your Jellyfin servers together in one library.
>
> Sign in to the server at home, the one at a friend's, the laptop that is
> only on some of the time. Films and shows that are on more than one server
> appear once. When you press play, Potluck Player picks the copy it can reach
> best; if that server goes away in the middle of a film, it carries on from
> another copy, where you were.
>
> ONE LIBRARY
> • Films, shows, seasons and episodes from every server, merged
> • Titles on a sleeping server stay listed, and play again as soon as a copy is back
> • Home with Continue Watching, Favourites, recently added films and new episodes
> • Browse by genre, collection or person; search, filter and sort everything at once
>
> PLAYS WHAT YOU HAVE
> • Plays almost any file as it is, with no conversion on the server
> • Falls back to the server's converted version when it has to
> • Chapters, sound and subtitle tracks in your languages, speed, sleep timer
> • Counts down into the next episode
> • AirPlay to a TV
>
> AT HOME AND AWAY
> • Reaches a server on your home network at home, and over its other addresses when you are out
> • What you watched, where you stopped and your favourites follow you through your own iCloud
>
> YOURS
> • No account of ours, no ads, no tracking
> • Your servers are never changed: the app does not even write back what you watched
> • Free software under the Mozilla Public License 2.0
>
> Potluck Player is a player for your own Jellyfin servers, or ones you have
> an account on. It comes with no films or shows. Potluck Player is not made by
> or affiliated with the Jellyfin project.

Check the description against the build that is submitted: every feature
it names must be in that build, on both platforms (try AirPlay from the Mac
too), or the macOS description leaves it out.

## 6. Age rating

App Store Connect → App Information → Age Rating → Edit. The questionnaire
([values and definitions](https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions))
has these sections: In-App Controls, Capabilities, Mature Themes, Medical or
Wellness, Sexuality or Nudity, Violence, Chance-Based Activities.

Proposed answers: **No / None to everything.** The app has no web browser
("Users can navigate to any webpage within the app": no), no user-generated
content shared between people, no messaging, no advertising, no gambling, and
ships with no content of its own. No parental controls to declare. That gives
**4+**, as other players of a person's own media are rated today (VLC,
Infuse, Swiftfin, Jellyfin Mobile: 4+ on the US App Store, checked
2026-12-10).

If App Review sees it otherwise, "Override to Higher Age Rating" is there
([Set an app age rating](https://developer.apple.com/help/app-store-connect/manage-app-information/set-an-app-age-rating)).

## 7. App Privacy

App Store Connect → the app → **App Privacy**. Answers that match
`App/PrivacyInfo.xcprivacy`, what OrfisKit sends (read from
`Packages/OrfisKit/Sources/OrfisKit/Orfis.swift` and `DeviceContext.swift`),
and the privacy policy in `site/privacy.html`. Definitions from
[App privacy details](https://developer.apple.com/app-store/app-privacy-details/).

**Data collection: Yes.** Only through Send Feedback, and only when the
person sends a report.

| Data type | Collected | Linked to the person | Tracking | Purpose |
| --- | --- | --- | --- | --- |
| Contact Info → **Email Address** | Yes, optional, only to answer | Yes | No | App Functionality |
| User Content → **Customer Support** | Yes: what the person writes | Yes | No | App Functionality |
| Diagnostics → **Other Diagnostic Data** | Yes: see below | Yes | No | App Functionality |

Everything else: **not collected**. In particular:

- **Watch history and favourites** are in the person's own iCloud (CloudKit,
  private database), which the developers cannot read. Apple: "'Collect'
  refers to transmitting data off the device in a way that allows you and/or
  your third-party partners to access it". The page does not name CloudKit's
  private database; that it is not collected is our reading, since no one
  but the person and Apple can read it.
- **Logins** are in the person's Keychain and iCloud Keychain. **Catalogs
  and posters** stay on the device. Traffic to the person's own Jellyfin
  servers never reaches the developers.
- **No tracking**, no third-party advertising, no analytics SDK.
- **Product Interaction** (what a person watches) is not collected: the log
  that goes with a bug report names no film or show (`Log.labels`, a code
  salted at each launch) and no address.

What one report holds, as sent (`OrfisSubmission`):

| Field | What |
| --- | --- |
| `message`, `type` | What the person wrote; bug or feedback. Card numbers, keys and labelled secrets are blanked first. |
| `contactEmail` | Only if typed in |
| `appVersion` | The app's version |
| `device` | Platform and system name, system version, device model, locale, time zone, memory in GB |
| `elapsedMs` | How long the form was open |
| `bufferedMs` | How long the report waited on the device, if it could not be sent at once |
| `diagnostics` | Bug reports only, unless the person leaves it out: the app's log of the last ten minutes, scrubbed of emails, IP addresses, URLs' queries, home folders and secrets. It names servers by the name they report and films by a code, never a title or an address (AGENTS.md, "Driving the app from a terminal") |
| `key`, `surface` | The product key and which form sent it; nothing about the person |

Never in a report: watch history, the list of servers, logins, posters,
catalogs, `licenseRef`, `userRef` (AGENTS.md, "Feedback (Orfis)").

**Why "linked" and not "optional disclosure".** Apple lets data go
undeclared only if every one of four criteria holds; the fourth includes
"the user's name or account name is prominently displayed in the submission
form alongside the other data elements being submitted". The form shows no
name, so the data is declared. It is linked because a report with an email
ties the rest of it to a person. Without one, a report has no account, name
or user ID (`licenseRef` and `userRef` are never set), and the privacy
policy says so: the email is the only thing that leads back to a person.
App Store Connect answers per data type, not per report, so the email
decides it for all three. Answering "not linked" would mean dropping the
reply email.

**How long reports are kept.** The privacy policy promises that a report
is deleted once it has been dealt with, and in any case within a year of
arriving, with its email; and sooner on request to `<support email>`. The
developers keep no copy of their own, so the promise rests on Orfis, a
separate service:

- [ ] The owner confirms with Orfis's operator that reports older than a
      year are deleted there (email included), or sets that up in Orfis,
      before the policy is published.
- [ ] Delete a report in Orfis once it has been dealt with.

### The sources agree

The manifest (`App/PrivacyInfo.xcprivacy`), the privacy policy
(`site/privacy.html`), `App/Model/Feedback.swift` and the answers above
name the same three types, all linked, none tracking, App Functionality
only, and the same fields. Titles were taken out of the log so that it
stays Other Diagnostic Data and nothing more. If a report ever sends more,
all four change together (AGENTS.md, "Feedback (Orfis)").

## 8. Export compliance

`project.yml` sets `ITSAppUsesNonExemptEncryption: false`, so App Store
Connect asks nothing at upload. Nothing to add for the key itself.

What changes with https. Before PR #27 every server was reached over plain
`http`, and the bundled TLS libraries never ran. Now a server at `https://`
is reached:

- by the app's own requests through `URLSession`, the system's TLS: Apple:
  "the use of encryption that's built into the operating system—for example,
  when your app makes HTTPS connections using URLSession—is exempt"
  ([Complying with encryption export regulations](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations));
- **and by mpv for the video itself**, through FFmpeg's own TLS: MPVKit
  builds FFmpeg with `--enable-gnutls` (GnuTLS 3.8.11, checked in the
  `Libavformat` binary of MPVKit 1.1.0-n9.0.2). OpenSSL 3.3.5 is linked too.

Apple's [documentation table](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption)
then reads:

| The app uses | Apple asks for |
| --- | --- |
| encryption limited to that within the Apple operating system | No documentation |
| **an industry standard algorithm, not provided within the Apple operating system** | **The French encryption declaration**, only if sold in France |
| proprietary algorithms | CCATS and the French declaration |

And the key's own page: `NO` means the app "including any third-party
libraries you link against—either uses no encryption, or only uses
encryption that's exempt"
([ITSAppUsesNonExemptEncryption](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)).

TLS in GnuTLS is standard, used only to fetch the person's own video, which
is what U.S. export rules usually treat as exempt; but by Apple's table it
is "not provided within the Apple operating system", which points at the
second row. For the owner, before the first submission:

- [ ] In App Store Connect → the app → App Information → **App Encryption
      Documentation**, answer the questionnaire by hand once, saying that
      the app uses standard encryption (TLS) in addition to Apple's, through
      a bundled library.
- [x] The French declaration: not filed. The owner decided (2026-12-13) to
      leave France out of availability instead (step 2), so no declaration
      is uploaded. The questionnaire above still has to be answered.
      Selling in France later means filing the declaration first.
- [ ] If its answer differs from `false`, (main) changes the key in
      `project.yml` to what App Store Connect says (`true`, with
      `ITSEncryptionExportComplianceCode` if it gives one).

Apple also notes that an app using exempt encryption "might alternatively be
required to submit a year-end self-classification report to the U.S.
government". That is the owner's to check.

## 9. Screenshots

Sizes from [Screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications):
"at least one screenshot and … up to 10 screenshots per device size in
.jpeg, .jpg, or .png formats", with no transparency.

| Platform | Size to upload | Taken on | Apple's rule |
| --- | --- | --- | --- |
| iPhone | **1320 × 2868** (portrait) or 2868 × 1320 | iPhone 17 Pro Max simulator | iPhone with Dynamic Island, large display (the 6.9" size). Smaller iPhone sizes are scaled down from it. |
| iPad | **2064 × 2752** (portrait) or 2752 × 2064 | iPad Pro 13-inch (M5) simulator | iPad 13-inch: "Required if app runs on iPad" |
| Mac | **2880 × 1800** (16:10) | The ad-hoc debug build | "Required for Mac apps": 1280 × 800, 1440 × 900, 2560 × 1600 or 2880 × 1800 |

Apple's page also lists an iPhone "Duo" size, required "starting in April
2027 … for any app using the iOS 27.1 SDK or later". Not needed for a
submission now; check again for updates built after April 2027.

`scripts/app-store-screenshots <folder>` takes them all from the dev
servers' films:

```sh
dev/servers up
worktrees run --slot gate -- scripts/app-store-screenshots .worktrees-attachments/agent/app-store
```

It makes its own simulators and deletes them after, cleans the status bar
(9:41, full battery and Wi-Fi), starts an ad-hoc Mac build only after
`codesign` says it is ad-hoc, and drives each screen with launch requests.
Its header lists the settings.

The screens, in the order to upload them:

1. **Home**: Continue Watching, Favourites, Recently Added.
2. **A film's page**: Big Buck Bunny, which is on both servers: shows
   that copies merge.
3. **Films**: the grid, filtered to the Blender films.
4. **The player**: Tears of Steel playing (iPhone and iPad only; see below).
5. **A genre**: Animation.
6. **Servers**: both servers online, with their response times.

**Only open-licence films may be in them.** The dev servers hold Blender's
open movies (CC BY) and test files; the Films grid is filtered to titles
with a year, which leaves the test files out, but Home's Recently Added row
still shows the "Potluck Awkward" test films. So the dev servers give
pictures for review; take the store's from the demo servers, which hold
Blender's films only: `SCREENSHOT_REMOTES='demo.potluck-player.davidpena.online:443:review:<password>;…'`
once the app's launch request takes https addresses (it reads
`host:port:name:password` today). Never take them on a server with anyone's
own library.

What the first run gave (2026-12-10, dev servers, iPhone 17 Pro Max and
iPad Pro 13-inch (M5) on iOS 27.2): every iPhone and iPad picture at the
right size, the debug button on each (step 3), the iPad player letterboxed
in portrait; on the Mac five of six (the film's page came too late for the
wait; `SCREENSHOT_WAIT=20` gives it longer), the Films row in the sidebar
black.

**The Mac pictures.** A terminal here has no Screen Recording permission, so
the script asks the app to draw its own window (`POTLUCK_SNAPSHOT`) and
centres it on a 2880 × 1800 canvas. That way a selected sidebar row comes
out solid black and a playing film is not drawn at all (AGENTS.md), so the
Mac set has no player and is for review, not for the store. For the store's
Mac pictures, either:

- run it with `SCREENSHOT_MAC=screen` from a terminal that has the Screen
  Recording permission (System Settings → Privacy & Security → Screen &
  System Audio Recording): it captures the window with `screencapture`; or
- take them in a macOS virtual machine with `prlctl capture` (AGENTS.md).
  The dev servers listen on the host's loopback only, so the VM needs the
  demo servers or the dev servers bound to an address it can reach.

The iPad pictures are portrait: `simctl` cannot turn a simulator. For
landscape, turn it by hand in Simulator (⌘→) with `SCREENSHOT_KEEP=1`, then
`xcrun simctl io <udid> screenshot`.

## 10. App Review information

App Store Connect → the version → **App Review Information**.
([Platform version information](https://developer.apple.com/help/app-store-connect/reference/platform-version-information))

- **Sign-in required**: on. "The demo account is used during the App Review
  process and must not expire."
- **User name**: `review`
- **Password**: the review account's password (docs/demo-server.md). Never
  written in the repository.
- **Contact**: name, phone with `+` and country code, email.
- **Notes** (up to 4000 bytes):

```text
Potluck Player is a video player for Jellyfin, the free media server
software people run on their own computers. It signs in to several of a
person's Jellyfin servers and shows them as one library: a film that is on
two servers is listed once, and if one server goes offline during playback
the app carries on from the other copy. It comes with no content, sells
nothing inside the app, and has no account of its own: people sign in to
servers they run or have an account on.

We run two demo servers for review. Both hold only open-licence films from
the Blender Foundation (Creative Commons Attribution: Big Buck Bunny,
Elephants Dream, Sintel, Tears of Steel).

To try it:
1. Open the app. On the first screen choose Add Server.
2. Address: https://demo.potluck-player.davidpena.online
   User name: review   Password: (in the Sign-In Information fields)
3. Add a second server the same way: https://demo2.potluck-player.davidpena.online, same user name and
   password.
4. Browse Home, Films and Genres. Big Buck Bunny and Sintel are on both
   servers: their pages list one title with two copies.
5. Play a film. Use the menus at the top of the player for chapters,
   sound, subtitles, speed and the sleep timer.
6. Mark a film as a favourite with the heart on its page; it appears in
   Favourites on Home.

The servers stay up for the whole review. Quick Connect (signing in with a
code) is not needed for review. The app does not create accounts, so it
has no account deletion; it never changes anything on a server. Watch
history and favourites sync through the reviewer's own iCloud.
```

Check every step against the submitted build (the label on "Add Server",
where the heart is) and change the notes to match before sending them. Keep
the notes in English and plain text.

## 11. Guidelines worth answering before they are asked

From the [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
(last updated 16 October 2026). The review notes above already answer most
of these; this is why.

- **2.1 App Completeness**: "include demo account info (and turn on your
  back-end service!) if your app includes a login". The demo servers must
  answer during the whole review, from Apple's network (Cupertino and
  elsewhere), over https on port 443. Watch them while the app is "In
  Review", and do not change the password then.
- **4.2 Minimum Functionality**: "features, content, and UI that elevate it
  beyond a repackaged website". The app is a native player with its own
  merged catalog, failover between servers, its own engine, offline lists,
  iCloud sync, chapters, tracks and AirPlay. It does not wrap Jellyfin's web
  pages.
- **5.2 Intellectual Property** and **5.2.3 Audio/Video Downloading**: the
  app plays what is on the person's own server; it does not download from,
  or stream from, any third-party service. The demo holds only open-licence
  films, credited in the notes and on the servers. The app does not save
  films to the device.
- **5.1.1 Data Collection and Storage**: (i) the privacy policy is linked in
  the metadata and in the app (Servers → Privacy Policy; [step 3](#3-what-the-app-itself-still-needs));
  (v) "If your app supports account creation, you must also offer account
  deletion within the app": the app creates no accounts, and the servers'
  accounts are the server owners'; (x) the email in Send Feedback is
  optional.
- **4.2.7 Remote Desktop Clients** is about remote desktops, not media
  players; it should not apply. If a reviewer raises it, the answer is that
  the app is a media client for a server the user owns or is given access
  to.

## 12. Submit

- [ ] Upload the iOS and macOS builds of the same version (docs/release.md,
      steps 4 and 5, or Xcode Cloud), from `PotluckPlayerRelease` (mpv only).
- [ ] In each platform's version page, choose the build, fill in the
      metadata and screenshots (both platforms; step 5), and App Review
      Information.
- [ ] **Add for Review** on both, then **Submit for Review** once, so both
      go together.
- [ ] Release: "Manually release this version", so the owner chooses the
      day.
- [ ] While in review: the demo servers up, the password unchanged, mail
      watched for App Review's questions (App Store Connect → the app → App
      Review).

## 13. The LGPL: a decision for the owner

Not legal advice: what the repository's own documents say, gathered for the
decision.

- **What a release contains.** mpv only (`PotluckPlayerRelease`), linked
  statically: mpv, FFmpeg 9.0.2 and their libraries, LGPL 3.0 for FFmpeg
  (built with `--enable-version3`), LGPL for GnuTLS, Nettle and GMP
  (docs/player-engines.md, `scripts/update-licences`). No VLC.
- **Done.** About & Licences names every library, its licence and full
  text, and links to the source at the version used, including MPVKit's
  build scripts (docs/release.md, "Licences"). The app's own source is
  public under MPL 2.0, with build instructions, which is what lets someone
  link it again against their own build of the libraries.
- **Open: where the source is offered from.** The links point at other
  people's repositories. docs/release.md recommends keeping copies (forks or
  archives of MPVKit and its build repositories, FFmpeg and mpv, at the tags
  used) before anyone outside the team gets a build, and pointing the links
  there. A paid public release is that point.
- **Open: LGPL 3.0 on devices that only run signed software.** An iPhone
  only runs what Apple or a developer account has signed. The usual answer
  is that anyone can build the app from the public source and install it
  with their own Apple account; VLC has been on the App Store under the LGPL
  for years. docs/player-engines.md notes that lawyers disagree on whether
  that is enough.
- **Charging $0.99** is allowed by the LGPL and the MPL; neither forbids
  selling. The question above is the same at any price.

The owner decides whether that is enough, or asks a lawyer, before step 12.

## 14. Later

- **Apple TV.** docs/release.md, "The Apple TV app" and "Adding the Apple
  TV": a TV release target without VLC (the layered icon and Top Shelf
  images are done),
  Add Platform → tvOS in the same record (so the purchase covers it), TV
  screenshots (1920 × 1080 or 3840 × 2160) and the Apple TV privacy policy
  text field.
- **Localisations.** The app and the store page are English only. Each
  language added later needs its own name, subtitle, description, keywords
  and, if the interface differs, screenshots.
- **The demo between releases.** Each update is reviewed again: the demo
  servers must be up for every submission, and a new password goes into
  App Review Information before submitting.
