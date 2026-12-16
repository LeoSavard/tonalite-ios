# The iPhone app: the camera and the editor as one

*Imported 2026-12-16 from Tonalité NLE (archived), with its history: the plan that made OpenGateLab the iPhone app.
Since then the two iPhone apps became one (docs/ONE-APP.md), and OpenGateLab is Tonalité Lab (docs/LAB.md); read it
as the record of what the owner decided, which ONE-APP.md carries forward. Paths in it are tonality-nle's.*

*Part of Tonalité NLE, by LeoSavard on GitHub. Planned 2026-12-12 at the owner's word: the capture module and the
editor become one app, and the app reaches the owner's own computer for its compute, as Tonalité for iPhone does.
Not built yet. The owner answered its questions the same day ("Decided by the owner", at the end).*

[PLAN.md](NLE-PLAN.md) §5 says why the app is native and what it does. [CAPTURE.md](https://github.com/LeoSavard/tonality-editor/blob/video-research/docs/CAPTURE.md) is the capture module.
This page is how the two become one app, and how that app talks to the owner's server: what is shared, what is new,
and the steps, in order.

## What the owner asked for

- **One unit.** The camera and the editor are one app. A take recorded on the phone is a clip in the editor, with no
  export and no import between them.
- **The computer's compute, directly.** The app pairs with the owner's server as Tonalité for iPhone does, and the
  heavy work (the full develop, proxies, exports) runs on the server's GPU instead of the phone's.
- **Footage into a videos folder on the server.** Done on the server's side: Tonalité's
  [pull request #38](https://github.com/LeoSavard/tonality-editor/pull/38), on top of the devices module,
  [pull request #37](https://github.com/LeoSavard/tonality-editor/pull/37).

## The shape

```
OpenGateLab, becoming the app                               the owner's server
  Camera ── NLECapture (the recorder, the camera screen)
  Takes ─── the develop on the phone, the upload queue      Tonalité (tonality-editor), module devices
  Edit ──── the editor (phase 3)                              /api/device/pair, capabilities
  Server ── NLEServer: pairing, the token, uploads ───────▶   /api/device/footage/…  → <videos>/<yyyy>/<day>/<take>/
  Lab ───── the plans, the autopilot, the measurements                                    │ ▲ developed-full.mov,
            (behind a setting)                              nle serve (this project)      ▼ │ beside the mosaic
                └──────── the same token ─────────────────▶   the videos folder as a footage root:
                                                              takes as clips, the develop on the GPU,
                                                              proxies, exports
```

| Piece | Where | What it does |
|---|---|---|
| `NLECapture` | `ios/NLEKit` (exists) | the recorder, the take folders, the develop on the phone; the camera and Develop screens once CAPTURE.md's step 4 is done |
| `NLEServer` | `ios/NLEKit`, new | pairing, the token in the Keychain, the server's capabilities, the upload queue, the server's take status. Plain Foundation, so it tests on Linux and on the Mac |
| The app | `ios/OpenGateLab` (exists), becoming it | Camera, Takes, Edit, Server, and the Lab behind a setting. It keeps its bundle ID and its signing, so no new app is needed on the phone. The name is still open (HANDOFF, item 9) |
| Tonalité's devices module | tonality-editor, #37 and #38 | the pairing, the device tokens, the videos folder |
| `nle serve` | `crates/nle` (exists, prototype) | reads the videos folder; develops, proxies and exports takes |

## One app, two halves

The camera and the editor share the app's tabs, its settings and its take list. What makes them one is the take:

- **A take is a clip from the moment it stops.** The editor lists the phone's takes beside the server's clips. Before
  it is developed, it is shown through the half-size develop (the live one, if it was recorded, or one made on
  demand), as the server shows a take not developed yet as a `mosaic`.
- **The take's key is the same on both sides.** The server keys a clip by its content (PLAN.md, HANDOFF: size and its
  first and last 4 MiB). The phone keys the take's `mosaic.mov` the same way when it stops, so a cut made on the
  phone before the upload finishes needs no relinking when the server's copy lands (PLAN.md §5.3, "same key, nothing
  to relink").
- **From the editor to the camera and back.** A button in the editor opens the camera; a take recorded from there is
  added at the playhead. The camera screen is the one built in OpenGateLab (the two-tap panels, the monitoring view,
  the level meter, the final look), moved into `NLECapture`.
- **The lab, inside the app.** OpenGateLab becomes the app (the owner's choice), so the lab is a part of it: plans,
  the autopilot, sweeps, the format survey, the encoder test, the event log and the settings that exist only for
  tests, under Settings → Lab, off by default. The launch arguments the plans use go on working. The rest of the
  app's settings are the ones a person would set: what to record, the rates, where takes go, the server, when to
  upload. The lab's code stays out of `NLECapture` and `NLEServer`, as CAPTURE.md's rules say.

## The server connection

Modelled on Tonalité for iPhone's (`tonalite-ios`: `Packages/TonaliteKit/Sources/Server/Server.swift` and its
DESIGN.md, "Your own server"), which the owner wrote under Apache-2.0. `NLEServer` starts as a copy of that file,
credited to it, rather than a dependency on a package that isn't released; once both apps are stable, they share one
package (PLAN.md §5.4).

**Pairing.**

1. In Tonalité, Settings → Devices makes a pairing code (128 bits, once, ten minutes), shown as a QR code holding a
   `tonalite://pair?server=…&code=…` link.
2. In the app, Server → Pair scans it with the app's own scanner, or takes the address and the code typed. The app
   doesn't register the `tonalite://` scheme: Tonalité for iPhone does, and iOS would choose between the two apps at
   random.
3. `POST /api/device/pair` trades the code for a token of the phone's own. The token goes into the Keychain
   (this device only, after first unlock, so background uploads can read it), never into settings or a log.
4. `GET /api/device/capabilities` says what the server offers. Its `footage` entry says whether it takes footage, the
   largest file and the piece size; the app hides the upload where it says no.

HTTPS only, as the server requires; plain HTTP to the Mac's own address for development. The address is the same at
home and away when the server is reached through `tailscale serve` or a proxy (Tonalité's INSTALL.md lists both).

**One token for both servers.** `nle serve` doesn't pair phones or keep tokens. When the phone calls it, it asks
Tonalité who the token belongs to (`GET /api/device/capabilities` with the phone's token), keeps the answer for a
minute, and runs the request as that device. One pairing, one place to remove a phone, one prefix for the proxy to let
through, and Tonalité stays a photo editor that knows nothing of video. A small `GET /api/device/self` in Tonalité
would make the check cheaper; it is not needed to start.

## Uploads

The server's side is #38: a take's files are sent one by one, each in pieces at `Upload-Offset`, checked against the
file's SHA-256, and filed as `<videos>/<yyyy>/<yyyy-mm-dd>/<take>/<name>`.

| Step | What the app does |
|---|---|
| When a take stops | hashes each file (SHA-256) in the background and queues the take |
| `POST /api/device/footage/uploads` | for each file: the take's name, the day, the file's name, size and hash. The answer says new, resumed (and from where), or already done |
| `PATCH …/uploads/{id}` | the pieces, through a background `URLSession`, so they go on with the app closed (PLAN.md §10, spike 0e). A background session sends from files, so the queue cuts the next few pieces into temporary files and deletes each once sent |
| A 409 | the server says where the file stands; the queue carries on from there |
| A 422 | the file arrived damaged and was thrown away; it is sent again, once |
| `GET /api/device/footage/take` | when the last file is in: the take's files and sizes on the server, compared with the phone's. Then the take is marked **on the server** |

**What goes.** The take folder's capture-stage files: `mosaic.mov`, `mosaic.json`, `mosaic-frames.jsonl`,
`motion.csv`, `frames.csv`, `stats.json`, `settings.json`, and the depth files where recorded. `ref/` and
`developed-half.mov` only when asked; the phone's `developed.mov` never, since the server develops its own from the
mosaic.
`mosaic.json` goes first, so the server can tell what is coming.

**When.** Settings → Server: upload on Wi-Fi only (the default, the owner's choice), or on any network; only on the
charger, or always. A take of 3 GB a minute doesn't go over a mobile network unless asked.

**Where each file is, at a glance** (the owner's ask). Every take in the Takes list, and every file when a take is
opened, shows where it exists:

| Mark | Means |
|---|---|
| Phone | on the phone only: not sent yet, or not meant to be (the phone's own develop) |
| Sending, 40 % | on its way; the part on the server counts as nowhere until the file is checked |
| Phone and server | on both, the server's copy checked against the phone's SHA-256 |
| Server | on the server only: freed from the phone, or made there (`developed-full.mov`) |

A take's own mark is its files' together: "Phone and server" only when every file that goes is on both. The marks
come from `GET /api/device/footage/take`, read when the Takes list opens and after each upload, so a file removed on
the server shows as "Phone" again. The same marks are in the editor's library.

**Freeing the phone.** The phone keeps its copy until the person frees it (the owner's choice): "Free up space" in
the Takes list offers only the takes marked "Phone and server", and says how much each frees. The app never removes a
take by itself.

## The computer's compute

What the server does with a take once it has it, in the order it would be built:

| | Where it runs | What the app shows |
|---|---|---|
| **Read the take** | `nle serve` with the videos folder as a root. The core already lists a take folder as one clip (CAPTURE.md, "On the server") | the take marked on the server, in the editor's library |
| **The full develop** | `nle serve`, feature `capture`, calling the crate behind `nle-develop`: the same WGSL on the server's GPU. The result is written **beside the mosaic**, as `developed-full.mov` in the take's folder (the owner's choice: they sort by date taken) | Develop → On my server: queued, its progress (SSE), done; then `developed-full.mov` marked "Server" |
| **Proxies** | as for any clip (PLAN.md §4.8), from the developed take | the editor plays the server's proxy; the phone keeps its own copy only if pinned |
| **Exports** | the render worker (phase 4), from the mosaic developed again at full quality | the export's progress, then the file in the outbox, Photos, or Immich |
| **The developed take back to the phone** | a download of the server's `developed-full.mov` into the take folder, or straight into Photos | Develop → On my server → Save to Photos |

**Beside the mosaic, and sorted with it.** The developed movie carries the take's date taken (QuickTime's
`com.apple.quicktime.creationdate`, from the mosaic's), and its file's modification time is the mosaic's, so it sorts
next to its mosaic in a file browser, in Immich and in Photos. It is written under a temporary name and renamed when
whole, so nothing reads half a movie. `nle serve` writes only its own files into the videos folder, never touches the
phone's, and never writes into a footage root other than the videos folder. Tonalité's intake files only what the
phone sends, so the two never write the same name.
The core lists a take as one clip through its `developed.mov`; it learns `developed-full.mov` as the same take's
developed picture, so the two never show as two clips.

**The develop's choice.** Each take is developed on the phone (half size, live or after the take) or on the server
(full size, demosaiced). Settings → Develop: on this phone, on my server, or ask. With no server paired, everything
stays on the phone, as today.

**Another computer.** The owner has a Mac as well as the server. A workstation could develop takes for the server
(a worker taking jobs from `nle serve`), but that is a step of its own, after the server's own GPU works.

## Steps

| # | Step | Done when |
|---|---|---|
| 1 | This plan | the owner has read it and answered the questions below |
| 2 | Tonalité's devices module and the footage intake: #37 and #38, opened 2026-12-12 | merged into Tonalité's main |
| 3 | The recorder and the camera screen into `NLECapture` (CAPTURE.md, step 4); the lab's screens behind Settings → Lab. **Written 2026-12-12**: moved, not yet split (CAPTURE.md, "The recorder") | the app opens on the camera and Takes; the plans run on the phone as before |
| 4 | `NLEServer`: pairing, the Keychain, capabilities; Your server → Scan the server's code. **Written 2026-12-12**; its requests tested against a stand-in server | the phone pairs with the server and shows its capabilities |
| 5 | The upload queue, in the background, with the marks of where each file is, and "Free up space" | a take of several gigabytes reaches the videos folder with the app closed, survives a lost network, and is marked "Phone and server" |
| 6 | `nle serve`: the videos folder as a root, the token checked with Tonalité, the take's status for the phone | a take uploaded from the phone plays in `nle serve`'s page |
| 7 | The develop on the server (CAPTURE.md, step 6: feature `capture`), `developed-full.mov` beside the mosaic, with progress for the phone | Develop → On my server gives the full-size take back, sorted next to its mosaic |
| 8 | The app's name, icon and first screen (the Edit tab comes with phase 3, PLAN.md §10) | the owner uses it to record, develop and upload |
| 9 | The editor in the app (phase 3) | a cut made on the phone from takes recorded in the app |

Steps 3 to 5 need the phone; 6 and 7 need the server. 4 and 6 can be built side by side.

## Decided by the owner (2026-12-12)

| # | Question | The owner's answer |
|---|---|---|
| 1 | A new app, or OpenGateLab turned into it? | **OpenGateLab becomes the app**, with the lab inside it |
| 2 | One token for both servers? | **Yes:** `nle serve` checks the phone's token with Tonalité |
| 3 | What uploads, and when? | **The capture-stage files, on Wi-Fi only by default** |
| 4 | The phone's copy? | **Kept until the person frees it, and it must be obvious which files exist in the two places** ("Where each file is, at a glance") |
| 5 | Where the server's developed take goes? | **Beside the mosaic in the videos folder**, since the owner sorts by date taken |
