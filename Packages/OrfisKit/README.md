# OrfisKit

The Swift feedback client for Apple platforms — visionOS, macOS and iOS. Same two-field form as
every other Orfis surface: one picker (Feedback or Bug) and one text box.

## Install

```swift
.package(path: "../orfis/sdk-swift")          // while it lives in this repo
```

OrfisKit is MIT-licensed (`LICENSE`, and an SPDX header in every Swift file), so a product whose
repository cannot reach this one — a public repo with public CI, say — can vendor a pinned copy of
this folder as a local package instead. Keep `LICENSE` beside it, and record the Orfis revision it
was copied from. `docs/integrations/potluck-player.md` walks through that route.

## Use

Configure once at launch, then present the view.

```swift
import OrfisKit

@main
struct AudiorbApp: App {
    init() {
        Orfis.configure(.init(
            key: "pk_audiorb_…",                      // publishable; safe in the binary
            apiURL: URL(string: "https://orfis.example")!,
            logSubsystems: ["com.audiorb.app"]        // defaults to the main bundle identifier
        ))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .sheet(isPresented: $showingFeedback) { OrfisFeedbackView() }
        }
    }
}
```

To drive it from your own UI instead:

```swift
switch try await Orfis.shared.submit(type: .bug, message: text) {
case let .sent(id):  // the server has it
case .queued:        // this device has it, and will keep trying
}
```

## When the network is not there

A bug report is most often written by someone whose network is misbehaving, so a submission that
cannot be delivered is not lost. It is written to `Application Support/<bundle id>/Orfis` and
retried: when `NWPathMonitor` reports a usable path, on a timer with jittered backoff (20 s to a
30-minute ceiling), and on the next launch — which may be days later. `submit` returns `.queued`
rather than throwing, and `OrfisFeedbackView` says so in its own words instead of showing an error.

Retrying is safe because the server collapses an identical message from the same product inside a
24-hour window onto the row it already holds. The ambiguous case — the request landed, the response
did not — resolves to the original submission rather than a second copy.

The queue holds 12 submissions, ~1 MB and 7 days, whichever runs out first. Over budget, log lines
are dropped before whole reports are. Everything in it is stored **post-scrub**, so a credential
pasted into the box never reaches the disk any more than it reaches the network.

A replayed submission carries `bufferedMs` — how long it waited — so the server can record when the
report was *written* rather than only when it arrived. It is a duration rather than a timestamp on
purpose: a device clock that is simply set wrong still measures an interval correctly.

`throws` is now reserved for things retrying cannot fix: not configured, a message under ten
characters, a `4xx` refusal, or a submission that could neither be sent nor stored.

```swift
await Orfis.shared.flushPending()          // optional; e.g. from a scenePhase change
let waiting = await Orfis.shared.pendingCount
```

## What a bug report carries

Choosing Bug reveals a disclosure that says what is attached, shows it on request, and offers a
checkbox to withhold it. Attached data is:

- **Device context** — model (a Vision Pro names itself; see below), OS version, app version,
  locale, timezone, physical memory.
- **Log lines** — the app's own `OSLogStore` entries from the last ten minutes, filtered to the
  configured subsystems, scope `.currentProcessIdentifier`. Nothing from other processes.

Everything is scrubbed **before it leaves the device** — email addresses, IP addresses, tokens,
URL query strings, home directory paths, card numbers — and scrubbed again server-side, so a
stale client cannot write unscrubbed data into the store. `Scrubber.swift` is a port of
`packages/shared/src/scrub.ts` and `ScrubberTests` mirrors its test cases, so the two agreeing is
something a test run proves rather than something a comment claims.

Feedback (as opposed to Bug) submissions carry device context only, never log lines.

### Why the device names itself

Safari on visionOS sends a desktop-class user agent indistinguishable from macOS Safari, so a
Vision Pro reporting through a web view is filed as a Mac. A native submission is the one place
the hardware can be identified with certainty, so `OrfisDeviceContext` reports it directly:
`RealityDevice14,1` maps to `Apple Vision Pro`. On macOS the model comes from the `hw.model`
sysctl rather than `uname`, which returns the CPU architecture and says nothing about the machine.

## Tests

```bash
swift test                                          # offline; 42 tests

ORFIS_TEST_API=http://localhost:4100 \
ORFIS_TEST_KEY=pk_audiorb_… swift test              # adds a live round trip
```
