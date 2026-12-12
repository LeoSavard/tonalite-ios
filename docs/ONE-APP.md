# One app: the camera, the photo editor and the video editor

*Tonalité for iPhone. Planned 2026-12-12 at the owner's word. Not built. The questions at the end wait on the owner;
until they are answered, nothing here changes code, and DESIGN.md's decisions stand.*

The owner asked for Tonalité for iPhone and Tonalité NLE's iPhone app to become **one app**, talking to **one
server**, with Tonalité and Tonalité NLE's server becoming **one program**. This repository and
[LeoSavard/tonality-editor](https://github.com/LeoSavard/tonality-editor) carry the project from here; Tonalité NLE
([LeoSavard/tonality-nle](https://github.com/LeoSavard/tonality-nle), private) is folded into them and then frozen.
This page is the app's half. The server's half is tonality-editor's docs/ONE-SERVER.md.

## What comes from Tonalité NLE

Its iPhone code, at the head of its last branch (`opengate-two-tracks`, de6cb50 on 2026-12-12):

| In tonality-nle `ios/` | What it is | Size |
|---|---|---|
| `NLEKit/TonalityMetal` | Tonalité's WGSL as Metal: kernels that naga translated (`crates/nle-shaders`), compiled when first used and dispatched by name; their uniform layouts in `kernels.json` | 57 generated kernels, about 27,000 lines of MSL; 240 lines of Swift |
| `NLEKit/TonalityRaw` | Tonalité's RAW ingest for one sensor frame, to HLG planes | 720 lines |
| `NLEKit/NLEVideo` | HLG frames, movies, the live preview | 550 lines |
| `NLEKit/NLECapture` | the capture module: the recorder (the sensor's mosaic during a take), the camera's controls and screen, the take folder, the develop after the take, depth, the session log | 6,700 lines |
| `NLEKit/NLEServer` | pairing and the server's capabilities: a copy of this repository's `Server`, plus the server's `footage` entry, and a Your server screen | 350 lines, 170 of tests |
| `NLEKit/opengate-develop` | the develop as a Mac command | 730 lines |
| `OpenGateLab/` | the test app: tabs, the takes list and Share, record settings, the lab (plans, the autopilot, the encoder test, the format survey), 15 bundled plans, `run-plan` and `build-and-install` | 2,800 lines and the plans |

And its documents for the phone: PLAN.md §5 (the iPhone app), APP.md (the camera and the editor as one app, with the
owner's five answers), the phone's half of CAPTURE.md, and INSTALL.md's iPhone sections.

## What this changes in earlier decisions

| Earlier decision | Where | Proposed |
|---|---|---|
| "A RAW editor for iPhone" (Goal 1) | DESIGN.md | A RAW photo editor **and a camera** for iPhone, with a video editor to come. The other goals stand: on the device by default, permissive code only, edits in Photos. |
| OpenGateLab becomes the app, with the lab behind Settings → Lab (the owner's answer 1) | tonality-nle APP.md | **This app** becomes the one app; it keeps its name, bundle identifier and App Store plans. OpenGateLab is retired once its plans run from here. Where the lab lives is question 1. |
| Rendering: "Metal compute, written in Metal Shading Language. No translation layer." | DESIGN.md, Decisions | Two ways side by side at first (below, "Two ways to the GPU"); whether they become one is question 3. |
| The app is a translation of the web editor (the port) | CLAUDE.md, PORT.md | Still the rule for every screen the web editor has. The camera and the takes have no web counterpart: they are native screens, built by the rules the owner gave OpenGateLab (designed for the worst case: the phone hot, on its charger, the screen on, a long take; a second tap on a chosen option turns it off, no Off chips; two-tap menus as in Final Cut Camera). The video editor's rule is question 5. |
| `NLEServer` started as a copy of `Server`, "once both apps are stable, they share one package" | tonality-nle APP.md, PLAN.md §5.4 | One `Server` again, now: the copy's additions come back into TonaliteKit's. |
| OpenGateLab doesn't register `tonalite://`, so iOS never chooses between two apps | tonality-nle APP.md | Moot: one app, one scheme, one pairing. |

What does not change: Apache-2.0 and this repository's licence list (stricter than tonality-nle's: no MPL, no CDDL),
iOS 26, Swift 6 strict concurrency for new code, the Keychain rules, releases built only by GitHub Actions on a
`vX.Y.Z` tag, everyday CI on the owner's Linux machine, and the team ID never committed (`App/Signing.local.xcconfig`).

## The shape

```
Tonalité for iPhone                                         the owner's server: tonality serve (ONE-SERVER.md)
  Home ── Recent photos, From Photos, From Files, Takes       one token, everything under /api/device/
  Photo editor ── as today (the web editor, translated) ─────▶  helper mode: masks, exports (DEVICES.md)
  Camera ── the capture module: the mosaic recorded           
  Takes ── the develop on the phone, the upload queue, ─────▶  footage: the videos folder (done, #38)
           where each file is, Free up space               ─▶  video: the take's status, Develop on my server
  Edit ── the video editor (NLE's phase 3, later)          ─▶  video: library, proxies, projects, exports
  Settings ── as today, Your server (one), Camera, Lab?
```

## The package

NLEKit's libraries become targets of TonaliteKit, one package, so the app links one thing and the CI tests one
thing.

| NLEKit | TonaliteKit | Notes |
|---|---|---|
| `TonalityMetal` | `Kernels` | The generated kernels and their runner, as they are. The kernels are made by tonality-editor's `tonality-msl` (ONE-SERVER.md step 2) and copied here by a new `dev/sync-kernels`, as `dev/sync-from-web` copies the glossary; the Beelink checks that the copy matches the generator at the commit it names. |
| `TonalityRaw` | `Mosaic` | Tonalité's ingest for a sensor frame. |
| `NLEVideo` | `Video` | |
| `NLECapture` | `Capture` | Its `Style.swift` merges with `App/Tonalite/Style.swift`: both are Tonalité's style guide, and the app keeps one. |
| `NLEServer` | into `Server` | `Capabilities.footage` and the `FoundationNetworking` import (so it builds on Linux) come back; the Your server screens stay the app's (`YourServer.swift`, `ServerSettings.swift`), with the copy's footage settings added. `NLEServerTests` merge into `ServerTests`. The upload queue is new here (step 5), plain Foundation so Linux tests it. |
| `opengate-develop` | `take-develop` (Mac only) | |

- **Swift 6.** NLEKit builds in the Swift 5 language mode. Its targets arrive with `.swiftLanguageMode(.v5)` set per
  target, and move to Swift 6 one by one (step 7); everything new is Swift 6.
- **Linux.** As `Render` does today, the targets that need Metal, AVFoundation or the camera compile to nothing on
  Linux. What is plain (the take folder's files, the record settings, the plans, the upload queue) sits in targets
  of its own so the Beelink tests it. The stand-ins for Apple's frameworks that tonality-nle used to check Swift on
  Linux stay in tests, never in a library.
- **Headers.** Each file keeps its `// SPDX-License-Identifier: Apache-2.0` line; the "Part of Tonalité NLE" line goes,
  and the import commit names where each file came from.
- **Licences.** NLEKit has no third-party dependency. Its kernels are translated from Tonalité's WGSL, whose RCD
  demosaic and highlight reconstruction are vkdt's (BSD-2-Clause), already allowed here. Each generated kernel is
  checked against this repository's list before it is copied: a kernel from a CDDL source (Tonalité allows LibRaw
  ports; this app does not) is refused by `dev/sync-kernels`. naga (MIT OR Apache-2.0) runs only on the server's side,
  so it ships in nothing here, but goes into NOTICE as the kernels' translator, as tonality-nle's NOTICE has it.

## Two ways to the GPU

Today the photo develop is written here in Metal by hand, each kernel held to a Swift reference by the Mac's evidence
(mean ΔE2000 ≤ 0.5). The capture module never writes a pixel operation in Swift or Metal: its kernels are Tonalité's
WGSL, translated by naga, and identical to the bit to the server's own ingest on wgpu.

At first both stay as they are: the photo editor with its kernels and references, the camera with its generated
ones. No photo pixel moves in steps 1 to 7. Question 3 asks whether new photo kernels, and in time the existing ones,
should come from Tonalité's WGSL too: the phone and the server would then develop the same way by construction (the
owner's request of 2026-12-08, "I want the phone and server to develop the image in the same way"), and a fix would be
made once. What it costs is DESIGN.md's "no translation layer", and a measured A/B before any photo kernel is
replaced.

## The app

| OpenGateLab | Here | Notes |
|---|---|---|
| `OpenGateLabApp.swift` (the tabs) | the app's shell: Home gains Takes and a way to the camera | The first screen is question 2. |
| `NLECapture`'s camera screen | **Camera** | As built (the two-tap panels, the monitoring view, the level meter, the final look). Shown only on a phone that can record the mosaic; other phones see no Camera. |
| `Results.swift` | **Takes** | Each take with where its files are (Phone; Sending, 40 %; Phone and server; Server), Share, Save to Photos, Free up space (only takes on both, never by itself): APP.md's rules. |
| `Settings.swift` | Settings → **Camera** | What a person sets: what to record, the rates, where takes go, when to upload (Wi-Fi only by default, the owner's answer 3; only on the charger, or always). |
| `ServerView.swift` | Settings → **Your server**, the one already here | Gains the footage line and the upload settings. |
| `Lab.swift`, `Autopilot.swift`, `EncoderTest.swift`, `Survey.swift`, `RawCapture.swift`, `Plans/`, `run-plan` | **the lab** | Question 1. Its launch arguments and plans go on working, so the owner's test plans run unchanged. |
| `build-and-install` | `dev/install-on-phone` | Signs with `App/Signing.local.xcconfig`; never a team ID in git. |

**Info.plist and entitlements.** The app gains the camera (it already reads the server's QR code), the microphone,
the local network (a server on the owner's network), Files access to its takes (`UIFileSharingEnabled`,
`LSSupportsOpeningDocumentsInPlace`), and OpenGateLab's continued processing on the GPU
(`com.apple.developer.background-tasks.continued-processing.gpu`, for the develop after a take). Each purpose string
says what the app does with it, in the app's own words. The share extension already under way on the owner's Mac
(`TonaliteShare`, with its App Group) is separate and goes ahead on its own.

**Where takes live.** In the app's Documents, visible in the Files app, as OpenGateLab keeps them: a take is too large
for the Photos library until it is developed. A developed movie goes to Photos only when asked.

**The crawl.** `dev/crawl` walks Camera, Takes and the new settings on a simulator, with a stand-in camera that plays a
recorded take; the real camera is tested on the phone through the lab's plans.

## Steps

Each step is a pull request here; the server's steps (ONE-SERVER.md) are named where they meet these. After each
pushed step the app is installed on the owner's phone, as for every change.

| # | Step | Done when |
|---|---|---|
| 0 | This plan, and ONE-SERVER.md | the owner has answered the questions below |
| 1 | **The package.** NLEKit's targets into TonaliteKit as they are (Swift 5 mode per target); `dev/sync-kernels` | the app builds for the iPhone with them linked and unused; `dev/test` passes on the Mac and on the Beelink; the kernels match tonality-editor's generator (after its step 2) |
| 2 | **One server.** `Server` gains the footage capabilities; Your server shows them | `ServerTests` (with NLEServer's cases) pass on Linux; pairing with the owner's server shows the footage line |
| 3 | **The camera in the app.** Camera and Takes, Settings → Camera, the purpose strings, the crawl's stand-in camera | a take recorded in Tonalité develops on the phone as it did in OpenGateLab, and the crawl passes |
| 4 | **The lab.** As question 1 decides, with the plans and `run-plan` | the owner's plans (`quick check`, `anywhere`, the two worst-case plans) run from Tonalité with the same results; OpenGateLab can be removed from the phone |
| 5 | **Uploads.** The background queue (pieces cut into temporary files for a background `URLSession`), `mosaic.json` first, a 409 resumed, a 422 sent again once, the marks, Free up space; against `/api/device/footage/…` (built) and `/api/device/video/take` (ONE-SERVER.md step 5) | a take of several gigabytes reaches the videos folder with the app closed, survives a lost network, and reads "Phone and server" |
| 6 | **Develop on my server.** Settings → Develop: on this phone, on my server, or ask; progress; Save to Photos from the server's `developed-full.mov` (ONE-SERVER.md step 6) | the full-size take comes back to the phone, sorted next to its mosaic on the server |
| 7 | **Tidy.** The imported targets in Swift 6; one style file; tonality-nle's phone documents merged into DESIGN.md, PORT.md and CI.md | no target in Swift 5 mode, and nothing refers to OpenGateLab or NLEKit but history |
| 8 | **The video editor** (NLE's phase 3): browse, import, the storyline, playback in extended dynamic range, grading with Tonalité's controls | a cut made on the phone from takes recorded in the app |
| 9 | **Release.** The camera, microphone and network purposes reviewed for the App Store, the privacy label (nothing leaves the phone until a server is paired), the app's size with the kernels; TestFlight from a release tag | the owner records, edits and uploads with the TestFlight build |

Steps 1 to 3 can be built beside ONE-SERVER.md's steps 2 to 4. Step 5 needs a deployed server with the devices module
(tonality-editor #37 and #38 are merged; deploying them is the owner's).

## Risks

- **The App Store app grows.** A camera for open gate, a lab and 27,000 lines of generated Metal. The camera shows
  only on phones that can record the mosaic; the lab's place is question 1; the kernels are compiled when first used.
- **Two rendering rules in one app.** Clear while they stay in separate targets (`Render` hand-written with
  references; `Kernels` generated); question 3 settles the long term.
- **Swift 5 code in a Swift 6 package.** Strict concurrency is off in the imported targets until step 7; nothing new
  depends on their types being `Sendable`.
- **Publishing what was private.** tonality-nle is private and this repository is public. Its `ios/` was scanned on
  2026-12-12 for addresses, paths, device and team identifiers and found clean (`build-and-install` reads the team from
  a variable); the owner's word comes before the import.

## Questions for the owner

| # | Question | Recommended |
|---|---|---|
| 1 | The lab: inside the App Store app behind Settings → Lab (your choice for OpenGateLab), or a developer app of its own in this repository, as `TonaliteCrawl` is? | **A developer app of its own** (`TonaliteLab`, sharing the package): the public app stays simple and passes review without test plans, and the lab keeps its launch arguments and plans |
| 2 | The first screen: Home (Recent photos, with Takes and the camera one tap away), or the camera? | **Home**, as the web editor's, with a camera button; the Lock Screen camera control can come later |
| 3 | The GPU: keep two ways (photos written in Metal with Swift references, the camera's kernels generated from Tonalité's WGSL), or move the photo develop to generated kernels over time? | **Two ways for now**, and an A/B of one photo kernel generated against today's before deciding |
| 4 | The name: the one app stays Tonalité (`com.leosavard.tonalite`)? | **Yes** |
| 5 | The video editor: translated from the web's video module once tonality-editor has one (ONE-SERVER.md step 7), or built here first with the web following? | **Built here first**, since the phone is where you edit; each screen's words and rules then go to the web, as your notes of 2026-12-08 did |
| 6 | tonality-nle's history: one import commit naming the source commit, or its history filtered to `ios/`? | **One commit**; the full history stays in the archived private repository |
