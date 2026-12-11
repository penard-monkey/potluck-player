# The demo servers, for App Review

App Review needs a Jellyfin server it can sign in to (guideline 2.1: "include
demo account info (and turn on your back-end service!)"). This is how to run
one, in fact two, on the owner's own domain, and how to put the information
site next to them. docs/app-store.md says where each address goes.

Written on 2026-12-10. Nothing here has been deployed. The files are in
`dev/demo/`:

| File | What |
| --- | --- |
| `docker-compose.yml` | Two stock Jellyfin servers and Caddy in front of them |
| `Caddyfile` | TLS, rate limits, crawler rules, the dashboard kept off the internet |
| `Dockerfile` | Caddy with the rate-limit module |
| `.env.example` | The names and folders to fill in, on the host only |
| `demo-server` | Downloads the films; sets up each server and the review account; checks it |

**Names**: the two servers are `demo.potluck-player.davidpena.online`
(server a) and `demo2.potluck-player.davidpena.online` (server b), and the
information site is `potluck-player.davidpena.online`. The names may be in
the repository; no password, host address or account of the host may.

## What it holds

**Open-licence films only**, so App Review, and anyone who reads the review
notes, sees nothing the owner has no right to show. Blender Studio's open
movies, downloaded from `download.blender.org` by `demo-server media`:

| Film | On | Licence | Credit to keep |
| --- | --- | --- | --- |
| Big Buck Bunny (2008) | both: 720p on `demo.potluck-player.davidpena.online`, 360p on `demo2.potluck-player.davidpena.online` | CC BY 3.0 ([peach.blender.org/about](https://peach.blender.org/about/)) | "(c) copyright 2008, Blender Foundation / www.bigbuckbunny.org", and the whole credits roll |
| Sintel (2010) | both: 720p and 1080p | CC BY 3.0 ([durian.blender.org/about](https://durian.blender.org/about/)) | the credit scroll |
| Tears of Steel (2012) | `demo.potluck-player.davidpena.online` | CC BY 3.0 ([mango.blender.org/about](https://mango.blender.org/about/)); its music CC BY-ND 3.0, "(C) Joram Letwory - www.tearsofsteel.org" | the credit scroll |
| Elephants Dream (2006) | `demo2.potluck-player.davidpena.online` | CC BY 2.5 ([orange.blender.org](https://orange.blender.org/blog/creative-commons-license-2/)); its separate soundtrack files are BY-NC-ND, the film is not | "(c) copyright 2006, Blender Foundation / Netherlands Media Art Institute / www.elephantsdream.org" |

- The files are served unchanged, credits included, which is what each
  licence asks. The review notes name the films and their licence.
- **Two servers, so merging shows.** Big Buck Bunny and Sintel are on both,
  as different files: the app lists each once, with two copies. The folder
  names carry TMDB IDs (`[tmdbid-10378]`), as in `dev/servers`, so both
  servers identify the films the same way.
- **About 2.4 GB** in all. The later Blender films (Spring, Coffee Run,
  Sprite Fright, Wing It!: CC BY 4.0) are on studio.blender.org; add them by
  hand if more titles are wanted. **Agent 327 is CC BY-ND**: leave it out.
- **A show, if wanted.** *Caminandes* (three llama shorts, Creative Commons
  Attribution) is a series on TheTVDB (276116), but its TMDB entry could not
  be found, and stock Jellyfin identifies shows through TMDB; TheTVDB needs
  Jellyfin's TVDB plugin. TheTVDB also lists all of Blender's films as one
  series, "Blender Shorts" (363696). Either is optional: films alone show
  everything App Review needs. `SHOW` in `demo-server` is left empty for
  it. *Pioneer One* is on TMDB as a show but is CC BY-NC-SA (non-commercial),
  so it does not belong next to a paid app.

## The review account

`demo-server setup` creates it (named `review`) on each server, with the
same password, and sets its policy. The field names are Jellyfin's
`UserPolicy` (checked against Jellyfin 12.4, which `dev/servers` also runs):

| Setting | Value | Why |
| --- | --- | --- |
| `IsAdministrator` | false | Watch, nothing else |
| `IsHidden` | true | Not listed on the server's sign-in page |
| `EnableContentDeletion`, `EnableContentDeletionFromFolders` | false, none | Cannot delete |
| `EnableContentDownloading`, `EnableSyncTranscoding`, `EnableMediaConversion` | false | Cannot download or convert for keeping |
| `EnablePublicSharing` | false | Cannot make share links |
| `EnableLiveTvAccess`, `EnableLiveTvManagement` | false | No Live TV |
| `EnableCollectionManagement`, `EnableSubtitleManagement`, `EnableLyricManagement` | false | Cannot change the library |
| `EnableRemoteControlOfOtherUsers`, `EnableSharedDeviceControl`, `SyncPlayAccess` | false, false, None | Cannot reach other sessions |
| `EnableUserPreferenceAccess` | false | Cannot change its own settings |
| `EnableVideoPlaybackTranscoding`, `EnableAudioPlaybackTranscoding`, `EnablePlaybackRemuxing` | true | The app plays the file first and the server's converted version if that fails |
| `RemoteClientBitrateLimit` | 20 Mbit/s | One reviewer cannot take the whole uplink (`DEMO_BITRATE_LIMIT`) |
| `MaxActiveSessions` | 3 | iPhone, iPad and Mac at once, no more (`DEMO_MAX_SESSIONS`) |
| `LoginAttemptsBeforeLockout` | 10 | Jellyfin's own default is -1, never; see [Abuse](#abuse) (`DEMO_LOCKOUT_AFTER`) |

**Check after setting up** that the app still plays with downloading off.
The app streams with `/Videos/{id}/stream?static=true`, which should not
count as a download; if a film does not start, turn
`EnableContentDownloading` back on for the account and note it here.

And on each server (`/System/Configuration`):

- **Quick Connect on** (`QuickConnectAvailable`, Jellyfin's default). The
  review notes say App Review does not need it; it is there so the feature
  can be tried.
- `RemoteClientBitrateLimit` the same 20 Mbit/s for every client from
  outside.
- Conversion: `EnableThrottling` (convert only a little ahead of the
  player), `EnableSegmentDeletion`, and two encoding threads
  (`DEMO_ENCODING_THREADS`). Jellyfin has no setting for how many
  conversions run at once; `MaxActiveSessions` and the container's CPU
  limit (two cores each, in `docker-compose.yml`) bound it.
- `KnownProxies`: Caddy's fixed address on the Compose network, so Jellyfin
  sees the reviewer's address (for the lockout and its log) and not Caddy's.
  Jellyfin ignores `X-Forwarded-For` from anyone not listed
  ([Jellyfin: reverse proxy](https://jellyfin.org/docs/general/post-install/networking/reverse-proxy/)).
- The administrator account is the one from the setup wizard. Its password
  is strong and different from the review account's, and the dashboard is
  not reachable from the internet (Caddy answers `/web` with 404).

**Passwords.** 16 characters or more (`demo-server` refuses shorter), made
by a password manager, kept there. The review password goes into App Store
Connect's Sign-In Information, never into the repository or the review
notes' text.

## In front of it: TLS, and where Cloudflare fits

The app reaches a server on the internet over `https` only (AGENTS.md,
"Plain http"). The TLS in front should offer **hybrid post-quantum key
exchange, X25519MLKEM768**: from iOS 26 and macOS 26, "TLS-protected
connections will automatically advertise support for hybrid, quantum-secure
key exchange in TLS 1.3"
([Apple: Prepare your network for quantum-secure encryption in TLS](https://support.apple.com/en-us/122756);
[WWDC25: Get ahead with quantum-secure cryptography](https://developer.apple.com/videos/play/wwdc2025/314/)),
for `URLSession` and Network.framework, with nothing for the app to do.

### Three ways to do it

**(a) Everything behind Cloudflare's proxy (orange cloud).**

- Post-quantum at the edge, on every plan: "all websites and APIs served
  through Cloudflare over TLS 1.3 support post-quantum hybrid key agreement"
  ([Cloudflare: post-quantum](https://developers.cloudflare.com/ssl/post-quantum-cryptography/)).
- Bot and AI-crawler blocking on the Free plan too
  ([AI crawler policies](https://developers.cloudflare.com/bots/additional-configurations/block-ai-bots/),
  [Free plan](https://developers.cloudflare.com/bots/plans/free/)).
- **But not for video.** Cloudflare's
  [Service-Specific Terms](https://www.cloudflare.com/service-specific-terms-application-services/),
  "Content Delivery Network (Free, Pro, or Business)": "Unless you are an
  Enterprise customer, Cloudflare offers specific Paid Services (e.g., the
  Developer Platform, Images, and Stream) that you must use in order to
  serve video and other large files via the CDN. Cloudflare reserves the
  right to disable or limit your access to or use of the CDN … if you use or
  are suspected of using the CDN without such Paid Services to serve video".
  [Delivering videos with Cloudflare](https://developers.cloudflare.com/fundamentals/reference/policies-compliances/delivering-videos-with-cloudflare/)
  says the same applies to a Cloudflare Tunnel's public hostname, and
  suggests a "grey-clouded sub-domain". A Jellyfin server streaming films
  through the proxy is exactly that, and could be limited in the middle of
  a review.

**(b) DNS-only names pointing at a host running Caddy.**

- Caddy 2.10 and later offer X25519MLKEM768 by default
  ([Caddy v2.10.0](https://github.com/caddyserver/caddy/releases/tag/v2.10.0):
  "Caddy now supports the standardized `x25519mlkem768` cryptographic group
  by default"; Go 1.24 made it the default in `crypto/tls`,
  [Go 1.24 notes](https://go.dev/doc/go1.24)). Its default list is
  X25519MLKEM768, X25519, P-256, and Caddy's docs advise not to change it
  ([tls directive](https://caddyserver.com/docs/caddyfile/directives/tls)).
- Certificates from Let's Encrypt, renewed by Caddy itself.
- No crawler blocking or rate limits for free: `dev/demo/Caddyfile` adds
  them (below). Rate limiting is not built into Caddy; it is the
  [`caddy-ratelimit`](https://github.com/mholt/caddy-ratelimit) module, which
  `dev/demo/Dockerfile` builds in with `xcaddy`.
- The host's address is public. Keep only ports 80 and 443 open.

**(c) Recommended: split them.**

| Name | Where | Cloudflare |
| --- | --- | --- |
| `potluck-player.davidpena.online` | Cloudflare Pages, or any static host behind the proxy | Proxied (orange). Post-quantum, AI crawler policies on, managed robots.txt |
| `demo.potluck-player.davidpena.online`, `demo2.potluck-player.davidpena.online` | The host running `dev/demo` | **DNS only (grey)**: Caddy terminates TLS, post-quantum by default |

The site is a few kilobytes of HTML, which the CDN terms allow, and gets
Cloudflare's crawler controls. The video never goes through Cloudflare. If
the domain's DNS is at Cloudflare, both kinds of record live in the same
zone.

### What mpv does on its own

The app's catalog, posters and sign-in go through `URLSession`, so they
get post-quantum TLS from the system. **The video does not**: mpv opens the
stream itself, through FFmpeg, which MPVKit builds with GnuTLS
(`--enable-gnutls`, GnuTLS 3.8.11 in MPVKit 1.1.0-n9.0.2; checked in the
`Libavformat` binary). GnuTLS supports X25519MLKEM768 only when built with
leancrypto, and does not offer it in its default priority even then
([GnuTLS NEWS](https://gitlab.com/gnutls/gnutls/-/raw/master/NEWS)); the
binary in MPVKit carries no such group. So the film itself is fetched with
classic X25519 key exchange, which Caddy also accepts. Nothing to change on
the server; worth knowing before saying "post-quantum" about the app as a
whole. (OpenSSL 3.5 would offer it by default; MPVKit links OpenSSL 3.3.5,
and not for FFmpeg's TLS.) AirPlay's stream is fetched by the TV, not the
app.

## Setting it up

On a small Linux host with Docker, a public IPv4 address (and IPv6 if
there is one), ports 80 and 443 open, and enough upload for two or three
720p streams at once (about 15 Mbit/s).

1. **DNS.** Two A (and AAAA) records, `demo.potluck-player.davidpena.online` and `demo2.potluck-player.davidpena.online`, to the host,
   **DNS only** if the zone is at Cloudflare.
2. **Files.** Copy `dev/demo/` to the host. `cp .env.example .env` and fill
   in the two names, an email for Let's Encrypt, the folder for films and
   state (`DEMO_HOME`). `.env` stays on the host.
3. **Films.** `dev/demo/demo-server media "$DEMO_HOME/media"` downloads them
   into `media/a` and `media/b`, which Compose mounts read-only.
4. **Start.** `docker compose up -d --build`. Caddy fetches both
   certificates within a minute; `docker compose logs caddy` shows it.
5. **Set up.** On the host:
   `dev/demo/demo-server setup http://127.0.0.1:8601 http://127.0.0.1:8602`.
   It asks for the administrator's password (for the setup wizard the first
   time) and the review account's. Run it again at any time: it changes
   nothing that is already right, and sets the review password anew.
6. **Check.** `dev/demo/demo-server check https://demo.potluck-player.davidpena.online https://demo2.potluck-player.davidpena.online`
   signs in as `review` from outside, lists the titles and shows the
   policy; it must say the configuration is refused. Then sign in from the
   app on a phone **on mobile data** at both addresses, play a film from
   each, and add a film to Favourites.
7. **TLS.** `curl -sI https://demo.potluck-player.davidpena.online/System/Info/Public` answers 200. To
   see the post-quantum group, `openssl s_client -groups X25519MLKEM768
   -connect demo.potluck-player.davidpena.online:443` with OpenSSL 3.5 or later prints
   `Negotiated TLS1.3 group: X25519MLKEM768`.

The dashboard, for the administrator only:
`ssh -L 8601:127.0.0.1:8601 -L 8602:127.0.0.1:8602 <host>`, then
`http://127.0.0.1:8601/web` in a browser.

## Abuse

The review notes give out a login to a server on the internet. Treat the
review account as public.

- **Small.** Only the open films; nothing private on the host; no other
  service behind the same Caddy.
- **Rate-limited** (`Caddyfile`): 600 requests a minute per address, ten
  sign-in attempts a minute per address. After ten wrong passwords in a row
  Jellyfin disables the account (`LoginAttemptsBeforeLockout`); `demo-server
  setup` enables it again. A lockout during review would fail it: watch the
  account while the app is "In Review". Jellyfin has no lockout by address;
  the rate limit stands in for it.
- **Bandwidth-capped**: 20 Mbit/s per stream, three sessions, two CPU cores
  per server. Also set a monthly traffic cap or alert at the hosting
  provider, which Caddy cannot do.
- **Crawlers**: Caddy answers `/robots.txt` with "Disallow: /" for all,
  refuses known AI crawlers by user agent, and sends `X-Robots-Tag`.
- **Between reviews.** Change the review password if it may have spread
  (`demo-server setup` again), and put the new one in App Store Connect
  before the next submission. Never during a review. The servers can also
  be stopped between reviews (`docker compose stop`) and started a day
  before submitting.
- **Logs**: Caddy's access log is in its data volume
  (`/data/access.log`, rolled at 50 MB). Jellyfin's activity log shows
  sign-ins.

## The information site

`site/` is plain HTML and CSS: `index.html`, `support.html`,
`privacy.html`, `style.css`, `robots.txt`. No scripts, fonts or trackers.

1. Fill in `<support email>` and the date in `privacy.html` (in a copy, or
   in the repository once (main) says the address may be public).
2. Cloudflare Pages: a new project with direct upload of the `site/`
   folder, or connected to the repository with `site` as the output folder
   and no build command. Add `potluck-player.davidpena.online` as its custom domain.
3. Cloudflare → Security → Settings → Bot traffic → **AI Crawler and Agent
   access policies**: Block (or Disallow) for Training; and **Enable Bot
   Preference Sync** for the managed robots.txt, which Cloudflare puts in
   front of the site's own
   ([managed robots.txt](https://developers.cloudflare.com/bots/additional-configurations/managed-robots-txt/)).
4. The three URLs in App Store Connect: `https://potluck-player.davidpena.online/`,
   `https://potluck-player.davidpena.online/support.html`, `https://potluck-player.davidpena.online/privacy.html`.

`site/robots.txt` disallows the AI crawlers listed by the
[ai.robots.txt](https://github.com/ai-robots-txt/ai.robots.txt) project (at
commit fc95568, 2026-12-10), apart from three that are search or
link-preview crawlers (Applebot, facebookexternalhit, PetalBot). Disallowing
Google-Extended and Applebot-Extended keeps the pages out of those
companies' AI training without affecting search
([Google](https://developers.google.com/crawling/docs/google-extended),
[Apple](https://support.apple.com/en-us/119829)). Refresh the list from
that project now and then.
