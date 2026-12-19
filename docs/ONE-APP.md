# One app: the camera, the photo editor and the video editor

*Tonalité for iPhone. Planned 2026-12-12 at the owner's word, and answered by the owner the same day ("Decided by the
owner", at the end). Not built. DESIGN.md's decisions change as each step lands, not
before.*

The owner asked for Tonalité for iPhone and Tonalité NLE's iPhone app to become **one app**, talking to **one
server**, with Tonalité and Tonalité NLE's server becoming **one program**. This repository and
[LeoSavard/tonality-editor](https://github.com/LeoSavard/tonality-editor) carry the project from here. Tonalité NLE
([LeoSavard/tonality-nle](https://github.com/LeoSavard/tonality-nle), private) comes into them with its history,
and is then archived. This page is the app's half. The server's half is tonality-editor's docs/ONE-SERVER.md.

## What the owner decided

- **The app is Tonalité.** It opens on the recent images, with a **camera button at the bottom right**. The camera
  has a **photo mode and a video mode**. Video is the more developed of the two today: it is OpenGateLab's recorder.
- **The test app is separate**, but its parts are explained and maintained in this repository. Anyone can take the
  packages and build their own signed copy for testing. What they develop goes upstream, into the app.
- **The video editor is built natively for iPhone, as the photo editor is,** with the same math and operations as
  the web's. **The two must agree on colour and on the renders that come out.**
- **History comes too:** a series of pull requests that each add one piece, as on the server.

## What comes from Tonalité NLE

Its iPhone code, at the head of its last branch (`opengate-two-tracks`, de6cb50 on 2026-12-12):

| In tonality-nle `ios/` | What it is | Size |
|---|---|---|
| `NLEKit/TonalityMetal` | Tonalité's WGSL as Metal: kernels that naga translated (`crates/nle-shaders`), compiled when first used and dispatched by name; their uniform layouts in `kernels.json` | 57 generated kernels, about 27,000 lines of MSL; 240 lines of Swift |
| `NLEKit/TonalityRaw` | Tonalité's RAW ingest for one sensor frame, to HLG planes | 720 lines |
| `NLEKit/NLEVideo` | HLG frames, movies, the live preview | 550 lines |
| `NLEKit/NLECapture` | the capture module: the recorder (the sensor's mosaic during a take), the camera's controls and screen, the take folder, the develop after the take, depth, the session log | 6,700 lines |
| `NLEKit/NLEServer` | pairing and the server's capabilities: a copy of this repository's `Server`, plus the server's `footage` entry, and a Your server screen | 350 lines, 170 of them tests |
| `NLEKit/opengate-develop` | the develop as a Mac command | 730 lines |
| `OpenGateLab/` | the test app: tabs, the takes list and Share, record settings, the lab (plans, the autopilot, the encoder test, the format survey), 15 bundled plans, `run-plan` and `build-and-install` | 2,800 lines and the plans |

And its documents for the phone: PLAN.md §5 (the iPhone app), APP.md (the camera and the editor as one app, with the
owner's five answers), the phone's half of CAPTURE.md, and INSTALL.md's iPhone sections. The open-gate research,
the clean-room record and the ProRes RAW decoder go to tonality-editor (ONE-SERVER.md).

## What this changes in earlier decisions

| Earlier decision | Where | Now |
|---|---|---|
| "A RAW editor for iPhone" (Goal 1) | DESIGN.md | A RAW photo editor, **a camera** and **a video editor** for iPhone. The other goals stand: on the device by default, permissive code only, edits in Photos. |
| OpenGateLab becomes the app, with the lab behind Settings → Lab (the owner's answer 1) | tonality-nle APP.md | **Tonalité** is the one app, and keeps its name and bundle identifier (`com.leosavard.tonalite`). The lab is a separate test app whose parts live in this repository ("The test app", below). |
| Rendering: "Metal compute, written in Metal Shading Language. No translation layer." | DESIGN.md, Decisions | Two ways side by side at first (below, "Agreeing with the web"). Whether the photo develop moves to generated kernels waits on a test of their reliability and speed on the iPhone ("Generated against hand-written", below). |
| The app is a translation of the web editor (the port) | CLAUDE.md, PORT.md | Still the rule for every screen the web editor has. The camera has no web counterpart. Its screens are native, built by the rules the owner gave OpenGateLab: designed for the worst case (the phone hot, on its charger, the screen on, a long take); a second tap on a chosen option turns it off, with no Off chips; two-tap menus as in Final Cut Camera. **The video editor is native too**, but its math and operations are the web's, and its renders agree with the web's and the server's. |
| `NLEServer` started as a copy of `Server`, to share one package "once both apps are stable" | tonality-nle APP.md, PLAN.md §5.4 | One `Server` again, now. The copy's additions come back into TonaliteKit's. |
| OpenGateLab doesn't register `tonalite://`, so iOS never has to choose between two apps | tonality-nle APP.md | No longer needed: one app, one scheme, one pairing. The test app doesn't register it either. |

What does not change: Apache-2.0 and this repository's licence list (stricter than tonality-nle's: no MPL, no CDDL),
iOS 26, Swift 6 strict concurrency for new code, the Keychain rules, releases built only by GitHub Actions on a
`vX.Y.Z` tag, everyday CI on the owner's Linux machine, and the team ID never committed (`App/Signing.local.xcconfig`).

## The shape

```
Tonalité for iPhone                                          the owner's server: Tonalité (ONE-SERVER.md)
  Recent images (the first screen)                             one token, everything under /api/device/
    ├─ a photo ── the photo editor (the web's, translated) ───▶  helper mode: masks, exports (DEVICES.md)
    └─ ◉ the camera, bottom right                              
         ├─ Photo mode (to build: CAPTURE.md, "Pictures")      
         └─ Video mode: the mosaic recorded (OpenGateLab's)    
  Takes ── the develop on the phone, the upload queue, ───────▶  footage: the videos folder (built, #38)
           where each file is, Free up space ─────────────────▶  video, the camera part: the take's status,
  The video editor (native; the web's math and operations) ───▶    Develop on my server; the editor part
  Settings ── as today; Your server (one); Camera                  and the advanced formats

Tonalité Lab (a separate test app, built by whoever tests; its parts live here)
  the plans, the autopilot, the sweeps, the encoder test, the format survey, the event log
```

## The package

NLEKit's libraries become targets of TonaliteKit. The app and the test app link one package, and the CI tests one
package.

| NLEKit | TonaliteKit | Notes |
|---|---|---|
| `TonalityMetal` | `MetalKernels` | The generated kernels and their runner, as they are. The kernels are made by tonality-editor's `tonality-msl` (ONE-SERVER.md step 3) and copied here by a new `dev/sync-kernels`, as `dev/sync-from-web` copies the glossary. The Beelink checks that the copy matches the generator at the commit it names. |
| `TonalityRaw` | `RawIngest` | Tonalité's ingest for a sensor frame. |
| `NLEVideo` | `Video` | |
| `NLECapture` | `Capture` | Its `Style.swift` merges with `App/Tonalite/Style.swift`. Both come from Tonalité's style guide, and the app keeps one. |
| `NLEServer` | into `Server` | `Capabilities.footage` and the `FoundationNetworking` import (so it builds on Linux) come back. The Your server screens stay the app's (`YourServer.swift`, `ServerSettings.swift`), with the copy's footage settings added. `NLEServerTests` merge into `ServerTests`. The upload queue is new (step 7), plain Foundation so Linux tests it. |
| `opengate-develop` | `take-develop` (Mac only) | |
| OpenGateLab's lab code | `Lab` (a library) | Plans, the autopilot, sweeps, the encoder test, the survey, the event log. Only the test app links it ("The test app"). |

- **Swift 6.** NLEKit builds in the Swift 5 language mode. Its targets arrive with `.swiftLanguageMode(.v5)` set per
  target, and move to Swift 6 one by one (step 9). Everything new is Swift 6.
- **Linux.** As `Render` does today, the targets that need Metal, AVFoundation or the camera compile to nothing on
  Linux. What is plain (the take folder's files, the record settings, the plans, the upload queue) sits in targets
  of its own, so the Beelink tests it. The stand-ins for Apple's frameworks that tonality-nle used to check Swift on
  Linux stay in tests, never in a library.
- **Headers.** Each file keeps its `// SPDX-License-Identifier: Apache-2.0` line. The "Part of Tonalité NLE" line goes
  in each piece's last commit.
- **Licences.** NLEKit has no third-party dependency. Its kernels are translated from Tonalité's WGSL, whose RCD
  demosaic and highlight reconstruction are vkdt's (BSD-2-Clause), already allowed here. Each generated kernel is
  checked against this repository's list before it is copied: `dev/sync-kernels` refuses a kernel from a CDDL source
  (Tonalité allows LibRaw ports; this app does not). naga (MIT OR Apache-2.0) runs only on the server's side and ships
  in nothing here, but goes into NOTICE as the kernels' translator, as tonality-nle's NOTICE has it.

## The history, piece by piece

Each step below brings its piece **with its own commits**, as tonality-editor does (ONE-SERVER.md, "The history,
piece by piece"):

1. Clone tonality-nle fresh.
2. Keep only the piece's paths, moved to their new places (`git filter-repo --path … --path-rename …`).
3. Merge the result into a branch from `main` (`--allow-unrelated-histories`).
4. Add one last commit that fits the piece to this repository.
5. Merge the pull request with a merge commit, so the commits stay.

tonality-nle's whole history was scanned on 2026-12-12, every line of every diff, and holds no addresses, paths,
device or team identifiers. Its authors are the account's GitHub noreply address and `leofelixsavard@gmail.com`,
which tonality-editor's public history already holds. Each branch is scanned again before it is pushed.

## Agreeing with the web

The owner's rule for both editors: native on the phone, the web's math and operations, and the same colour and renders.

- **The video editor** uses the generated kernels: Tonalité's WGSL, translated by naga, identical to the bit to the
  server's wgpu where measured. Its operations (the timeline's model and edits, the grade's parameters, the project
  format) are defined once, in tonality-editor (ONE-SERVER.md step 9). The phone reads the same definitions, translated
  as `EditRecipe` translates `EditParams` today.
- **The photo editor** keeps its hand-written Metal, held to its Swift references by the Mac's evidence (mean ΔE2000
  ≤ 0.5), and to the server by the evidence case DESIGN.md names. No photo pixel moves in this plan's steps.
- **Both are checked against the server**, by tonality-editor's bounds (mean ΔE2000 ≤ 0.5, p99 ≤ 2): a still for each
  look and format, and the phone's preview of a cut against the server's export of it.

Whether the photo develop should also move to generated kernels, so that it agrees by construction rather than by
evidence, waits on the test below (the owner, 2026-12-12: "we will have to test if WGSL shaders are as reliable and
fast on iPhone as hand-written Metal").

## Generated against hand-written

A test, run in Tonalité Lab on the owner's iPhone, that puts the photo develop's hand-written kernels (`Render`,
`Develop.metal` and the kernels beside it) against the same steps generated from Tonalité's WGSL
(`shaders/develop/`, translated by `tonality-msl`). Same photo, same recipe, same textures in and out.

| Measured | How | Why |
|---|---|---|
| **Speed** | GPU time per draw from Metal's own counters: the median and the 95th percentile over a few hundred draws, at the screen-sized proxy (each slider change) and at full resolution in tiles (export, zoom) | a slider must render within a frame; exports must not get slower |
| **Speed when hot** | the same runs repeated with the phone at "serious", on its charger, screen on | the owner's worst case (tonality-editor's docs/research/OPEN-GATE.md, "What the screen costs, and the worst case"); a kernel that only wins when cool doesn't win |
| **The first use** | the time to compile each generated kernel when first used, and with the compiled library cached | generated kernels are compiled on first use today |
| **Memory** | each kernel's threadgroup and private memory, and the app's peak footprint | naga has made slow code before: an array passed by value was copied into every invocation, and Tonalité's normalisation ran seven times slower on Metal until the WGSL changed (tonality-editor's CLAUDE.md, "Conventions") |
| **Reliability** | thousands of draws with random recipes: no failed compile, no GPU error or timeout, no crash; the same output to the bit for the same input, run after run | the photo editor must never fail where the hand-written one doesn't |
| **Agreement** | the generated output against the hand-written one and against the server's wgpu output, by mean and 99th-percentile ΔE2000; then an A/B by eye on photos the owner chooses | colour and tone are the owner's call by eye |

The lab writes the results as a plan's results always are, shareable from the phone. **The owner decides** from them,
and from the A/B, whether the photo develop moves step by step to generated kernels, stays hand-written, or mixes
the two. Until then no photo pixel moves.

## The app

| From | Here | Notes |
|---|---|---|
| `HomeView.swift` (Recent, From Photos, From Files) | **the first screen**, as today, with a **camera button at the bottom right** | The owner's choice. The button opens the camera in the mode last used. |
| `NLECapture`'s camera screen | **the camera, video mode** | As built: the two-tap panels, the monitoring view, the level meter, the final look. On a phone that can't record the mosaic, video mode records what the phone can, or shows why it can't. |
| CAPTURE.md, "Pictures (not built)" | **the camera, photo mode** | To build. A RAW photo from the camera opens in the photo editor. |
| `Results.swift` | **Takes** | Each take shows where its files are (Phone; Sending, 40 %; Phone and server; Server). Share, Save to Photos, and Free up space (only takes on both, never by itself), following APP.md's rules. |
| `Settings.swift` | Settings → **Camera** | What a person sets: what to record, the rates, where takes go, when to upload (Wi-Fi only by default, the owner's answer in APP.md; only on the charger, or always). |
| `ServerView.swift` | Settings → **Your server**, the one already here | Gains the footage line and the upload settings. |
| `Lab.swift`, `Autopilot.swift`, `EncoderTest.swift`, `Survey.swift`, `RawCapture.swift`, `Plans/`, `run-plan` | **the test app** | Below. |
| `build-and-install` | `dev/install-on-phone` | Signs with `App/Signing.local.xcconfig`; never a team ID in git. |

**Info.plist and entitlements.** The app gains:
- the camera (it already reads the server's QR code);
- the microphone;
- the local network (a server on the owner's network);
- Files access to its takes (`UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`);
- OpenGateLab's continued processing on the GPU (`com.apple.developer.background-tasks.continued-processing.gpu`, for
  the develop after a take).

Each purpose string says what the app does with it, in the app's own words. The share extension already under way on
the owner's Mac (`TonaliteShare`, with its App Group) is separate and goes ahead on its own.

**Where takes live.** In the app's Documents, visible in the Files app, as OpenGateLab keeps them: a take is too large
for the Photos library until it is developed. A developed movie goes to Photos only when asked.

**The crawl.** `dev/crawl` walks the camera button, both modes, Takes and the new settings on a simulator, with a
stand-in camera that plays a recorded take. The real camera is tested on the phone, through the test app.

## The test app

OpenGateLab becomes **Tonalité Lab**: a second app in this repository's Xcode project (`App/TonaliteLab`, bundle
`com.leosavard.tonalite.lab`), as `TonaliteCrawl` is a second target today. It links the same package as Tonalité,
plus `Lab`. It never ships on the App Store, and Tonalité never links `Lab`.

- **Explained here.** `docs/LAB.md` says what each part is for (plans, the autopilot, sweeps, the encoder test, the
  format survey, the event log, the bundled plans), how to write a plan, how to read its results, and which of
  Tonalité's packages each test exercises. It takes INSTALL.md's iPhone sections and the lab's parts of
  OPEN-GATE.md's method from tonality-nle.
- **Built by anyone.** Clone the repository, put your own Apple developer team in `App/Signing.local.xcconfig` (a
  free team works, with Apple's seven-day profile), and build `TonaliteLab` onto your own phone. `docs/LAB.md` lists
  any capability a free team can't sign, and the lab runs without it. The plans run from the phone, anywhere: no
  Mac, charger or SSD needed (the owner's rule for the lab since 2026-12-10). Desk-only plans are marked as such.
- **Upstream.** A fix or feature found while testing goes into the packages or the app, by pull request to this
  repository, never into a fork of the lab. The lab only measures and drives. CAPTURE.md's rule stays: the camera's
  code knows nothing of the lab, and only reports what happened to whoever listens.
- **The owner's plans keep working.** The launch arguments and plan files OpenGateLab reads are the same, so
  `run-plan` and the autopilot drive the lab as before (`dev/run-plan`).

## Steps

Each step is a pull request here, bringing its piece's history where it has one. The server's steps (ONE-SERVER.md)
are named where they meet these. After each pushed step, the app is installed on the owner's phone, as for every
change.

| # | Step | Done when |
|---|---|---|
| 0 | This plan, and ONE-SERVER.md | the owner has answered (done 2026-12-12, but for the open question) |
| 1 | **The phone's documents.** APP.md, PLAN.md §5, CAPTURE.md's phone half and INSTALL.md's iPhone sections, with their history, under `docs/` | they read here, with their links fixed, and DESIGN.md's Goals and the port's rule amended as decided above (*2026-12-16*: APP.md, PLAN.md whole as NLE-PLAN.md and INSTALL.md whole as NLE-INSTALL.md, with history, their links pointing at tonality-editor's `video-research` and the archived tonality-nle; CAPTURE.md stays in tonality-editor) |
| 2 | **The GPU libraries.** `MetalKernels`, `RawIngest`, `Video` from NLEKit, with history (Swift 5 mode per target); `dev/sync-kernels` | the app builds for the iPhone with them linked and unused; `dev/test` passes on the Mac and on the Beelink; the kernels match tonality-editor's generator (after its step 3) (*`dev/sync-kernels` built 2026-12-16*: the kernels from tonality-editor `video-prores-raw` 1fcf1ee, identical in code to nle-msl's) |
| 3 | **One server.** `Server` gains the footage capabilities; Your server shows them | `ServerTests` (with NLEServer's cases) pass on Linux; pairing with the owner's server shows the footage line |
| 4 | **The capture module.** `Capture` from NLEKit, with history | `take-develop` gives the same frames as `opengate-develop` at the source commit |
| 5 | **The test app.** `Lab` and `App/TonaliteLab` from OpenGateLab, with history; `docs/LAB.md`; `dev/run-plan`, `dev/install-on-phone` | the owner's plans (`quick check`, `anywhere`, the two worst-case plans) run from Tonalité Lab with the same results; OpenGateLab can be removed from the phone; a clean clone builds the lab with a free team (*built 2026-12-16*, with history: `App/TonaliteLab`, its own Xcode project for now, building for the simulator and the iPhone; the lab's code not yet a `Lab` library (docs/LAB.md, "Still to do"); the owner's plans on the phone are next) |
| 5b | **Generated against hand-written.** `tonality-msl` also translates `shaders/develop/`; the test above, as a lab plan | the results and the A/B are in front of the owner |
| 6 | **The camera in the app.** The camera button on Recent, video mode, Takes, Settings → Camera, the purpose strings, the crawl's stand-in camera | a take recorded in Tonalité develops on the phone as it did in OpenGateLab, and the crawl passes |
| 7 | **Uploads.** The background queue (pieces cut into temporary files for a background `URLSession`), `mosaic.json` first, a 409 resumed, a 422 sent again once, the marks, Free up space; against `/api/device/footage/…` (built) and `/api/device/video/take` (ONE-SERVER.md step 7) | a take of several gigabytes reaches the videos folder with the app closed, survives a lost network, and reads "Phone and server" |
| 8 | **Develop on my server.** Settings → Develop: on this phone, on my server, or ask; progress; Save to Photos from the server's `developed-full.mov` (ONE-SERVER.md step 8) | the full-size take comes back to the phone, sorted next to its mosaic on the server |
| 9 | **Tidy.** The imported targets in Swift 6; one style file | no target in Swift 5 mode, and nothing refers to OpenGateLab or NLEKit but history |
| 10 | **The video editor.** Native, on the web's operations and math (ONE-SERVER.md step 9): browse, import, the storyline, trims, playback in extended dynamic range, grading with Tonalité's controls | a cut made on the phone from takes recorded in the app, whose render matches the server's export within the bounds |
| 11 | **Photo mode.** CAPTURE.md's "Pictures": a RAW from the camera into the photo editor | a photo taken in Tonalité opens in its editor, and its develop agrees with the server's |
| 12 | **Release.** The camera, microphone and network purposes reviewed for the App Store; the privacy label (nothing leaves the phone until a server is paired); the app's size with the kernels; TestFlight from a release tag | the owner records, edits and uploads with the TestFlight build |

Steps 1 to 5 can be built beside ONE-SERVER.md's steps 1 to 5. Step 7 needs a deployed server with the devices
module (tonality-editor #37 and #38 are merged; deploying them is the owner's).

## Risks

- **The App Store app grows.** A camera and 27,000 lines of generated Metal. The lab stays out of it, and the kernels
  are compiled when first used.
- **Two rendering rules in one app.** Clear while they stay in separate targets (`Render` hand-written with
  references; `MetalKernels` generated), and held together by the parity checks. Step 5b's test settles the long term.
- **Swift 5 code in a Swift 6 package.** Strict concurrency is off in the imported targets until step 9. Nothing new
  depends on their types being `Sendable`.
- **A lab others build.** Strangers will sign and run it. It must say plainly what it records, and where it puts
  results. A plan never sends anything off the phone unless the person shares it.

## Decided by the owner (2026-12-12)

| # | Question | The owner's answer |
|---|---|---|
| 1 | Where the lab lives | **A separate test app**, whose parts are explained and maintained here, so anyone can build their own signed copy for testing; what they develop goes upstream into the app |
| 2 | The first screen | **The recent images, with a camera button at the bottom right**; the camera has a photo mode and a video mode, video the more developed today |
| 4 | The app's name | **Tonalité** |
| 5 | The video editor | **Built natively for iPhone, as the photo editor is, with the same math and operations as the web's.** The two must agree on colour and on the renders |
| 6 | tonality-nle's history | **Brought in**, a piece per pull request, as on the server |
| 3 | The photo develop: hand-written Metal, or kernels generated from Tonalité's WGSL? | **Tested first**: whether generated kernels are as reliable and fast on the iPhone as hand-written Metal ("Generated against hand-written", step 5b) |

