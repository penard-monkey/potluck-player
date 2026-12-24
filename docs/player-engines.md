# Playback engines: VLC and mpv compared

Potluck Player plays files as they are, straight from the server, so it needs
an engine that plays what Apple's own player cannot: MKV, DTS and TrueHD
sound, image subtitles. Two engines are built in behind `PlayerKit`'s `Player`
protocol, and this page records how they compare. Measured on 2026-12-08.

**Recommendation: use mpv, and leave VLC out of release builds.** mpv played
every test film with sound, starts and seeks faster, and makes the app a third
of the size. Its costs are more memory and processor time on the Mac, and a
package whose own author calls it a learning project. The choice is the
owner's; see [Decisions to confirm](#decisions-to-confirm).

## The two engines

| | VLC | mpv |
| --- | --- | --- |
| Package | [`tylerjonesio/vlckit-spm`](https://github.com/tylerjonesio/vlckit-spm) 3.6.0 | [`mpvkit/MPVKit`](https://github.com/mpvkit/MPVKit) 1.1.0-n9.0.2 |
| What it is | VideoLAN's own VLCKit 3.6.0 binaries, repackaged for SwiftPM by a third party | mpv with FFmpeg 9.0, built as static libraries |
| Licence | LGPL 2.1 or later | LGPL 3.0 (the `MPVKit` product; `MPVKit-GPL` is not used) |
| Linked | A dynamic framework inside the app | Statically, into the app's own binary |
| Picture | VLC's own view | Vulkan through MoltenVK into a Metal layer |

Things to know about each:

- **VLCKit 3 has no SwiftPM package of its own.** VideoLAN publishes it for
  CocoaPods and Carthage only; the newest is 3.7.5, and the repackaging used
  here stops at 3.6.0. VLCKit 4 has SwiftPM support but is still an alpha.
- **MPVKit's README says it is "only suitable for learning `libmpv`"** and
  points to another project for real use. It has one maintainer. It does
  follow mpv and FFmpeg releases closely.
- **Swiftfin, the Jellyfin app this project learns from, has left VLCKit.** Its
  `main` branch on 2026-12-07 plays through mpv (its own wrapper, MPVUI), and
  the README of its old VLC wrapper, VLCUI, says it is no longer maintained.
- **The two clash when built into one app.** VLCKit's library exports its own
  old FFmpeg, and mpv, linked against that by accident, quits the app. The
  `mpvFirst` linker setting in `Packages/PlayerKit/Package.swift` prevents it,
  and is needed only while both are built in. Release archives have mpv
  only (docs/release.md), so they never meet this.

## What was played

Every film on the two dev servers (dev/README.md lists them), each streamed as
the file itself over http from Jellyfin 12.4 on the same Mac.

| Film | Why it is awkward |
| --- | --- |
| Big Buck Bunny, Elephants Dream, Test Pattern | Nothing: MP4 or MOV, H.264, AAC |
| Tears of Steel | MKV with DTS sound |
| HEVC HDR10 4K | MKV, 4K HEVC in HDR10, E-AC-3 sound |
| Image Subtitles | MKV with PGS and VobSub subtitles, which are pictures |
| Large File | 4.6 GB MKV, DTS sound, seeks far into the file |
| TrueHD Audio | MKV with Dolby TrueHD sound |
| VP9 WebM | WebM, VP9, Opus |
| Xvid AVI | AVI, MPEG-4 part 2, MP3 |

## Results on the Mac

A MacBook with Apple silicon, macOS 27.2, debug build, each engine in its own
launch of the app. Start is from asking for the film to its first frame; the
seeks are three jumps (far forward, back, forward again).

| Film | Start, VLC | Start, mpv | Seeks, VLC | Seeks, mpv | Processor, VLC | Processor, mpv | Memory, VLC | Memory, mpv |
| --- | ---: | ---: | --- | --- | ---: | ---: | ---: | ---: |
| Big Buck Bunny (MP4) | 539 ms | 310 ms | 447/427/459 ms | 63/67/63 ms | 2.6% | 11.3% | 226 MB | 552 MB |
| Big Buck Bunny (MOV) | 490 ms | 156 ms | 484/455/492 ms | 116/118/90 ms | 3.1% | 11.1% | 251 MB | 519 MB |
| Elephants Dream | 475 ms | 118 ms | 463/453/323 ms | 72/82/89 ms | 2.5% | 11.0% | 255 MB | 528 MB |
| Test Pattern | 495 ms | 153 ms | 448/328/487 ms | 115/234/206 ms | 2.8% | 7.9% | 308 MB | 500 MB |
| Tears of Steel (DTS) | 320 ms | 121 ms | 274/272/276 ms | 65/53/72 ms | 3.9% | 9.7% | 270 MB | 493 MB |
| HEVC HDR10 4K | 324 ms | 173 ms | 307/273/297 ms | 161/86/190 ms | 3.4% | 12.6% | 258 MB | 657 MB |
| Image Subtitles | 327 ms | 132 ms | 285/277/274 ms | 64/64/65 ms | 4.1% | 10.6% | 257 MB | 598 MB |
| Large File | 354 ms | 149 ms | 272/275/268 ms | 60/56/61 ms | 3.7% | 9.7% | 264 MB | 599 MB |
| TrueHD Audio | 298 ms | 139 ms | 332/310/303 ms | 92/78/85 ms | 2.1% | 11.8% | 264 MB | 561 MB |
| VP9 WebM | 314 ms | 127 ms | 282/281/289 ms | 97/63/77 ms | 14.7% | 8.2% | 288 MB | 580 MB |
| Xvid AVI | 493 ms | 241 ms | 1510/288/1622 ms | 54/50/53 ms | 7.2% | 7.6% | 307 MB | 530 MB |
| **Middle value** | **354 ms** | **149 ms** | **307 ms** | **72 ms** | **3.4%** | **10.6%** | | |

Processor use is a share of one core while the film plays. VLC's seek times
are only known to the nearest quarter of a second, because that is how often
VLC reports its position.

What the table does not show:

- **Everything played on both, with one exception: VLC gave no sound for
  TrueHD.** The picture played; VLC's own count of sound played stayed at
  zero, in every run on the Mac and in the simulator. mpv played it.
- **Image subtitles work on both**, PGS and VobSub, checked by eye in the
  simulator.
- **Hardware decoding.** Both used the Mac's video decoder for H.264 and
  HEVC. mpv used it for VP9 as well; VLC decoded VP9 in software, which is
  why that row costs it more. Neither has hardware help for Xvid.
- **Energy.** The processor energy macOS charged to the app was about 0.007 W
  for VLC and 0.025 W for mpv (middle values). Both are small next to a
  screen; mpv's is three to four times VLC's. This counts the processor only,
  not the graphics chip or the screen.
- **Memory.** mpv used about twice VLC's memory, after its read-ahead was
  already cut down for this app (see below).
- **HDR.** Both decoded the HDR10 film and showed it with sensible colours.
  mpv reported that it converted it for an ordinary screen. Whether either
  shows real HDR on an HDR screen was not tested: it needs a real device and
  someone looking at it.
- **Dropped frames:** none on mpv; VLC dropped 124 on the TrueHD film and
  none elsewhere.

## Results in the iPad simulator

An iPad (A16) simulator on the same Mac. Timings are comparable with the
Mac's; processor and memory figures are not those of a real iPad, because the
simulator has no hardware video decoding for most films.

| | VLC | mpv |
| --- | ---: | ---: |
| Start, middle value | 335 ms | 167 ms |
| Seek, middle value | 370 ms | 64 ms |
| Slowest seek | 1642 ms (Xvid) | 262 ms |
| Processor, middle value | 51% | 9% |
| Memory | 108–825 MB | 42–155 MB |

- In the full run, VLC did not start two films within 30 seconds (Large File
  and TrueHD Audio). Run again on their own, both started in about 0.3 s. The
  cause was not found; mpv started all eleven both times.
- VLC took 128% of a core and 825 MB for the 4K HEVC film and dropped 173
  frames; mpv took 47% and 155 MB and dropped one.
- **No real iPad or iPhone was used.** Battery use on a device is not
  measured at all.

## On the Apple TV

Tried on 2026-12-09 in an Apple TV 4K (4th generation) simulator, tvOS 27.2.
No real Apple TV was used.

- **Both packages have builds for tvOS**, for the device and the simulator:
  every framework in MPVKit 1.1.0, and VLCKit 3.6.0 in the repackaging used
  here. Neither needed another version.
- **One change was needed:** tvOS has no switch for HDR on a layer, so the
  mpv engine leaves that guard out there (`MPVSurfaceView.swift`).
- **Both engines play in one app**, with the same `mpvFirst` linker setting:
  mpv played MP4 and MKV with DTS, a film of several gigabytes with seeks
  far into it, and films from the servers on the virtual machine; VLC played
  the one film it was given. The comparison above was not repeated on the
  TV: the simulator's figures say little about an Apple TV's.
- **Not known without a device:** hardware decoding, 4K and HDR output,
  surround sound and Dolby formats through a receiver, and memory. An Apple
  TV has little memory to spare, and mpv uses the most.

## App size

Release builds for an iPad, unsigned, with `POTLUCK_ENGINES` choosing what is
built in.

| Built in | App on disk | Zipped, about what is downloaded |
| --- | ---: | ---: |
| VLC only | 107 MB | 50 MB |
| mpv only | 49 MB | 17 MB |
| Both | 140 MB | 63 MB |

## Converting as a fallback

`FallbackPlayback` asks the engine for the file as it is and, if the engine
says it cannot play it, for the server's converted version (H.264 and AAC over
HLS). A lost connection is not a reason to convert. Tried on both engines in
the simulator, with the converted version alone and with a first address that
is not a film: both ended up playing the converted version.

Two things came out of trying it:

- **VLC does not report an error for something that is not a film.** It
  opens it, finishes at once and says nothing. The VLC engine now treats a
  stream that ends without showing a frame as one it cannot play.
- On Jellyfin 12.4 the converted version has to be asked for as
  `main.m3u8` with `ApiKey=`; `master.m3u8` loses the key on its way to the
  next request.

## AirPlay: a third engine, AVPlayer

mpv and VLC cannot send video to an AirPlay device; only Apple's AVPlayer
can. So PlayerKit has a third `Player`, `AirPlayPlayer`, used **only while
sending to an AirPlay device** (most LG TVs since 2018, most Rokus,
Samsungs, an Apple TV). It is never an everyday engine: it is not a
`PlayerEngine` case, not in the engine picker and not in `EngineSetting`.
AVFoundation is part of the system, so it changes no licence and is in
releases. It is not built for the Apple TV, which is a receiver.

How it works (`AirPlay` in PlayerKit, the end of `PlaybackModel.swift`):

- **Choosing a device.** The AirPlay button in the player is the system's
  (`AVRoutePickerView`). On an iPhone or iPad the device is chosen for the
  whole system and its name is known (the audio session's route). On the Mac
  it is chosen for one player, the AVPlayer all `AirPlayPlayer`s share, and
  macOS does not say which device it is ("Playing on AirPlay").
- **Hand-over.** When a device may have been chosen, the converted stream is
  readied on an `AirPlayPlayer`, paused, while the everyday engine plays on.
  Once AVPlayer says the picture is going to the device
  (`isExternalPlaybackActive`), the everyday engine stops and the TV starts at
  the position reached. A device that does not take the picture within 10
  seconds (a speaker, "this Mac" chosen again, the menu closed) changes
  nothing. On the Mac every closing of the AirPlay menu readies a stream,
  since that is the only way to learn whether a device was chosen.
- **Hand-back.** When the device is let go of (2 seconds without it, so a
  change of stream is not mistaken for it), the everyday engine carries on
  from the position, with the file as it is.
- **Starting on a device.** A film started while a device is chosen goes
  straight to it; if it does not take the picture, the film is handed back.
- **A download** is on this device, and the TV fetches its own stream: the
  TV gets a server's copy of the same title, and the download plays again
  once it is handed back. With no server holding it online there is no
  AirPlay button.
- **Everything else is the same playback**: one `PlaybackModel`, positions
  saved, watched at the end, failover to another copy (its converted
  version), the next episode after the countdown.

What the server is asked for (`RemoteConnection.airPlayStreamURL`), stock
Jellyfin's `master.m3u8` with `ApiKey=` (on 12.4 the key is kept in the
variant playlist's address; checked with the dev servers):

| Setting | Value | Why | Alternatives |
| --- | --- | --- | --- |
| Video | H.264 only | The sender cannot ask a receiver whether it decodes HEVC, and many TVs do not over AirPlay. An H.264 file is copied, not encoded again. | `h264,hevc` in fMP4 segments, once receivers can be told apart |
| Size | at most 1080p | Every receiver plays it; encoding 4K H.264 is more than most servers keep up with (a 4K HEVC film came back 3840×1602 before the cap). | 4K |
| Bitrate | 20 Mb/s in all | 1080p from most files is copied as it is; ordinary wifi to a TV keeps up. | 8 Mb/s (2.4 GHz wifi), 40 Mb/s |
| Sound | AAC, up to 5.1, 384 kb/s | Receivers mix 5.1 down themselves; AAC is what every AirPlay receiver takes. | stereo only |
| Segments | MPEG-TS | What H.264 HLS has always used; every receiver takes it. | fMP4 |

Limits:

- **The TV fetches the stream from the server itself.** A server reached
  only over Tailscale, or at `127.0.0.1` (the dev servers), cannot be
  played on a TV; the player warns when the address is not on the local
  network. The stream address, with its token, goes to the TV.
- **Subtitles** only when the converted stream carries them, which
  Jellyfin's does not unless one is asked for (`SubtitleMethod=Hls` with a
  `SubtitleStreamIndex`). The catalog does not keep a file's subtitle
  streams, so none is asked for yet.
- HDR files arrive as SDR H.264; colours are right only if the server's
  tone mapping is on.
- On an iPhone and iPad the app now sets its audio session to long-form
  video playback when a film starts (needed for AirPlay to offer TVs); mpv
  set none, so sound now also plays with the silent switch on.

Tried, with no AirPlay TV on the network (the only receivers seen were
Macs, and no one's device was cast to): `POTLUCK_AIRPLAY` pretends a device
is chosen, so the hand-over runs with the picture kept here. On the Mac and
the iPad simulator: the hand-over at the position reached and back, a film
started straight on the device, a 4K HEVC film converted by the server, and
a server stopped while sending (carried on from the other server's converted
version). The player test screen plays any dev-server film on AVPlayer
(`POTLUCK_PLAY_VERSION=airplay`). Not tried: a real TV, the Mac's route
picker choosing a device, an AirPlay speaker, a list going on to its next
entry on a real TV (with the pretend one it does, in front and in the
background).

## Problems found in mpv, and fixed here

- **A crash when the Mac's sound devices change** (headphones connecting)
  while a player exists, inside mpv's CoreAudio output. The engine now uses
  mpv's AVFoundation output instead, and twelve device changes in a row did
  no harm.
- **A freeze**, when mpv's video thread waited for the main thread while the
  main thread waited for mpv. MPVKit's own demo has the same flaw. The engine
  no longer lets either wait for the other.
- **Memory.** mpv reads far ahead by default (150 MB ahead, 50 MB behind).
  The engine limits it to 64 MB and 16 MB.

## Licences: personal installs and TestFlight

This is a reading of the licences, not legal advice.

- **Installing your own build on your own devices is not distribution**, so
  neither licence asks for anything.
- **TestFlight and the App Store are distribution.** Both licences then ask
  for the same things in practice: say in the app that it uses the library
  and under which licence, include the licence text, and offer the library's
  source, including the build scripts.
- **The LGPL also wants the user to be able to swap in their own build of the
  library.** For VLC, a separate framework, that is straightforward in
  principle. For mpv, linked statically, it means giving out what is needed
  to link the app again; this app's source is public under MPL 2.0, which
  does that.
- **LGPL 3.0 (mpv) adds a rule about devices that refuse modified
  software.** An iPad only runs what Apple or a developer account has signed.
  Anyone can build this app from its public source and install it with their
  own Apple account, which is the usual answer, and VLC itself has been on
  the App Store under the LGPL for years. It remains a point that lawyers
  disagree on, and it applies less clearly to LGPL 2.1 (VLC).
- **The app lists these licences** in About & Licences, with each library's
  licence text and where its source is. docs/release.md says what is still
  to decide before a build goes to other people.

## Recommendation

Use mpv as the engine and build release versions with mpv only. The
`PotluckPlayer` scheme's archive does that by itself (docs/release.md).

- It played everything, including the one film VLC played silently.
- It starts in under half the time and seeks about four times faster, which
  is what a person notices most.
- The app is a third of the size.
- It is where Swiftfin has gone, so there is a larger project meeting the
  same problems first.

What speaks against it: about twice the memory and three times the processor
energy on the Mac, two real faults found in one day of use, and a package that
does not promise to be maintained. The `Player` protocol keeps the second
point cheap to act on: if MPVKit stops, another build of mpv or VLC can
replace it without touching the rest of the app.

Keeping VLC only for files mpv cannot play is not worth its 46 MB: no such
file turned up. Keeping it in debug builds, as now, costs nothing in releases
and keeps the comparison repeatable.

## Decisions to confirm

Choices made without asking, each easy to change:

1. **mpv as the recommended engine**, VLC left out of release builds. Nothing
   in the build enforces this yet: both are still built in everywhere.
2. **VLC through a third party's repackaging at 3.6.0**, because VLCKit 3 has
   no SwiftPM package of its own. If VLC stays, decide whether to trust that
   repackaging or host our own copy of VideoLAN's binaries.
3. **mpv's sound goes through AVFoundation**, to avoid the crash above.
4. **mpv's read-ahead is limited to 64 MB**, to save memory.
5. **A stream that ends on VLC without showing anything counts as
   unplayable**, so that the converted version is tried.
6. **Six films were added to dev server a** (5.3 GB, mostly the Large File),
   generated by `dev/servers` like the others and never committed.

Still needing a person: a run on a real iPad or iPhone (battery, heat, real
HDR), which needs a device registered on the team.

## Repeating the comparison

```sh
dev/servers up
# build the debug app for the Mac (ad-hoc signed) or the simulator: AGENTS.md
worktrees run --slot gate -- scripts/compare-engines mac  results/
xcrun simctl boot 'iPad (A16)'
worktrees run --slot gate -- scripts/compare-engines ipad results/
```

`POTLUCK_BENCH_FILMS="Large,TrueHD"` limits a run to films whose names contain
one of those words. The script keeps the Mac awake while it runs, launches the
app once for each engine, and saves what it measured as JSON.

How each figure is taken:

- **Start:** from `play` to the first position the engine reports.
- **Seek:** from `seek` to the first position reported near the target. mpv
  says exactly when it has landed; VLC is read every quarter of a second.
- **Processor:** the app's processor time over ten seconds of playing, as a
  share of one core.
- **Energy:** the processor energy macOS records for the app over the same
  ten seconds. Mac only.
- **Memory:** the app's memory footprint at the end of those ten seconds.

The app-size figures come from `xcodebuild -configuration Release
-destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO`, once for each
value of `POTLUCK_ENGINES`.
