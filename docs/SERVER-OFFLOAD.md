# The phone's heavy work, on your server

*Written 2026-12-14, for updating the app. It follows the server: tonality-editor's docs/VIDEO.md ("Running the
phone's compute here") and docs/DEVICES.md. The server's pull requests: #45 (module `video`, the clip), #46 (the
phone's video routes), #47 (a take's develop) and #50 (timelines, module `video-editor`), not all merged yet. Nothing here is built in the app yet.*

The owner's rule (2026-12-14): whatever the phone does, the server does the same or more, and any compute the phone
does can be sent to the server. The app stays complete on its own (DESIGN.md, "Your own server"): the server is
offered only where its capabilities say it can do the work, and only once the person has paired one.

## What the server takes today

A take's develop: the take's mosaic, sent as footage, developed on the server beside it at full or half size (#47).

A timeline's export: the phone's project, each clip with its own edit, exported into one movie (#50, module
`video-editor`).

Steadying: a clip's shaking measured on the server, by the take's motion or by the picture, and returned as the phone
keeps it (#52, module `video-steady`); a render or an export through an edit with it, steadied.

A clip's render: a film of a take the phone sent, rendered through the clip's own edit (its grade, its sound's level
and mute, its length, a quarter turn) into a 10-bit HLG movie (AV1 in MP4, with AAC sound) at the take's size.

Formats: with module `video-formats` (#53), any of the above in **HEVC** (10-bit Main 10, HLG, `hvc1`, in a QuickTime
movie, as AVFoundation writes), encoded on the server's GPU; and **Apple Log** and **Apple Log 2** footage rendered
(graded from scene light; Apple Wide Gamut taken to Rec. 2020), where a server without the module refuses it.

All the routes are under the devices prefix, with the phone's token (`Authorization: Bearer …`), as `Server`'s
`ServerClient` already sends it. They need the server's modules `devices` and `video`.

| Method | Path | What |
|---|---|---|
| GET | `/api/device/video/clips?day=…&take=…` | The take's films as clips. Each is the server's `Clip` (`key`, `name`, `duration`, `size`, `colour`, …) with `file`, its name in the take. A take's packed mosaic is not listed: it is not a clip until it is developed |
| POST | `/api/device/video/clips/render` | `{ day, take, file, edit, codec }`, or `{ key, edit, codec }` with a key from the list: `202` with `{ jobId, file }`. `codec` is `"av1"` (the default) or `"hevc"` (#53). `404` for a film the server hasn't got; `422` for an edit or footage it can't render (below); `409` for HEVC where `codecs` hasn't it |
| POST | `/api/device/video/takes/develop` | `{ day, take, size: "full" \| "half", force, codec }`: the take developed beside its mosaic, into `developed.mp4` (AV1) or, with `codec: "hevc"`, `developed.mov` as the phone writes it (`-half` at half size). `202` with `{ jobId, file }`; `409` while the take is being developed, where the server can't write in its folder, or for HEVC where `codecs` hasn't it; `404` without a videos folder (#47) |
| POST | `/api/device/video/timelines/export` | `{ project, edits, codec }` (`codec` as a render's, #53): `project` is the phone's `Project` as `ProjectStore` writes it, its items' `grade` translated into `EditParams`; `edits` is each clip's `ClipEdit` by key, as a render's `edit` (a `steady` refused, `422`, on a server without `video-steady`). `202` with `{ jobId, file }`; `404` for a clip the server hasn't got (#50) |
| POST | `/api/device/video/clips/steady` | `{ day, take, file }` or `{ key }`, with `budget` if it likes (the most the picture may be enlarged, 0.02…0.2, 0.1 where none), and `steady`, a steadying the server made before, to fit again to a new budget without reading the film: the clip's steadying measured on the server. `202` with `{ jobId }`; `404` for a film the server hasn't got. Done, the job's poll has `steady` (#52) |
| GET | `/api/device/video/jobs/{id}` | The job: `state` is `queued`, `running`, `done` or `failed`. While it runs, `stage` and `done` (0…1). When done, `file`, `bytes`, `width`, `height`, for a develop `key`, the clip it made, and for a steadying `steady`. When failed, `error`, a sentence to show |
| GET | `/api/device/video/jobs/{id}/file` | The movie or the developed film, served by ranges, as an attachment named `file` |

`day` and `take` are those the phone sent the take's files with (`Footage.swift`, `FootagePath`): `day` is
`yyyy-mm-dd`, and `take` is the take's folder as the phone names it. The server keeps a render's result in its own cache,
not in the videos folder; a develop's film is filed in the take, beside its mosaic. A film copied into another of the server's video folders is the same clip,
found by its content, so `day`, `take` and `file` always name it.

### Library mode (live on the server 2026-12-15, tonality-editor `video-prores-raw` at a0f006c; the phone's photo half built)

The owner's ask: the phone edits on proxies of files that are on the server. The phone calls these, under the
device prefix and a `library` grant the server's Settings → Devices gives a device (`PUT /api/devices/{id}/grants
{library}`; off by default, every route below answers 403 without it); each is the web's own handler run as the
device's person. The server's table: its docs/DEVICES.md, "Library mode's routes".

| Method | Route | What it is |
|---|---|---|
| GET | `/api/device/library/folders` | The roots: `[{index, name}]` (the web's `/api/folders`) |
| GET | `/api/device/library/folders/{root}/list?dir=…` | A folder: `{root, dir, folders, files[{name, size, modified, edited}], truncated}` |
| POST | `/api/device/library/folders/{root}/open` `{path}` | Opens a photo: `{key}`; records it in the server's recent list |
| GET | `/api/device/library/recent` | `[{assetKey, fileName, openedAt}]` |
| GET | `/api/device/library/assets/{key}/meta` | The worker's `Meta` (`info.color`, `info.sourceKind`, `info.width`, `info.height`, `fileName`) |
| GET | `/api/device/library/assets/{key}/proxy?long_edge=N` | `application/x-tonality-rgba16f` with `X-Width`, `X-Height`, `X-Process-Version`; brotli or gzip, never zstd for the phone |
| GET | `/api/device/library/assets/{key}/thumb` | The photo as its edit renders it, small |
| GET | `/api/device/library/folders/{root}/thumb?path=…&longEdge=N` (N ≤ 256) | A tile for a file in a folder, without opening it or touching Recent (live 2026-12-15, `video-prores-raw` 2c1dc2d): JPEG, or Immich's own thumbnail (WebP or JPEG; go by the content type) for an unedited photo Immich has; the grey "Incomplete edit" SVG for an edit the server can't render. `ETag` is the photo plus its edit, `cache-control: private, no-cache`: send `If-None-Match`, an unchanged tile answers 304. The first tile of a photo the server hasn't seen costs a read of the whole file and a decode, so ask for tiles a few at a time, as they scroll into view. The web's `/api/folders/{root}/thumb` |
| GET, PUT | `/api/device/library/assets/{key}/edit` | The edit state; a save `{edit, base, checkpoint, session}` answered with the state (`forked` plus `conflict` when the base was stale and a setting was set two ways; `merged {node: <id>, from: [theirs, yours]}` after a resolve, ids throughout). Retries are idempotent (2c1dc2d): a save whose edit the head already holds adds no node and answers as the first did. The phone keeps a save the server can't be reached for and sends it again (docs/SYNC.md, step 2; `EditSaveQueue.swift`) |
| GET | `/api/device/library/assets/{key}/history` | `{head, photoHead, nodes[node + edit + exports], copies}` |
| GET | `/api/device/library/assets/{key}/masks` | The photo's masks from the server's models, made on first asking (about 10 s on the owner's server): `{available, names, faces[{score, bounds, landmarks}], airlight, madeBy, refined, refinable}`; `available: false` where the server has no models. Live 2026-12-16 (`video-prores-raw` 3e4033c, #54). **The phone uses it** for a photo opened from the server (`ServerClient.masks`, `EditorModel.askServerMasks`) |
| GET | `/api/device/library/assets/{key}/masks/{name}` | One mask: a greyscale PNG in the proxy's frame (the whole upright picture, before any crop) at **its model's own size**, not the proxy's: read it by its own width and height and sample it in fractions of the frame (`ModelMask(png:)`). Also `POST …/masks/refine` (Refine edges, not used: the owner's call) and `GET /api/device/library/models` |

The clips (module `video`), live on the server. The phone's half is built (2026-12-16, branch `server-videos`;
"In the app: your server's videos", below); the last column says what the phone uses:

| Method | Route | What it is | The phone |
|---|---|---|---|
| GET | `/api/device/library/video/library` | `{scan, known, scanning, folders[{index, name}]}`; read only, the scan's choice stays the browser's | Used: the folders, by name (`ServerClient.videoLibrary`) |
| GET | `/api/device/library/video/folders/{root}/list?dir=…` | `{folders[{name, take}], films[{name, size, clip \| null, unreadable}], pending, truncated}`; poll while `pending` > 0 | Used: a folder's page, asked again every 2 s while `pending` > 0 (`videoList`) |
| GET | `/api/device/library/video/clips?offset=&limit=&q=&make=&model=&orientation=&resolution=&rate=&length=&colour=&year=` | A page: `{clips, total, facets{tag: [[value, count]]}, known, scanning}` | Used: pages of 60, the search field as `q`, the tags chosen as their own parameters, `facets` as the tags' menus and the search's suggestions (`clips`); `scanning` is `{done, total}` or `null` |
| GET | `/api/device/library/video/clips/{key}` | `{clip, edit, grade}` | Used: when a clip is opened and each time its page loads (`clip`) |
| PUT | `/api/device/library/video/clips/{key}/edit` | The clip's edit | Used: 0.8 s after a change, the phone's edit written over the server's (`saveClip`) |
| GET | `/api/device/library/video/clips/{key}/poster` | Its poster | Used: the rows' pictures, `longEdge=320` (`poster`) |
| POST, GET | `/api/device/library/video/clips/{key}/proxy`, then `…/proxy.mp4` | The proxy made when first asked, then served by ranges with the bearer header. Today AV1 10-bit HLG at 1080p or less: **AVFoundation decodes AV1 only in hardware, iPhone 15 Pro and later**; an older phone needs an HEVC proxy, or Immich's HEVC encode (8-bit SDR, mostly 720p), which the server may adopt for some clips. Live 2026-12-15: clips Immich has play Immich's 720p encode, `POST …/proxy` answering `{state: "ready", upright: true}` at once; **`upright: true` means the stream is already upright: apply only the edit's own turns, not the clip's `upright` field**. Unedited clips' posters are Immich's thumbnails | Used: asked every second while `queued` or `making`, then `proxy.mp4` downloaded whole into the cache (`askProxy`, `proxyFileRequest`) |

Later: `POST …/loupe` for the phone's loupe at 1:1, and exports (DEVICES.md step 3).

The timelines (`…/video/timelines`, `…/{id}`, `…/history`; module `video-editor`) are live on the server and not
used by the phone yet: a timeline on the phone is the phone's own (Documents/Projects), and a server clip in it is
its preview. The still a grade is made on (`POST /api/video/clips/{key}/still`) is not among the device's routes:
the phone edits a still the server already keeps (a photo, in library mode) but can't have the server make one.

### In the app: your server's videos (built 2026-12-16)

`App/Tonalite/ServerVideos.swift`, over TonaliteKit's `Server/LibraryVideo.swift`.

1. **Videos → From your server**, shown when the capabilities have `video` and the device's grants have `library`
   (`Capabilities.hasVideoLibrary`). A server with videos and no grant for this phone shows a line instead, saying
   where to turn it on (the server's Settings → Devices). The sheet lists the folders, then the clips, the latest
   first, each with its poster, name, length, size, rate and colour; a search field; more pages as the list scrolls.
2. **A tap opens a clip**: `POST …/proxy`, asked again every second while it is queued or made (the row says so,
   with the share done); then `proxy.mp4` is **downloaded whole into the cache** (Caches/Server clips/`<key>`.mp4),
   not streamed. Why: the clip editor's player, the steadying's measure and a timeline's export all read a film from
   a file (`StorylineComposition` builds an `AVMutableComposition`, `SteadyAnalysis` and the export an
   `AVAssetReader`, which reads no film over the network), and an `AVURLAsset` takes request headers only through
   an option AVFoundation doesn't declare. A proxy is 1080p or less, so the download is short; iOS may clear the
   cache, and the clip is then opened again from the server. A proxy in AV1 on a phone without an AV1 decoder
   (before iPhone 15 Pro) is refused with a sentence saying so; Immich's encode plays everywhere.
3. **The clip joins the phone's clips** under the key `Server/<key>.mp4` and opens in the same clip editor
   (`ClipEditor.swift`): Grade, Sound, Steadying. It can go into a timeline like any clip (From your clips): the
   timeline cuts and exports **the preview**, not the original, and the clip's page says so.
4. **Its angle**: `upright: true` (Immich's encode) is shown with the edit's own `turns` only; the server's own
   proxy, as stored, with the clip's `upright` and the edit's `turns` (`ServerClipDocument.shownTurns`, the web's
   `previewTurns`; `StorylineComposition.make(turns:)`). The grade's still and the thumbnail are turned the same.
5. **Its edit is the server's**: read with `GET …/clips/{key}` when the clip's page loads, written back with
   `PUT …/edit` 0.8 s after the last change. The server's edit is kept whole (`ServerClipDocument`), the phone's
   `ClipEdit` read out of it and written over it:

| The server's | The phone's `ClipEdit` | How |
|---|---|---|
| `volumeDb`, `muted` | `volume_db`, `muted` | The same |
| `steady` | `steady` | The same shifts. Measured here on the proxy; where the proxy is upright and the stored picture isn't, turned between the two (`Steadying.turned`). The server's `budget` and `moved` stay while the steadying is the one read, and go when the phone measures its own. One by the phone's motion can't be shown on a turned proxy: kept, named |
| `grade` | `grade` | `ServerEdit` ↔ `EditRecipe`, written over the server's grade, so its fields the phone doesn't know stay. What the phone can't render of it is named |
| `still` (a photo's key) | `grade_from` = `server:<key>` | The server's still: Grade opens that photo in the photo editor in library mode, and its edit there is the grade (the answer's `grade`). The phone never writes `grade` or `still` while it is set; Clear the grade takes both away |
| `grade` without `still` | `grade_from` = `server-grade:` | Shown, untouched. Grade makes a still on the phone from the proxy, starting from that grade; from then on the phone's still is the grade's source and `grade` is written |
| `gradeFrom` (seconds) | — | Kept |
| `inS`, `outS` | — (a storyline item's) | Kept, named on the clip's page; the whole clip plays here |
| `turns` | — | Kept, named; shown |
| anything else | — | Kept, named by its key |

   The save has no version: the last one written wins, as on the web's clip page. A save that fails says why on the
   clip's page, with Try again, and is sent when the page next loads.
6. **Errors** are sentences: `403` says to turn Library on for this iPhone in the server's Settings → Devices
   (`ServerError.librarySentence`); a clip that can have no proxy gives the server's reason.

Not checked against a live server (2026-12-16): the tests are canned answers shaped as `crates/api/src/video.rs`
(`video-research` at fa64635) writes them. To check on the owner's server: a proxy of each kind played (Immich's, the
server's AV1), a clip stored on its side, a save read back in the browser, a server's still edited from the phone.

### Capabilities

**The room for footage** (tonality-editor's video-prores-raw e35d8cc, on the owner's server since 2026-12-15):
`footage` gains `space: { free, quota, used, left }`, in bytes, missing from an older server. `free` is the disk's
room less the server's reserve; `quota` the server's one allowance for every phone's footage (set by its
administrator in the web's Settings → Devices, from f21cc09, over `[devices] videos_quota` in its configuration file;
0 means none but the disk's); `used`
what the phones' takes hold there, with uploads still arriving; `left` what can still be sent, the lesser of the two. `POST /api/device/footage/uploads` answers `507` for a file that would go past it, before anything is
sent. The phone (`Capabilities.footageLeft`; `TakesModel.noRoom`) shows the room under Send in Takes, refuses a take,
or Send all, larger than it before sending (the message says what is needed and what is left), and asks the
capabilities again after each send. The owner, 2026-12-15: the space shown somewhere obvious.

**Videos brought in from Photos or Files** (2026-12-16; tonality-editor docs/DEVICES.md, "Footage in Immich";
docs/TIMELINES-ON-SERVER.md, step 3). `footage` gains `inImmich`, missing from an older server: the server hands a
video sent as take `imported` (or `imported/…`) to the person's Immich (`POST /api/assets` with their key) rather
than filing it. The phone (`Server/ImportedFootage.swift`'s `ImportedQueue`, `App/Tonalite/ImportedFootage.swift`):

| Method | Path | What the phone does |
|---|---|---|
| POST | `/api/device/footage/immich/check` | `{ sha1: [...] }` → `{ results: [{ sha1, asset }] }`, `asset` null where Immich hasn't it; `404` where the mode is off (`immichHolds` answers nil). Asked first with the whole file's SHA-1 (`SHA1Hasher.hex(file:)`): a video Immich's own app backed up is found and nothing is sent |
| POST, PATCH | `/api/device/footage/uploads…` | The same resumable uploads as a take's files (`ServerClient.sendFootage`, which `FootageQueue` uses too): take `imported`, the day the movie was made (its own creation date, else its file's), its file name cleaned to `FootagePath`'s rules (`IMG 1234.MOV` → `IMG-1234.MOV`; a name another file of that day has on the server becomes `<name>-<first 8 of its key>`). With the mode on, the last `PATCH` answers `immich: { state, asset, key, message }`, `state` `sending`, `sent` or `failed` |
| GET | `/api/device/footage/uploads/{id}` | While `sending` (or `failed`, which the server tries again when asked): asked every two seconds for up to a minute, then on the next send |
| GET | `/api/device/footage/take?day&take=imported` | Without Immich: the video filed at `<day's folders>/imported/<name>`, checked by its size in the day's listing |

Its key on the server is its content's (`ClipKey`), the key a timeline names it by. Free up space for it only once
the server holds it (`sent` in Immich, found there by its SHA-1, or filed and checked), and only where the server's
video library opens it (the `library` grant): its preview is brought in first (`ServerClips.open`), every timeline that
uses it moves to the preview, the phone's edit goes to the server's clip, then the phone's copy is removed.
Checked against the owner's server 2026-12-16 (read only): `footage.inImmich` false there and the check answering
`404` ("This server doesn't send footage to Immich"), so a video brought in is filed in `imported/`; nothing was sent.

`GET /api/device/capabilities` gains `video`, missing from a server older than #46 and `null` on a server built
without module `video`:

```json
"video": { "render": true, "develop": true, "steady": false, "timelines": true, "formats": true, "codecs": ["av1", "hevc"] }
```

Each is `true` only where the server does that work (`develop` from #47; `timelines` from #50, on a server built with `video-editor`; `steady` from #52, with `video-steady`; `formats` from #53, with `video-formats`: Apple Log and Apple Log 2 rendered). `codecs` (#53) is what a film can be encoded as there: always `"av1"`, and `"hevc"` where the server has `video-formats` and its GPU encodes HEVC (missing from an older server: AV1 only). `Capabilities` (`Server/Server.swift`) needs the field:

```swift
/// The video work the server takes (tonality-editor's docs/VIDEO.md); missing from a server older than its #46.
public let video: Video?

public struct Video: Codable, Equatable, Sendable {
    public let render: Bool
    public let develop: Bool
    public let steady: Bool
    public let timelines: Bool
    public let formats: Bool
    /// What a film can be encoded as: `"av1"`, and `"hevc"` where the server's GPU encodes it (missing before #53).
    public let codecs: [String]?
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
| `steady` | `steady` | The same `Steadying`, field for field (`times`, `dx`, `dy`, `zoom`, `homographies`, `size`), applied to each frame before the grade as `VideoGrade` does. On a server without `video.steady`, an edit with one is refused (`422`), never rendered unsteadied |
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

A film brought in from Photos or Files isn't on the server until it is sent, as footage (`ImportedFootage`, under
"Capabilities" above); a render then names it by its key.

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

- **The file**: where `codecs` has `"hevc"`, ask for `codec: "hevc"`: the server writes the phone's own
  `developed.mov` (`developed-half.mov` at half size), 10-bit HLG (BT.2020) HEVC tagged `hvc1`, which every phone
  plays. Otherwise `developed.mp4` (`developed-half.mp4`), the same picture in **AV1** in MP4: phones from the A17 Pro
  on decode AV1 in hardware; on older ones the app should render on the server rather than download. `TakesView`
  should list `developed.mp4` as a developed take as it does `developed.mov`. The mosaic is never touched; a develop
  never writes over a film unless asked (`force`), so the phone's own `developed.mov`, if it sent one, is left as it
  is, and asked for again it answers with that film.
- **Full size** on the server demosaics with Tonalité's own passes (as a photo's RAW), not the phone's tile kernels.
- **The take's sound** is copied, or re-encoded to AAC where an MP4 can't carry it.

### Exporting a timeline on the server

When `video.timelines` is true and every clip of the project is on the server (each a take it has, or a clip it
lists), `VideoEditor`'s Export can offer *Export on your server*:

1. Find each clip's key on the server (`GET …/clips?day&take`, as for a render), and write the project with those
   keys. A clip only on the phone (from Photos or Files) is sent first, as footage (`ImportedFootage`; Export on your
   server's "Send it to your server").
2. `POST …/timelines/export` with the project and each clip's edit (`ClipEdit`, translated as for a render). The
   server fits each clip into the project's frame at its rate with black around it, as `StorylineComposition` does,
   and keeps each clip's sound with its frames; a clip without sound, or muted, is silence.
3. Poll the job and download the film as a render's. It is 10-bit HLG AV1 with AAC, named after the project.

The server also keeps timelines of its own (`/api/video/timelines`, the web's timeline page) in the same JSON; the
phone doesn't need them to export.

### Steadying on the server

When `video.steady` is true and the clip is on the server, the clip editor's Steady can offer *Steady on your
server* instead of reading every frame on the phone (`SteadyAnalysis.measure`):

1. Send the take's `motion.csv`, `frames.csv` and `stats.json` with its films, as footage (`Footage.swift` already
   sends a take's sidecars). With them, the server steadies by the phone's motion, as `Steadying.from(motion:…)`;
   without them, by the picture. A take is read from its own folder on the server, even where the same film is also
   in another of its folders.
2. `POST …/clips/steady` with the take's `day`, `take` and `file` (or the clip's `key`), and poll the job as a
   render's.
3. Done, keep `steady` in the clip's edit (`ClipEditStore`), as the phone's own measuring would. It decodes as the
   phone's `Steadying`, so the phone's own export applies it too.

By the picture, the server matches frames by phase correlation to a share of a pixel, where Vision's registration
finds whole pixels: its shifts are finer than the phone's, never coarser. It also fits the path within the `budget`
asked: smoothed through the clip's ends (the phone's window narrows there), then held inside a corridor about the
camera's path, so a still but jittery hand is held still and a jolt is eased rather than clamped. Its steadying
keeps two fields of its own, `budget` and `moved` (what it measured), which the phone's `Steadying` ignores; to let
the user change the budget on the phone, keep them and send the steadying back with the new `budget`. By the motion
it is the phone's code, ported with its tests, the budget capping the enlargement (the phone's own reaches 0.2).

### A defect in the phone's full-size develop

Porting the take develop to the server found that the phone's full-size kernels, `rcd_conv_tile` and
`rcd_hlg_biplanar` (made by nle-msl from tonality-editor's unmerged `perf/rcd-fill-tile`), **swap red and blue at
green sensels**. tonality-nle's own tests fail on it: a flat colour comes out 8 codes off, and full and half size of
one take differ by up to 44 codes. The packing was ruled out. The server doesn't run those kernels. The app's
full-size develop is likely to show it; the kernels need fixing (and their MSL regenerating) before the phone's full
size can be trusted.

**Not reproduced on Metal (2026-12-15).** `Tests/RawIngestTests/FullSizeTests.swift` develops drawn mosaics on a Mac's
GPU the way `MosaicDevelop` does (`mosaic_pack`, `mosaic_unpack`, `RawDeveloper` with its default tiles), with the
checked-in MSL as it is: one colour comes out as that colour at full size (0 codes off, 1 on Cb through the mosaic's
curve; at 4224 × 3024 too), the tiles and their `_wide` and `_direct` kernels are Tonalité's passes within the code
the passes' 16-bit floats cost, and the full and half size of a smooth scene are 1 code apart at worst (0.27 on
average). tonality-nle's two tests (`the_full_size_of_one_colour_is_that_colour`,
`the_full_size_agrees_with_the_half_size`) pass on the same Mac through wgpu's Metal backend. So the kernels' colour
pattern is right, and what the server saw belongs to its GPU, driver or backend (wgpu on Vulkan, or Mesa's software
renderer) running the same WGSL; it is to be looked for there. The phone's own GPU has not run this test.

**Found: NVIDIA's Vulkan driver (2026-12-16).** On the server (tonality-nle `opengate-two-tracks` de6cb50, its
`third_party/tonality` at 8b5eebcd), `cargo test -p nle-develop --test develop the_full_size` fails on the hardware
adapter, an NVIDIA GPU through Vulkan (one colour 8 codes off; full and half size 44.25 codes apart at worst, 12.27 on
average), and passes with `NLE_GPU=software`, Mesa's lavapipe (0.75 codes at worst, 0.272 on average). The tiled RCD
kernels are right on Metal and on lavapipe and wrong on that driver alone: most likely the workgroup memory and
barriers in `rcd_tile_fill` racing there, rather than an indexing error. The phone and Metal are unaffected; so is the
server's photo develop, which runs the engine's separate passes, not the tiles.

**Fixed (2026-12-16): a store by index into a vector.** `rcd_rgb()` (`ingest/rcd_rb_at_g.wgsl`) wrote its two results
with `out[k] = …` into a `vec2f`: valid WGSL, which NVIDIA's Vulkan driver compiles, in the tiled kernels only, to a
store into the other component. tonality-editor `video-prores-raw` 48f900a keeps them in an `array<f32, 2>`, computing
nothing differently; on the server all ten nle-develop develop tests then pass on NVIDIA and on lavapipe, lavapipe's
output byte-identical. The phone's nine kernels that include it (`rcd_fill`, `rcd_fill_wide`, `rcd_rb_green`, the six
`rcd_hlg_*`) are regenerated by nle-msl from tonality-nle `opengate-two-tracks` de6cb50 with that change applied to its
`third_party/tonality` (8b5eebc), which without it gives the checked-in MSL byte for byte; `RawIngestTests` give the
same numbers as before on Metal. Until tonality-nle's submodule takes 48f900a, regenerating there drops the fix.

**The same idiom elsewhere (2026-12-16).** A scan of every WGSL file the phone's kernels, the server and the web use
for a store into a *vector* by a computed index (arrays are the safe form, and `develop/masks.wgsl`'s `curves[i]`,
`pull[i]` and `mixer[b]` are arrays) finds, in the phone's pinned WGSL, two more beside `rcd_rgb`: `hilite_fill`'s
`k[c] = 1.0` (`ingest/common.wgsl`, in every highlight fill) and the X-Trans block's `top[k]`, `sum[k]`, `n[k]`
(`ingest/hilite_writeback.wgsl`; an iPhone's sensor is Bayer, so it never runs here). Neither is seen failing; both
are changed the same way, nothing computed differently: `k = select(k, vec3f(1.0), vec3u(0u, 1u, 2u) == vec3u(c))`,
and `top`, `sum`, `n` as `array<f32, 3>` turned back into `vec3f` for `hilite_fill`. The phone's 25 kernels that
include them are regenerated with that change applied too; `RawIngestTests` give the same numbers, the highlight
fill included. The server found the same four sites (with its own copies, `shaders/ingest/hilite_doub.wgsl` and the
engine's `shaders/ingest/rcd_rb_green.wgsl`) and fixed them in tonality-editor `video-prores-raw` 1fcf1ee, its
arrays zero-initialised by declaration, byte-identical before and after on NVIDIA and on lavapipe.

**Where the phone's kernels come from now.** tonality-editor itself: `dev/sync-kernels <checkout>` runs its
`tonality-capture-msl` (crates/capture-shaders, the generator that was tonality-nle's `nle-msl`) and records the commit
in `dev/kernels-source` (1fcf1ee, `video-prores-raw`, on 2026-12-16). Its kernels are nle-msl's in every line of code;
only the two comment lines naming the generator differ. tonality-nle and its submodule are no longer needed for them.

## The heavy work with no route yet

What the phone computes that the server can't yet take. Each has a planned route, so the app can be ready for it.

| The phone's work | Where | The server's route, planned | The server's step |
|---|---|---|---|
| **ProRes RAW** footage | — | Rendered once the server's clean-room decoder exists; until then listed and refused | VIDEO.md step 8, module `video-formats` (after ONE-SERVER.md step 2) |
| **Model masks** of the phone's own photos: the sky for any camera, hair, depth, skin and clothes (a photo opened from the server has the server's since 2026-12-16, "Library mode" above) | `Masks/SkyMatte.swift` (an iPhone photo's own mattes); Vision | Claims, uploads and masks (DESIGN.md, "Helper mode"): `POST /api/device/assets/{key}/claim` (a nonce; SHA-256 of nonce and file proves the phone has it, with no upload), `PUT /api/device/assets/{key}` (the original, checked against its SHA-1 key, kept in the cache for `keep_days`), then `…/assets/{key}/masks` as library mode's. Designed, not built: the owner's call | DEVICES.md step 2 |
| **Full-resolution exports and batches** of a photo | `Export/Exporter.swift`, `ExportSheet.swift` | Exports from an edit, then batches | DEVICES.md step 3 |
| **Merges and panoramas** | `Stitch` (`Stitcher.swift`, `Merge.swift`), `PhotoMerge/PhotoMerge.swift` | Merges, once the server's editor has them; the test set `TestSets/pano-trees` checks the two against each other | DEVICES.md step 5 |
| **Photo mode's shots**: DNGs with the LiDAR's depth | `Capture/StillCamera.swift`, `Still/ShotWriter.swift` | Decided 2026-12-15 (SYNC.md, "The owner's calls"): the person's Immich library, else a folder chosen at install, else limited server storage with the space left in capabilities. Was: none planned, where photos go on the server is the owner's call (PORT.md, "Missing: sending shots to the server") | — |

The live preview, the histogram, the loupe, Vision's masks and Match the camera stay on the phone (DESIGN.md).
