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
| a | `http://127.0.0.1:8196` | Big Buck Bunny (180p MP4), Tears of Steel (720p MKV with DTS audio), and the six "Potluck Awkward" films below |
| b | `http://127.0.0.1:8296` | Big Buck Bunny (360p M4V), Elephants Dream (480p MOV), Potluck Test Pattern (MP4) |

- **Big Buck Bunny is on both**, as two different files, so merging and
  choosing a copy can be tested.
- **Tears of Steel cannot be played by Apple's player**: it is an MKV with DTS
  audio, made with ffmpeg from Blender's file.
- **Potluck Test Pattern has no TMDB or IMDb ID**. It is a generated one-minute
  clip, there to test films that cannot be matched.
- The others get their IDs from the `[tmdbid-…]` tag in their folder name, and
  Jellyfin adds the IMDb ID when it can reach its metadata sources.

### The awkward films

Server a also has six films that a playback engine finds hard, for comparing
engines (docs/player-engines.md). They are made from Tears of Steel with
ffmpeg and carry no TMDB or IMDb ID, so they never merge with another film.

| Film | What is awkward about it |
| --- | --- |
| Potluck Awkward - HEVC HDR10 4K | 2160p 10-bit HEVC in HDR10, in MKV, with E-AC-3 audio. Two and a half minutes. |
| Potluck Awkward - Image Subtitles | Two image subtitle tracks, PGS (shown by default) and VobSub. A caption appears every six seconds and shows its own time, so a glance tells whether subtitles are in step. |
| Potluck Awkward - TrueHD Audio | Dolby TrueHD audio. Three minutes. |
| Potluck Awkward - Xvid AVI | MPEG-4 ASP (Xvid) and MP3 in AVI. Three minutes. |
| Potluck Awkward - VP9 WebM | VP9 and Opus in WebM. Three minutes. |
| Potluck Awkward - Large File | The film ten times over with DTS audio: two hours, 4.6 GB. |

The PGS track is written by `dev/servers` itself, because ffmpeg cannot turn
text into image subtitles. The HDR10 film is the ordinary picture converted to
the HDR curve and colours, so it looks like the original on an HDR screen.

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
