# Dev servers

Two stock Jellyfin servers in Docker, each with a different set of free films,
for building and testing against. Needs Docker (running), ffmpeg, curl, unzip
and Python 3.

```sh
dev/servers up                 # download films if needed, start and set up both servers
dev/servers status             # which servers answer, and their films
dev/servers offline a          # stop server a: connections are refused
dev/servers offline a --hang   # freeze server a: connections hang, like a sleeping MacBook
dev/servers online a           # bring it back, from either kind of offline
dev/servers down               # stop both, keeping accounts and libraries
dev/servers reset              # remove accounts and libraries, keeping the films
```

The first `up` downloads about 660 MB, makes about 5 GB of films from it and
takes five to ten minutes, most of it encoding the 4K film. Later runs
start in seconds.

To see both servers as the app sees them, as one merged catalog with each
film's availability, run this while taking a server offline and bringing it
back:

```sh
swift run --package-path Packages/PotluckCore potluck-catalog --watch
```

## The servers

| Server | Address | Films |
| --- | --- | --- |
| a | `http://127.0.0.1:8196` | Big Buck Bunny (180p MP4), Tears of Steel (720p MKV with DTS audio), the twelve "Potluck Awkward" films and the five "Potluck Shape" films below |
| b | `http://127.0.0.1:8296` | Big Buck Bunny (360p M4V), Elephants Dream (480p MOV), Potluck Test Pattern (MP4) |

- **Big Buck Bunny is on both**, as two different files, so merging and
  choosing a copy can be tested.
- **Subtitle files beside the video**: Big Buck Bunny on both servers and
  Tears of Steel on server a each have a Spanish SubRip file
  (`<film>.es.srt`) and a French ASS file (`<film>.fr.ass`, yellow, at the
  top of the picture, so it shows that the styling survived) next to them,
  which Jellyfin lists as external subtitle streams. Every caption names
  its language, its format, its server and its time ("Español, archivo
  SRT, servidor a 1:12"), for the first ten minutes. `up` writes any that
  are missing and has the servers scan until they list them.
- **A collection on server a**: "Blender Open Movies", a BoxSet of Big
  Buck Bunny and Tears of Steel in that order, which `up` makes when it is
  missing. A film started from its page plays on to the next with Next,
  Previous and the countdown.
- **Tears of Steel cannot be played by Apple's player**: it is an MKV with DTS
  audio, made with ffmpeg from Blender's file.
- **Potluck Test Pattern has no TMDB or IMDb ID**. It is a generated one-minute
  clip, there to test films that cannot be matched.
- The others get their IDs from the `[tmdbid-…]` tag in their folder name, and
  Jellyfin adds the IMDb ID when it can reach its metadata sources.

### The awkward films

Server a also has twelve films that a playback engine finds hard, for comparing
engines (docs/player-engines.md). They are made from Tears of Steel with
ffmpeg and carry no TMDB or IMDb ID, so they never merge with another film.

| Film | What is awkward about it |
| --- | --- |
| Potluck Awkward - HEVC HDR10 4K | 2160p 10-bit HEVC in HDR10, in MKV, with E-AC-3 audio. Two and a half minutes. |
| Potluck Awkward - Dolby Vision 5 | 2560-wide 10-bit HEVC in Dolby Vision profile 5 (IPT-PQ-c2, no HDR10 base), in MKV. One minute. Without its Dolby Vision metadata the picture is purple and green. |
| Potluck Awkward - Dolby Vision 8.1 | The same minute in Dolby Vision profile 8.1: HDR10 with Dolby Vision metadata. |
| Potluck Awkward - Image Subtitles | Two image subtitle tracks, PGS (shown by default) and VobSub. A caption appears every six seconds and shows its own time, so a glance tells whether subtitles are in step. |
| Potluck Awkward - TrueHD Audio | Dolby TrueHD audio. Three minutes. |
| Potluck Awkward - Xvid AVI | MPEG-4 ASP (Xvid) and MP3 in AVI. Three minutes. |
| Potluck Awkward - VP9 WebM | VP9 and Opus in WebM. Three minutes. |
| Potluck Awkward - Large File | The film ten times over with DTS audio: two hours, 4.6 GB. |
| Potluck Awkward - Subtitle Scripts | Subtitle files beside the video in Chinese (Simplified and Traditional), Japanese (ASS), Korean (WebVTT), Arabic and Hebrew (right to left), Russian, Greek (SSA), Thai, Hindi and emoji (a file with no language, titled "Emoji"), all UTF-8. Three minutes in MP4. |
| Potluck Awkward - Subtitle Encodings | Subtitle files in older encodings: French in Windows-1252, German in UTF-8 with a BOM, Spanish in UTF-16, Russian in Windows-1251 and in KOI8-R (titled "KOI8-R"), Ukrainian in KOI8-U, Chinese in Big5 and GBK, Japanese in Shift_JIS. Jellyfin hands every one over as UTF-8 except KOI8-U, which it reads as KOI8-R (і, ї, є and ґ come out wrong). Three minutes in MP4. |
| Potluck Awkward - Subtitle Names | The ways a file's name gives its language: `.pt-BR`, `.pt-PT`, `.por`, `.zh`, `.spa`, `.fre`, `.en`, `.en.forced`, `.en.sdh`, `.en.cc`, `.en.hi` (the last three for the hard of hearing), `.it.default`, and a file with no language at all. Three minutes in MP4. |
| Potluck Awkward - Languages and Chapters | Sound in English (default), Spanish ("Doblaje", with a low hum) and French (sounding like a telephone); text subtitles in English, English forced (a caption every 30 seconds), Spanish and French SDH; six named chapters of 30 seconds. Every caption names its track and its time. Three minutes. |

### The shape films

Server a also has five one-minute test patterns, bright to their edges so that
the picture can be measured on the screen, for checking that a film keeps its
shape at every quality. At 8 Mbps they are heavier than most qualities.

| Film | Stored as | Shown at |
| --- | --- | --- |
| Potluck Shape - Wide | 1920 × 804 | 2.39:1 |
| Potluck Shape - Anamorphic Wide | 1920 × 1080, pixels 121:90 | 2.39:1 |
| Potluck Shape - Container Wide | the same, but only the MKV says so, not the H.264 in it | 2.39:1 |
| Potluck Shape - Anamorphic DVD | 720 × 480, pixels 32:27 | 16:9 |
| Potluck Shape - Four by Three | 1440 × 1080 | 4:3 |

These servers convert with x264, which writes the pixels' shape into the
H.264. A server on a Mac (VideoToolbox) does not, which is what squashed
such films: `PictureShapeTests` in PlayerKit has a stream made that way.

Every caption of the subtitle films names its language, its script, encoding
or file name, and its time; those in older encodings add a sentence of real
text, since Jellyfin guesses an encoding from the text and one short line
said over and over is too little to guess from.

The PGS track is written by `dev/servers` itself, because ffmpeg cannot turn
text into image subtitles. The HDR10 film is the ordinary picture converted to
the HDR curve and colours, so it looks like the original on an HDR screen. The
Dolby Vision films need `dovi_tool` and `mkvmerge` (`brew install dovi_tool
mkvtoolnix`), only to make them; `dev/servers` says so if one is missing.
Their picture is made with ffmpeg as Jellyfin and libplacebo read it back,
so a player or a server that reads Dolby Vision shows the original colours
(`dev/servers`, `DOVI_GENERATOR`).

The films are Blender's open movies (CC BY), downloaded from
`download.blender.org`.

## Test accounts

`up` creates the same two accounts on each server:

| Account | Password | Role |
| --- | --- | --- |
| `admin` | `potluck-dev` | administrator |
| `viewer` | `potluck-dev` | ordinary user, sees every film |

These exist only on the dev servers on this machine. To add more, sign in as
`admin` at the server's address in a browser, open Dashboard → Users, and add
a user; untick a library there to test an account that sees fewer films. To
test the "needs sign-in" state, delete an account or change its password while
the app is signed in with it. `dev/servers reset` followed by `up` puts
everything back.

Quick Connect is on on both servers (Jellyfin's default; `curl
http://127.0.0.1:8196/QuickConnect/Enabled` says `true`). To approve a code
the app shows, sign in to the server in a browser as `viewer`, open the user
settings, choose Quick Connect and type it; or let a debug build approve its
own with `POTLUCK_QUICK_CONNECT_APPROVE` (AGENTS.md, "Quick Connect").

## Where things are kept

Films and server state are kept outside the repository, in
`~/.local/share/potluck-player-dev`, so every checkout and worktree on the
machine shares one download and one pair of servers. Because they are shared,
taking a server offline affects everyone using them at that moment.

Settings, all optional environment variables:

| Variable | Default | Meaning |
| --- | --- | --- |
| `POTLUCK_DEV_HOME` | `~/.local/share/potluck-player-dev` | where films and server state go |
| `POTLUCK_DEV_BIND` | `127.0.0.1` | address the ports listen on; `0.0.0.0` lets a real iPad on the network reach them |
| `POTLUCK_DEV_PORT_A`, `POTLUCK_DEV_PORT_B` | `8196`, `8296` | the two ports (8096, Jellyfin's usual port, is left free for a real server) |
| `POTLUCK_DEV_JELLYFIN_TAG` | `12.4` | Jellyfin Docker image version |
| `POTLUCK_DEV_ADMIN`, `POTLUCK_DEV_VIEWER`, `POTLUCK_DEV_PASSWORD` | `admin`, `viewer`, `potluck-dev` | the test accounts |

With `POTLUCK_DEV_BIND=0.0.0.0` anyone on the network can sign in with the
password above, so set `POTLUCK_DEV_PASSWORD` too.

# Servers on a virtual machine

`dev/vm-servers` runs three more stock Jellyfin servers, `c`, `d` and `e`, in
Docker on a Linux virtual machine, and shares one existing library out between
them. It is closer to real use than the servers on localhost: a real network
address, a library of real size, shows as well as films, and a whole machine
that can go to sleep like a friend's MacBook. `dev/servers` is not affected
and both can run at once.

Everything is done from the Mac over ssh. It needs ssh, curl and Python 3.11
or later on the Mac, and a Debian machine you can ssh into with sudo; the
first `up` installs Docker there from Debian's packages. `sleep-vm` and
`wake-vm` need the machine to be a Parallels one.

```sh
dev/vm-servers up                 # start c, d and e, set them up, wait for the library scan
dev/vm-servers status             # which servers answer, and their films and episodes
dev/vm-servers offline c          # stop server c: connections are refused
dev/vm-servers offline c --hang   # freeze server c: connections hang
dev/vm-servers online c           # bring it back, from either kind of offline
dev/vm-servers sleep-vm           # suspend the whole machine: all three go away at once
dev/vm-servers wake-vm            # resume it and wait for the servers
dev/vm-servers down               # stop all three, keeping accounts and libraries
dev/vm-servers reset              # remove accounts and libraries; the films are not touched
```

The servers listen on the machine's ports 8196, 8296 and 8396, with the same
`admin` and `viewer` accounts as above. They are open to whatever network the
machine is on, so keep it on a private one (Parallels' shared network is), or
set `POTLUCK_DEV_PASSWORD`.

## Your setup

What is specific to one setup lives in `dev/vm-servers.local.toml`, which git
ignores: the ssh host, the machine's name, where the library is, and which
server gets what. **Never commit it, and never put its host names, addresses,
folders or titles anywhere else in the repository.** Start from the example,
which shares out the Blender films from `dev/servers`:

```sh
cp dev/vm-servers.example.toml dev/vm-servers.local.toml
```

- Films are shared out by folder, and shows by season; a season can also be
  split by episode (`d = "1-4"`), for shows with a single season.
- The library is mounted read only, folder by folder and file by file, and
  never copied. Each server's own state is in a Docker volume on the machine.
- Films and shows get their TMDB and IMDb IDs from Jellyfin's metadata
  sources, so the machine needs internet. `up` waits for the scan and names
  anything left with no ID.
- After changing the split, run `up` again.

Settings, all optional environment variables: `POTLUCK_VM_CONFIG` (another
config file), `POTLUCK_VM_SSH`, `POTLUCK_VM_NAME` and `POTLUCK_VM_ADDRESS`
(in place of `ssh`, `vm` and `address` in the file), `POTLUCK_VM_PORT_C`,
`_D` and `_E`, `POTLUCK_VM_TUNNEL_OFFSET` (300), `POTLUCK_VM_SCAN_MINUTES` (how long `up` waits for a scan, 60
by default), and the account and Jellyfin version variables of `dev/servers`.

## The merged catalog

`dev/vm-servers remotes` prints the servers as arguments for
`potluck-catalog`, and `--all` adds servers a and b:

```sh
export POTLUCK_PASSWORD=potluck-dev
swift run --package-path Packages/PotluckCore potluck-catalog $(dev/vm-servers remotes)
swift run --package-path Packages/PotluckCore potluck-catalog --watch $(dev/vm-servers remotes --all)
```

## Three ways to be offline

| Command | What a client sees |
| --- | --- |
| `offline c` | connection refused, at once |
| `offline c --hang` | the connection opens and nothing answers |
| `sleep-vm` | nothing at the address at all: connections time out, for all three servers |

## Local network permission

macOS decides app by app who may talk to other machines on the local network
(System Settings → Privacy & Security → Local Network), and a virtual machine
counts as one. A program that is refused gets "No route to host" while `curl`
and `ssh` work ("The Internet connection appears to be offline" from
`potluck-catalog`). The script itself makes its requests with the system's
`curl`, which is never refused.

When `potluck-catalog` or another program is refused, either allow the
terminal it runs in there, or go round it with a tunnel, which gives each
server a port on localhost over ssh:

```sh
dev/vm-servers tunnel             # c, d and e on 127.0.0.1:8496, :8596 and :8696
swift run --package-path Packages/PotluckCore potluck-catalog $(dev/vm-servers remotes --all --tunnel)
dev/vm-servers tunnel --stop
```

The core's tests of shows run against these servers through the tunnel, when
asked for. They only read, and they name no show:

```sh
dev/vm-servers tunnel
POTLUCK_VM_SERVERS=1 swift test --package-path Packages/PotluckCore --filter VMServerTests
dev/vm-servers tunnel --stop
```

Through the tunnel every kind of offline looks alike (the connection opens,
then closes or hangs), so test how offline looks against the machine's own
address. The app asks for the permission itself the first time it connects.
