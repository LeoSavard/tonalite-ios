# The phone's heavy work, on your server

*Written 2026-12-14, for updating the app. It follows the server: tonality-editor's docs/VIDEO.md ("Running the
phone's compute here") and docs/DEVICES.md. The server's pull requests: #45 (module `video`, the clip) and #46 (the
phone's video routes), not merged yet. Nothing here is built in the app yet.*

The owner's rule (2026-12-14): whatever the phone does, the server does the same or more, and any compute the phone
does can be sent to the server. The app stays complete on its own (DESIGN.md, "Your own server"): the server is
offered only where its capabilities say it can do the work, and only once the person has paired one.

## What the server takes today

A clip's render: a film of a take the phone sent, rendered through the clip's own edit (its grade, its sound's level
and mute, its length, a quarter turn) into a 10-bit HLG movie (AV1 in MP4, with AAC sound) at the take's size.

All the routes are under the devices prefix, with the phone's token (`Authorization: Bearer …`), as `Server`'s
`ServerClient` already sends it. They need the server's modules `devices` and `video`.

| Method | Path | What |
|---|---|---|
| GET | `/api/device/video/clips?day=…&take=…` | The take's films as clips. Each is the server's `Clip` (`key`, `name`, `duration`, `size`, `colour`, …) with `file`, its name in the take. A take's packed mosaic is not listed: it is not a clip until it is developed |
| POST | `/api/device/video/clips/render` | `{ day, take, file, edit }`, or `{ key, edit }` with a key from the list: `202` with `{ jobId, file }`. `404` for a film the server hasn't got; `422` for an edit it can't render (below) |
| GET | `/api/device/video/jobs/{id}` | The job: `state` is `queued`, `running`, `done` or `failed`. While it runs, `stage` and `done` (0…1). When done, `file`, `bytes`, `width`, `height`. When failed, `error`, a sentence to show |
| GET | `/api/device/video/jobs/{id}/file` | The movie, served by ranges, as an attachment named `file` |

`day` and `take` are those the phone sent the take's files with (`Footage.swift`, `FootagePath`): `day` is
`yyyy-mm-dd`, and `take` is the take's folder as the phone names it. The server keeps a job's result in its own cache,
not in the videos folder. A film copied into another of the server's video folders is the same clip,
found by its content, so `day`, `take` and `file` always name it.

### Capabilities

`GET /api/device/capabilities` gains `video`, missing from a server older than #46 and `null` on a server built
without module `video`:

```json
"video": { "render": true, "develop": false, "steady": false, "timelines": false, "formats": false }
```

Each is `true` only where the server does that work. `Capabilities` (`Server/Server.swift`) needs the field:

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

### In the app

For a clip of a take the server has (the take's page shows it checked, `FootageQueue`), when `video.render` is true:

1. In the clip editor, offer *Render on your server* beside the phone's own export (`Export/VideoGrade.swift`).
2. `GET …/clips?day&take` once, to find the clip's `file`. Then `POST …/clips/render` with the edit translated.
3. Poll `GET …/jobs/{id}` (every two seconds is plenty) and show `done` as the progress.
4. Download `…/jobs/{id}/file` with a background `URLSession` download task, so it goes on while the app is
   suspended. A local notification says it is back. Then hand it to Save to, as an export.

A film brought in from Photos or Files isn't on the server: it stays on the phone, or is sent first as footage.

## The heavy work with no route yet

What the phone computes that the server can't yet take. Each has a planned route, so the app can be ready for it.

| The phone's work | Where | The server's route, planned | The server's step |
|---|---|---|---|
| **Developing a take**: `.mosaic` → `developed.mov`, full or half size | `DevelopQueue` (`TakesView.swift`, "Develop this take") | `POST /api/device/video/takes/develop`, `{ day, take, size: "full" \| "half" }`: a job; the developed take filed beside its mosaic, and the result offered at `…/jobs/{id}/file`. Capability `video.develop` | VIDEO.md step 4: tonality-nle's `nle-develop`, which runs the phone's own WGSL |
| **Steadying**: by the picture (shifts by phase correlation), and by the phone's motion (homographies from `motion.csv`, `frames.csv`, `stats.json`) | `Export/SteadyAnalysis.swift`, `Cut/MotionSteadying.swift` | `POST /api/device/video/clips/steady`: the clip's `Steadying` measured there, returned as the phone keeps it; then `steady` rendered in a clip's render. Capability `video.steady` | VIDEO.md step 7, module `video-steady` |
| **A timeline's export**: the storyline, each clip through its edit | `Export/StorylineComposition.swift`, `VideoEditor.swift` | `POST /api/device/video/timelines/export`: a project as the phone keeps it (`Cut/Project.swift`), with its clips' edits. Capability `video.timelines` | VIDEO.md step 6, module `video-editor` |
| **HEVC and other formats** of an export | `Export/Exporter.swift` | A clip's render and a timeline's export take a format. Capability `video.formats` | VIDEO.md step 8, module `video-formats` |
| **Model masks**: the sky for any camera, hair, depth, skin, hair and clothes | `Masks/SkyMatte.swift` (an iPhone photo's own mattes); Vision | Claims, uploads and masks (DESIGN.md, "Helper mode") | DEVICES.md step 2 |
| **Full-resolution exports and batches** of a photo | `Export/Exporter.swift`, `ExportSheet.swift` | Exports from an edit, then batches | DEVICES.md step 3 |
| **Merges and panoramas** | `Stitch` (`Stitcher.swift`, `Merge.swift`), `PhotoMerge/PhotoMerge.swift` | Merges, once the server's editor has them; the test set `TestSets/pano-trees` checks the two against each other | DEVICES.md step 5 |
| **Photo mode's shots**: DNGs with the LiDAR's depth | `Capture/StillCamera.swift`, `Still/ShotWriter.swift` | None planned: where photos go on the server is the owner's call (PORT.md, "Missing: sending shots to the server") | — |

The live preview, the histogram, the loupe, Vision's masks and Match the camera stay on the phone (DESIGN.md).
