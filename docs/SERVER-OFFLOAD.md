# The phone's heavy work, on your server

*Written 2026-12-14, for updating the app. It follows the server: tonality-editor's docs/VIDEO.md ("Running the
phone's compute here") and docs/DEVICES.md. The server's pull requests: #45 (module `video`, the clip), #46 (the
phone's video routes) and #47 (a take's develop), not merged yet. Nothing here is built in the app yet.*

The owner's rule (2026-12-14): whatever the phone does, the server does the same or more, and any compute the phone
does can be sent to the server. The app stays complete on its own (DESIGN.md, "Your own server"): the server is
offered only where its capabilities say it can do the work, and only once the person has paired one.

## What the server takes today

A take's develop: the take's mosaic, sent as footage, developed on the server beside it at full or half size (#47).

A clip's render: a film of a take the phone sent, rendered through the clip's own edit (its grade, its sound's level
and mute, its length, a quarter turn) into a 10-bit HLG movie (AV1 in MP4, with AAC sound) at the take's size.

All the routes are under the devices prefix, with the phone's token (`Authorization: Bearer …`), as `Server`'s
`ServerClient` already sends it. They need the server's modules `devices` and `video`.

| Method | Path | What |
|---|---|---|
| GET | `/api/device/video/clips?day=…&take=…` | The take's films as clips. Each is the server's `Clip` (`key`, `name`, `duration`, `size`, `colour`, …) with `file`, its name in the take. A take's packed mosaic is not listed: it is not a clip until it is developed |
| POST | `/api/device/video/clips/render` | `{ day, take, file, edit }`, or `{ key, edit }` with a key from the list: `202` with `{ jobId, file }`. `404` for a film the server hasn't got; `422` for an edit it can't render (below) |
| POST | `/api/device/video/takes/develop` | `{ day, take, size: "full" \| "half", force }`: the take developed beside its mosaic. `202` with `{ jobId, file }`; `409` while the take is being developed, or where the server can't write in its folder; `404` without a videos folder (#47) |
| GET | `/api/device/video/jobs/{id}` | The job: `state` is `queued`, `running`, `done` or `failed`. While it runs, `stage` and `done` (0…1). When done, `file`, `bytes`, `width`, `height`, and for a develop `key`, the clip it made. When failed, `error`, a sentence to show |
| GET | `/api/device/video/jobs/{id}/file` | The movie or the developed film, served by ranges, as an attachment named `file` |

`day` and `take` are those the phone sent the take's files with (`Footage.swift`, `FootagePath`): `day` is
`yyyy-mm-dd`, and `take` is the take's folder as the phone names it. The server keeps a render's result in its own cache,
not in the videos folder; a develop's film is filed in the take, beside its mosaic. A film copied into another of the server's video folders is the same clip,
found by its content, so `day`, `take` and `file` always name it.

### Capabilities

`GET /api/device/capabilities` gains `video`, missing from a server older than #46 and `null` on a server built
without module `video`:

```json
"video": { "render": true, "develop": true, "steady": false, "timelines": false, "formats": false }
```

Each is `true` only where the server does that work (`develop` from #47). `Capabilities` (`Server/Server.swift`) needs the field:

```swift
/// The video work the server takes (tonality-editor's docs/VIDEO.md); missing from a server older than its #46.
public let video: Video?

public struct Video: Codable, Equatable, Sendable {
    public let render: Bool
    public let develop: Bool
    public let steady: Bool
    public let timelines: Bool
    public let formats: Bool
}
```

### The edit the server takes

The server reads its own `ClipEdit` (tonality-video's `edit.rs`), in camelCase. A field left out is the edit's
identity:

| Server | The phone's (`Cut/ClipEdit.swift`) | How |
|---|---|---|
| `grade` | `grade` (`EditRecipe`) | Tonalité's own `EditParams`, as a photo's sidecar holds it. It is translated from the recipe field by field (DESIGN.md: process 2 is Tonalité's develop math). `null` is the clip as it came |
| `volumeDb` | `volume_db` | The same, −40…+12 dB |
| `muted` | `muted` | The same |
| `inS`, `outS` | — (a storyline item's in and out) | Seconds into the clip. Left out, the whole clip |
| `turns` | — | Quarter turns clockwise, 0…3, on top of the film's own rotation. 0 for a take as recorded |
| `steady` | `steady` | Not rendered yet. An edit with one is refused (`422`) until `video.steady` is true, never rendered unsteadied |
| — | `grade_from` | The phone's still, kept on the phone. Not sent: the grade is |

The server's grade has every effect a photo has except the ML modules' (a model's mask, depth, haze): a grade with
one fails its job, and the error names what it needs. The phone has none of those in a grade today.

**Still to write in the app:** the translation of `EditRecipe` into `EditParams`. The masks and exports of the
photo side need it too (DESIGN.md, "Helper mode"), so it belongs in `Server`, tested on Linux against the server's
sidecars.

### In the app (built 2026-12-14)

For a clip of a take the server has (every file of it checked, `TakesModel.onServer`), when `video.render` is true:

1. The clip editor's **Your server** section offers *Render on your server* (`ClipEditor.swift`). Only for a film
   the server developed itself (`developed.mp4` or `.mov`, `developed-half.mp4` or `.mov`, brought back by the
   develop below and kept as `developed-server.mov` and the like, `TakesModel.localName(forServerFile:)`): the
   phone's own `developed.mov` never goes to the server, so for it the section says to develop there first.
2. `POST …/clips/render` with `{ day, take, file, edit }`, the edit as `ServerClipEdit` (TonaliteKit's
   `Server/Video.swift`): the grade translated (`ServerEdit`, below), the level and mute. The clip is named by its
   file in the take, so `GET …/clips` isn't needed. A steadying goes with the edit field for field (the owner's
   server has `video-steady` since 2026-12-14); on a server without it the button is off, and the section says why
   (`ServerClipEdit.notYet`).
3. `ServerJobs` (`App/Tonalite/ServerJobs.swift`) polls `GET …/jobs/{id}` every two seconds and shows `stage` and
   `done`; a server unreachable five times in a row fails the job.
4. The film is downloaded from `…/jobs/{id}/file` by a background `URLSession` (`com.leosavard.tonalite.server-jobs`),
   which goes on while the app is suspended; `AppDelegate` takes the session's events when iOS wakes the app for
   them, and the job's destination is kept in the defaults so a relaunched app still files it. A notification says it
   is back. It lands in the timelines' Exports as `<clip>-server-<time>.mp4`, listed with the phone's own exports.

A film brought in from Photos or Files isn't on the server: it stays on the phone, or is sent first as footage.

**The translation** (`Server/EditTranslation.swift`): `ServerEdit` keeps the server's edit as a JSON tree, reads
the phone's recipe out of it as the web's sliders read it (`edit-view.ts`: Whites from `tone.whiteEv` about 3.63,
Blacks from `tone.blackEv` about −8, Contrast from the slope) and writes the recipe back into it, so a field the
phone doesn't know (a lens, a mask, a newer server's) stays as it was. `missing` names what the phone can't render
of an edit, for the incomplete-edit panel to come (PARITY.md). Tested on Linux (`ServerTests`).

**The codec** (tonality-editor #53, module `video-formats`, on the owner's server since 2026-12-14): capabilities'
`video.codecs` lists `av1` and `hevc`; a render, a develop or an export takes `codec`, and the server's own is AV1.
The app asks for HEVC whenever the server lists it (`Capabilities.preferredCodec`, `ServerJobs.codec`): a
`hvc1` Main 10 HLG QuickTime file every phone plays, named `developed.mov` or `developed-half.mov` there. Kept on
the phone with `-server` before the extension, so the server's `developed.mov` never replaces the phone's own.

**Against a real server** (`Tests/ServerTests/LiveServerTests.swift`): with `TONALITE_LIVE_DEVICE` (the device's
`{deviceId, token}` file), `TONALITE_LIVE_SERVER` and `TONALITE_LIVE_TAKE` set, one test sends a take as footage,
develops it at half size, renders a clip with a translated edit and a steadying, and brings both films back. Skipped
when the variables are unset. Passed on 2026-12-14 against the owner's server: a 160 MB mosaic sent in 17 s,
developed in 629 s, rendered in 53 s.

### Developing a take on the server

When `video.develop` is true and the take's mosaic is on the server (checked, `FootageQueue`), the take's page offers
*Develop on your server* (built 2026-12-14: `TakeView.serverDevelop`, `ServerJobs.develop`; Settings → Camera →
Develop chooses where *Develop this take* runs: on this iPhone, on your server, or asked each time; the size is the
one chosen for the phone's develop, full or half). The film comes back beside the mosaic and is listed with the
phone's, marked "from your server", with Play, Share and Save to Photos; a server film is also a clip for the
timelines and the clip editor:

1. `POST …/takes/develop` with the take's `day` and `take` and the size. `force: true` develops again over the film
   there; without it, a take developed before answers at once with that film.
2. Poll the job as a render's. Done, it names `file` and `key`.
3. Either render on the server straight away (`POST …/clips/render` with `{ key, edit }`, no download), or download
   `…/jobs/{id}/file` to grade on the phone.

What differs from the phone's develop:

- **The file**: `developed.mp4` at full size, `developed-half.mp4` at half, 10-bit HLG (BT.2020) **AV1** in MP4, not
  the phone's HEVC `developed.mov`: the server's ffmpeg has no HEVC encoder (HEVC comes with its `video-formats`).
  Phones from the A17 Pro on decode AV1 in hardware; on older ones the app should render on the server rather than
  download. `TakesView` should list `developed.mp4` as a developed take as it does
  `developed.mov`. The mosaic is never touched; the phone's own `developed.mov`, if it sent one, is left as it is.
- **Full size** on the server demosaics with Tonalité's own passes (as a photo's RAW), not the phone's tile kernels.
- **The take's sound** is copied, or re-encoded to AAC where an MP4 can't carry it.

### A defect in the phone's full-size develop

Porting the take develop to the server found that the phone's full-size kernels, `rcd_conv_tile` and
`rcd_hlg_biplanar` (made by nle-msl from tonality-editor's unmerged `perf/rcd-fill-tile`), **swap red and blue at
green sensels**. tonality-nle's own tests fail on it: a flat colour comes out 8 codes off, and full and half size of
one take differ by up to 44 codes. The packing was ruled out. The server doesn't run those kernels. The app's
full-size develop is likely to show it; the kernels need fixing (and their MSL regenerating) before the phone's full
size can be trusted.

## The heavy work with no route yet

What the phone computes that the server can't yet take. Each has a planned route, so the app can be ready for it.

| The phone's work | Where | The server's route, planned | The server's step |
|---|---|---|---|
| **Steadying**: by the picture (shifts by phase correlation), and by the phone's motion (homographies from `motion.csv`, `frames.csv`, `stats.json`) | `Export/SteadyAnalysis.swift`, `Cut/MotionSteadying.swift` | `POST /api/device/video/clips/steady`: the clip's `Steadying` measured there, returned as the phone keeps it; then `steady` rendered in a clip's render. Capability `video.steady` | VIDEO.md step 7, module `video-steady` |
| **A timeline's export**: the storyline, each clip through its edit | `Export/StorylineComposition.swift`, `VideoEditor.swift` | `POST /api/device/video/timelines/export`: a project as the phone keeps it (`Cut/Project.swift`), with its clips' edits. Capability `video.timelines` | VIDEO.md step 6, module `video-editor` |
| **HEVC and other formats** of an export | `Export/Exporter.swift` | A clip's render and a timeline's export take a format. Capability `video.formats` | VIDEO.md step 8, module `video-formats` |
| **Model masks**: the sky for any camera, hair, depth, skin, hair and clothes | `Masks/SkyMatte.swift` (an iPhone photo's own mattes); Vision | Claims, uploads and masks (DESIGN.md, "Helper mode") | DEVICES.md step 2 |
| **Full-resolution exports and batches** of a photo | `Export/Exporter.swift`, `ExportSheet.swift` | Exports from an edit, then batches | DEVICES.md step 3 |
| **Merges and panoramas** | `Stitch` (`Stitcher.swift`, `Merge.swift`), `PhotoMerge/PhotoMerge.swift` | Merges, once the server's editor has them; the test set `TestSets/pano-trees` checks the two against each other | DEVICES.md step 5 |
| **Photo mode's shots**: DNGs with the LiDAR's depth | `Capture/StillCamera.swift`, `Still/ShotWriter.swift` | None planned: where photos go on the server is the owner's call (PORT.md, "Missing: sending shots to the server") | — |

The live preview, the histogram, the loupe, Vision's masks and Match the camera stay on the phone (DESIGN.md).
