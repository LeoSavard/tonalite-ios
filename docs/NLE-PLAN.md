# Tonalité NLE — the plan

*Imported 2026-12-16 from Tonalité NLE (archived), with its history, as its docs/PLAN.md: the NLE's whole plan, whose
§5 is the iPhone app. Where it and docs/ONE-APP.md differ, ONE-APP.md is current. The research it cites (CAPTURE.md,
research/OPEN-GATE.md, RESEARCH.md as research/video-editors.md and the rest) is in tonality-editor, branch
video-research. Paths in it are tonality-nle's.*

*Part of Tonalité NLE, by LeoSavard on GitHub. Written 2026-12-05, revised the same day with the owner's
direction; nothing is built yet.*

[RESEARCH.md](https://github.com/LeoSavard/tonality-editor/blob/video-research/docs/research/video-editors.md) found no free editor that edits server-hosted footage through proxies on both a phone and
a Linux desktop. This page plans one, built on Tonalité. Audio sync has a page of its own,
[AUDIO-SYNC.md](https://github.com/LeoSavard/tonality-editor/blob/video-research/docs/AUDIO-SYNC.md).

## 1. What it is

A non-linear video editor in Tonalité's image: **server first, high-end image quality, easy to use**, with a broad
range of clients.

- **The server owns the footage.** Originals stay in their folders on the home server and are only ever read.
- **The server makes the proxies**, in a form that keeps HDR (and later RAW) gradeable (§4.8), with thumbnails and
  waveforms.
- **Clients edit.** The **iPhone app is native** (SwiftUI and Metal) and comes first. The **web app** serves the
  Linux desktop, Android and anything else with a browser. Both edit the same project on the server.
- **The server exports** from the originals, through the same shaders the clients previewed with.
- **The owner's cameras come first:** the iPhone 17 Pro's HDR HEVC (HLG, with Dolby Vision metadata), the Sony
  ZV-1's AVCHD (1080/60i) and the Nikon D5's H.264 MOVs (4K and 1080p), SDR and HDR mixed on one timeline. RAW and
  log video (ProRes RAW, Apple Log) come later: the iPhone 17 Pro records them, but the owner rarely shoots them.
  Everything is one pipeline, in linear light, in Rec.2020.
- **Audio sync is a core feature:** an external microphone's recording lined up with the camera's scratch audio,
  automatically, drift included (AUDIO-SYNC.md).

## 2. What the owner asked for

| Direction (2026-12-05) | Where it lands |
|---|---|
| LumaFusion's depth, CapCut's ease of use | §6, the interface |
| RAW and HDR first, standard video too | §4.1–4.10 |
| The cameras (2026-12-06): iPhone 17 Pro, Sony ZV-1, Nikon D5; RAW and log rarely. The sample files showed the ZV-1 in XAVC S and the iPhone in ProRes RAW too | §4.2–4.6 first, in phase 1; RAW video later (§4.7) |
| Audio sync: external mic and scratch audio | AUDIO-SYNC.md; phase 2 |
| A native iOS app, on Metal; the iPhone is the main device | §5; phase 3 |
| The same later for Tonalité | §5.4: the Metal runner is a shared package |
| Server first, broad clients, high-end quality, easy | §3 and throughout |

## 3. Topology

```
iPhone / iPad app (Swift, Metal)        web app (Linux desktop, Android, others)
  VideoToolbox decode · Metal              WebCodecs decode · WebGPU
  EDR (HDR) display · background uploads   HDR canvas where the browser has it
  Photos library import · offline cache    resumable uploads
        │                                        │
        └──────────── the same HTTP API ─────────┘
                           │  proxies (range requests), project ops, uploads (tus), exports (SSE)
                           ▼
nle serve (one process, Linux)
  ├── api (axum)        roots, projects, history, uploads, exports, sign-in, Immich
  ├── media worker      probe, keys, proxies, thumbnails, waveforms, audio sync (nle-sync)
  └── render worker     decode originals (ffmpeg, LibRaw) → wgpu, the same WGSL → encode (NVENC, VA-API, software)
        │ read-only                         │ read-write
        ▼                                   ▼
  footage roots (originals)          projects root, intake root, cache
```

No client is required to have anything but a network connection. A browser with neither WebCodecs nor WebGPU still
cuts, with preview frames rendered by the server, as Tonalité's preview fallback does.

## 4. The image pipeline

### 4.1 One working space

Every frame, whatever its source, is brought into **scene-referred linear light in Rec.2020 primaries, in 16-bit
float**, the space Tonalité's develop pipeline already works in. Grading, compositing and transitions happen there.
Only the last step turns it into a display or delivery signal. This is what makes RAW, log, HDR and standard video
mix on one timeline without special cases.

### 4.2 The owner's cameras, first

Checked on the owner's own files on 2026-12-06 (HANDOFF.md, "Spike results").

| Camera | What it records | Read by | What it asks of the pipeline |
|---|---|---|---|
| **iPhone 17 Pro**, Final Cut Camera | HEVC Main 10, **HLG**, BT.2020, with Dolby Vision 8.4 metadata, 4K at **60.00 fps** (not 59.94); 16-bit PCM audio; time-of-day timecode; landscape, but flagged as rotated 90° (§4.4) | VideoToolbox on the iPhone (from its own copy, at once); ffmpeg on the server, with NVDEC | HDR in; the Dolby Vision metadata ignored (its base layer is plain HLG); the rotation flag not trusted blindly; 60.00 against the other cameras' 59.94 (§4.4) |
| **iPhone 17 Pro**, Final Cut Camera, ProRes | **ProRes 422 HQ**, 10-bit 4:2:2, 3840 × 2160 at 30 fps (about 560 Mbit/s), in **Apple Log 2**; 16-bit PCM; time-of-day timecode; correctly flagged landscape. The log curve and gamut are named only by a `logs` atom in the sample description (`com.apple.apple-wide-gamut.apple-log`); the standard `colr` atom says primaries and transfer "unspecified", matrix BT.2020 | VideoToolbox on the iPhone; ffmpeg's ProRes decoder on the server | Apple Log 2's published curve and Apple Wide Gamut into linear Rec.2020 (§4.7's table); the `logs` atom read, since the colour tags alone would leave the footage uninterpreted |
| **iPhone 17 Pro**, Blackmagic Camera | **ProRes RAW**, 4224×3024 open gate (4:3), 60 fps, about 2.7 Gbit/s (20 GB a minute), pre-white-balanced; AAC audio; time-of-day timecode; landscape, flagged as rotated 90° | **a patched ffmpeg** on the server (§4.7); Apple's frameworks on the iPhone | Tonalité's RAW ingest; very large uploads |
| **iPhone 17 Pro**, the NLE's capture module ([CAPTURE.md](https://github.com/LeoSavard/tonality-editor/blob/video-research/docs/CAPTURE.md)) | a **take folder**: the open-gate sensor's mosaic, packed into HEVC 4:2:2 10-bit (`mosaic.mov`, about 3 GB a minute), with its layout, motion and sound; developed on the phone into 10-bit HLG (`developed.mov`) | the server's core, as one clip: its `developed.mov`, or until then its mosaic, listed but not shown | the mosaic developed again on the server, through Tonalité's ingest (feature `capture`, not built) |
| **Sony ZV-1**, XAVC S | H.264, 8-bit, **1920×1080 at 59.94p, progressive**, BT.709 with the xvYCC transfer; 16-bit PCM audio; record-run timecode; an XML sidecar per clip and a real-time metadata track (gyroscope, lens) | ffmpeg on the server; VideoToolbox can read the MP4s too | xvYCC: values outside 0–1 kept, not clipped; the XML read for timecode and capture rate; the gyroscope data kept for stabilisation later |
| **Sony ZV-1**, AVCHD (if used) | H.264, 8-bit, **1080 at 60i**; Dolby Digital (AC-3); MTS files inside a card's `PRIVATE/AVCHD/BDMV` folders | ffmpeg on the server only: AVFoundation can't open MTS | **deinterlacing** (§4.3); the card structure read as clips (§4.5); AC-3 decoded on the server. The samples were all XAVC S. |
| **Nikon D5** | H.264, 8-bit, BT.709, **full range (0–255)**, transfer not stated, in MOV: 4K UHD at 29.97 fps (about 120 Mbit/s) or 1080p up to 59.94; 16-bit PCM | ffmpeg on the server; VideoToolbox can read the MOVs too | full range honoured, not clipped to video range; a long take **split across 4 GB files**, joined (§4.5; checked seamless) |
| **Stills** from the D5 (NEF), the ZV-1 (ARW) and the iPhone | RAW or HEIC | Tonalité itself | photos in a timeline, developed by Tonalité with their own edits |

Two of the cameras are **8-bit SDR** and one is **10-bit HDR**, so mixing the two well (§4.6) matters most for the
owner's work; RAW video is the iPhone's, in ProRes RAW.

### 4.3 Interlaced footage

Only AVCHD at 60i needs this; the ZV-1 samples were progressive XAVC S, so this waits until interlaced footage
actually turns up. AVCHD 60i is interlaced: each frame is two fields, a sixtieth of a second apart. Shown or scaled as
it is, it combs on every movement.

- **Deinterlaced on the server, once,** when the proxy is made and again when the export renders from the original;
  clients only ever see progressive frames.
- **Double rate by default:** 60i becomes 59.94 progressive frames per second, one per field, so motion stays as
  smooth as it was shot. A 29.97p project takes every other one.
- **Motion-adaptive:** still areas keep both fields' full detail; moving areas are interpolated from one field, along
  edges. Written in WGSL from the published methods, so the server's proxy and its export deinterlace identically.
  ffmpeg's own deinterlacers are not used for the export: some are GPL, and the one-renderer rule wants the pixel
  work in WGSL anyway.
- **Field order** comes from the stream; progressive material wrapped as interlaced (each frame's two fields from
  one moment) is detected and simply woven.

### 4.4 Frame rates and orientation

**Rates.** The iPhone writes exactly 60.00 fps, the ZV-1 59.94, the D5 29.97: 60.00 is 0.1 % faster than 59.94, one
frame in every 1001. A project has one rate, and a clip at another is put onto it in one of two ways, neither of
which lets picture and sound drift apart:

- **Conform by speed (the default).** Every frame is kept and the clip plays 0.1 % slower (or faster). Its sound is
  resampled by the same ratio, 1000/1001, so it stays locked to its picture; the pitch moves by 1.7 cents, below what
  anyone hears. Nothing is dropped. The clip becomes 0.1 % longer: one frame every 16.7 s. A **sync group** (a clip
  with its external recording, AUDIO-SYNC.md) is conformed as one, so the recording keeps its place.
- **Retime by timestamps** (for multicam). Where a clip must stay in step with other cameras recording the same
  moments, it keeps real time instead: each project frame takes the source frame nearest its time, which drops one
  frame every 16.7 s (60.00 → 59.94) or repeats one (59.94 → 60.00). The seam can be hidden by interpolating that one
  frame from its neighbours along the motion, rather than by a hard cut.

**The project's rate follows its main camera.** With the iPhone as the main camera and delivery online (where 60.00
plays as well as 59.94), a **60.00 project** is the natural default: the iPhone's clips need nothing, and the ZV-1's
and the D5's are conformed by speed (0.1 % faster). A 59.94 project is offered for broadcast-style delivery. Shooting
the iPhone at 59.94 (Blackmagic Camera offers it) removes the question at capture.

Slightly irregular timing (the Blackmagic Camera clip averaged 60.0016 fps) is put onto the clip's nominal rate by its
timestamps, never by counting frames.

**Orientation.** Projects are landscape by default, with portrait (9:16) and square offered. The iPhone samples are
upright landscape pictures carrying a 90° rotation flag: applying the flag, as players do, turns them on their side.
The likeliest cause is the phone's portrait orientation lock, which both camera apps then report as the clip's
orientation. So the flag is read but not obeyed blindly: the importer shows each shoot's clips as stored and as
flagged, one tap fixes a whole shoot, and the choice is remembered per camera app. Rotation is applied in the pipeline
(a RAW mosaic is never rotated before demosaicing, since that changes its Bayer order) and written explicitly on every
proxy.

### 4.5 Cards and split recordings

- **An AVCHD card is imported as a card.** Its playlists (`.MPL`) and clip information (`.CPI`) say which stream files
  make up each recording and when it was made. A recording longer than one file is one clip; the card's folder
  structure stays intact on the server, as the camera wrote it.
- **A D5 take split into several MOVs** becomes one clip. The owner's sample showed the split is seamless: no gap,
  no repeated frame, the audio continuous to the sample. A split is recognised by consecutive file numbers, the
  first file close to 4 GB, and the second's creation time equal to the first's end within a second.
- **Sony's XML sidecars** (`C0866M01.XML`) are read beside their clips for timecode, capture rate and colour.
- **Recording times** come from the files' metadata, so a day's clips from three cameras sort together, and audio
  sync can narrow its search (AUDIO-SYNC.md). They are only roughly right: the ZV-1's clock sat an hour off the
  iPhone's in the samples.

### 4.6 SDR and HDR on one timeline

- A **project is HDR or SDR**, chosen when it is made, and changeable. HDR (HLG) is the default, since the iPhone is
  the main camera.
- **SDR clips in an HDR project** are placed with their white at the HDR diffuse white (203 nits, ITU-R BT.2408), so
  a ZV-1 clip cut next to an iPhone clip doesn't look grey or glowing. Their highlights are not invented.
- **HDR clips in an SDR project** are tone-mapped by the same output transform an SDR export uses.
- **8-bit footage graded hard** bands in skies and walls. The pipeline works in 16-bit float, adds a fine dither
  before every 8- or 10-bit encode, and offers a deband filter for footage that arrived banded.

### 4.7 ProRes RAW, and further sources

The owner's iPhone shoots ProRes RAW (Blackmagic Camera, open gate). Checked on 2026-12-06:

- **ffmpeg, released or master, refuses it**: its decoder handled only one Bayer layout.
- **A small patch to ffmpeg** decodes the owner's clips correctly. ffmpeg read each tile's four component streams
  into fixed positions; they are in colour order, and the frame's Bayer pattern says where each belongs (stream `j`
  at site `base(j) XOR pattern`; docs/specs/PRORES-RAW.md §4.2). Placed so, the iPhone's pattern-3 (BGGR) frames
  come out right in colour and in position: the green-diagonal test improves 2.8-fold over ffmpeg's placement. ffmpeg
  already attaches each frame's colour data (levels, white-balance factors, camera-to-XYZ matrix, gain, crop). The
  patch is LGPL, like the files it changes; ffmpeg stays a separate program. A first version of the patch only
  relabelled the data, and was wrong; it was caught by the same test.
- **The data arrives white-balanced:** the white-balance factors are 1.0, and the matrix's rows sum to the D65 white
  point. Tonalité's white balance then works relative to the as-shot balance, and the shot's Kelvin and tint (in the
  file's metadata) are shown as its starting point.
- **Speed:** the patched decoder, plain C without ffmpeg's assembly, ran at about 40 fps at 4224×3024 on the CPU,
  under real time for 60 fps footage; enough for proxies in the background. ffmpeg's Vulkan path (the same patch
  applies) is the next step for real-time decoding on the server.
- **Upstream:** the patch goes to ffmpeg (with the Vulkan path changed the same way) once a Final Cut Camera file
  confirms it (owner decision O3 in the specification). Until then the server runs its own ffmpeg build with it.
- **Our own Rust decoder** is specified in [specs/PRORES-RAW.md](https://github.com/LeoSavard/tonality-nle/blob/main/docs/specs/PRORES-RAW.md), to be written the clean-room
  way ([CLEAN-ROOM.md](https://github.com/LeoSavard/tonality-nle/blob/main/docs/CLEAN-ROOM.md)) by a session that has never read ffmpeg's decoder. It would decode on the GPU
  in WGSL like the rest of the pipeline, and remove the dependence on a patched ffmpeg.

The table below lists every source beyond the owner's cameras.

| Source | How it is read | Into linear Rec.2020 by |
|---|---|---|
| **Standard video** (H.264, HEVC, AV1, ProRes, DNxHR; Rec.709 / sRGB) | ffmpeg on the server (NVDEC where it helps); VideoToolbox on the iPhone; WebCodecs on the web | the inverse of the transfer function, then a primaries matrix (new `shaders/video/ingest_*.wgsl`) |
| **HDR video**: HLG (the iPhone's default; its Dolby Vision 8.4 base layer is HLG) and PQ / HDR10 | same | the HLG or PQ inverse, scaled so that diffuse white sits where Tonalité's exposure expects it (a decision, HANDOFF.md). Dolby Vision metadata is ignored at first. |
| **Log video**: Apple Log and Apple Log 2 (iPhone; the owner shoots Apple Log 2 in ProRes 422 HQ with Final Cut Camera, §4.2), and the owner's other cameras' log curves | same | each maker's published curve and gamut, one small WGSL function each |
| **ProRes RAW** (iPhone 17 Pro, and cameras with an Atomos or similar recorder) | see above: the patched ffmpeg on the server, giving the Bayer mosaic and its colour data; Apple's frameworks on the iPhone | **Tonalité's RAW ingest**: normalise, highlight reconstruction, RCD demosaic, then Tonalité's white balance and camera matrix |
| **CinemaDNG** sequences | **LibRaw, as Tonalité reads a DNG today** | Tonalité's RAW ingest, unchanged |
| **MotionCam's MCRAW** (Android RAW video) | its open decoder (the Rust port is Apache-2.0) | Tonalité's RAW ingest |
| **Blackmagic RAW** | the Blackmagic RAW SDK, which is free but may not be redistributed | a module the operator enables after installing the SDK themselves; never in a published image |
| **Stills** (RAW photos, JPEG, HEIC) in a timeline | Tonalité itself | Tonalité's ingest |

RAW video is where Tonalité gives the most: every RAW clip gets the same highlight reconstruction, demosaic, white
balance and exposure controls Tonalité's photos get, held to the same parity. When it comes depends on the decoder
decision and on how often the owner shoots it (HANDOFF.md); nothing in the earlier phases may make it harder to add.

### 4.8 Proxies

Proxies must stay gradeable, so they are not finished pictures:

- **Standard and HDR video:** a 10-bit proxy that keeps the source's transfer function and colour metadata, so the
  client linearises it exactly as the server linearises the original.
- **8-bit footage** (the ZV-1, the D5) keeps its values in a 10-bit proxy rather than being rounded again;
  interlaced footage is proxied deinterlaced (§4.3).
- **Tags are written, never inherited.** Range, primaries, transfer, matrix and orientation are set on every proxy
  from the probe and the user's orientation choice (§4.4), and a test reads them back: in the first trials a D5 proxy
  came out tagged BT.470M and the iPhone's lost its rotation flag.
- **RAW video** (phase 7): the server runs Tonalité's ingest (demosaic, highlight reconstruction) and stores the result in
  **camera-native linear RGB, before white balance, under a log curve of our own, in 10-bit**. White balance,
  exposure and highlights then stay live on the phone, as they do for a photo in Tonalité. The export goes back to
  the RAW original.
- **Codec per client:** 10-bit HEVC for Apple devices (hardware-decoded); 10-bit AV1 for the web where the browser
  decodes it, HEVC where it doesn't; 8-bit H.264 only as the last fallback for standard footage, never for RAW or
  log. Spike 0d measures what each target decodes smoothly. The server's GPU (an NVIDIA Ampere card) has **no AV1 encoder**, so AV1 proxies
  are made in software (SVT-AV1: 540p at 3× real time on the server's CPU), and only when a web client asks.
- **Sizes:** 540p for scrubbing and phones on mobile data, 1080p for editing, made on demand and kept. Keyframe
  every half second.
- **Encoded on the server's GPU** (NVENC here, VA-API elsewhere, SVT-AV1 in software), through ffmpeg run as a
  separate program. **Measured:** with the hardware decoder doing the resize, a 4K source (the iPhone's HLG at 60 fps,
  the D5's at 29.97) becomes a 1080p 10-bit HEVC proxy at about **6× real time** with the CPU idle. Scaling with
  `scale_cuda` at 4K instead ran at 1×, so the resize belongs in the decoder.
- **Thumbnails** (sprite sheets, one per second) and **waveform peaks**, so a timeline draws before any video is
  decoded.

### 4.9 HDR out

- **Grading space** is scene-referred, so HDR is not a mode: an output transform at the end makes SDR (Rec.709 /
  sRGB), **HLG** or **PQ** from the same timeline.
- **Exports:** HDR10 (PQ, HEVC or AV1 10-bit, with MaxCLL and MaxFALL measured during the render), HLG (what an
  iPhone plays and shares best), and SDR. Dolby Vision output is proprietary and not planned.
- **Preview:** on the iPhone, Metal's extended dynamic range on the XDR display, with the output transform set to
  the screen's current headroom. On the web, WebGPU's extended canvas where the browser and the system support HDR,
  otherwise an SDR preview labelled as one.
- **Scopes** (waveform, vectorscope, histogram) on the GPU, in nits for HDR.
- Tonalité only renders SDR today. The HDR output transform is written once and given to Tonalité as well (HDR photo
  exports).

### 4.10 One renderer, three places

Tonalité's rule is extended: **every pixel operation is written once, in WGSL**, and runs

1. in the **browser** (WebGPU),
2. on the **server** (wgpu on Vulkan),
3. on the **iPhone** (Metal), as MSL **translated from the same WGSL by naga at build time**.

Tonalité's convention already makes this practical: stage modules take values as arguments, and only small entry
files read bindings. Each platform gets its own entry files where its frames arrive differently: an external texture
on the web, two planes of a `CVPixelBuffer` (Y and CbCr, 10-bit) on the iPhone, a buffer from ffmpeg on the server.
The stages are shared.

**Parity** holds all three to Tonalité's thresholds (mean ΔE2000 ≤ 0.5, p99 ≤ 2): headless Chromium and the server
as today, and a Mac running the Metal renderer in a test target, comparing frames with the server's.

## 5. The iPhone app

### 5.1 Why native

The owner works mainly on an iPhone, has a Mac, and wants Metal. A native app also solves what a web app can't do on
iOS:

- **background uploads** that continue with the app closed (`URLSession` background transfers);
- **the Photos library**: ProRes, Log and RAW clips read in place through PhotoKit, without copying through Files;
- **sharing into the app** from Photos, Files or a recorder app (iOS can't share to a web app; the original
  project had to work around this with a Shortcut);
- **HDR preview** on the XDR display (Metal's extended dynamic range), which a web page can't rely on;
- **hardware decode of the iPhone's own HDR HEVC** (and later ProRes and ProRes RAW) through VideoToolbox, straight
  from the phone's copy.

### 5.2 How it is built

- **SwiftUI** for the interface, following Tonalité's style guide adapted to iOS conventions.
- **Metal** for everything on the GPU, driven from Swift. The shaders are Tonalité's and this project's WGSL, turned
  into MSL by naga (MIT / Apache-2.0) in a build step and compiled into a `.metallib`.
- **AVFoundation and VideoToolbox** decode to `CVPixelBuffer`s, which become Metal textures through a
  `CVMetalTextureCache` with no copy.
- **A shared Rust core** compiled into an XCFramework: the timeline model and its operations (`nle-timeline`), audio
  sync (`nle-sync`), Tonalité's `pack()` from `tonality-color`, the history tree. The bridge is `swift-bridge` (MIT /
  Apache-2.0), or a plain C ABI. UniFFI is MPL-2.0, which Tonalité allows only by name with the owner's consent,
  so it is not the default.
- **Audio** through AVAudioEngine, with the same gain, fade and mix definitions the server renders.

### 5.3 What it does

- Browse the server's library and projects; open a project; edit with the full editor.
- Import from Photos or Files: the clip is usable **at once from the phone's own copy**, uploads in the background,
  and the project switches to the server's copy when it lands (same key, nothing to relink).
- Anything the phone can't open (AVCHD, or RAW from another camera) is edited through the server's proxies; the
  phone never needs the original.
- **Record open gate small** (research/OPEN-GATE.md): the camera's open-gate RAW frames, received in memory,
  developed on the GPU by the same shaders and encoded to 10-bit HEVC (or ProRes) before they are stored, instead
  of 20 GB a minute of ProRes RAW on an external drive. Under test with `ios/OpenGateLab`.
- Pin a project's proxies to the phone to edit **offline**; edits made offline sync back as operations.
- Export on the server, with progress; or a quick share render on the phone itself for social media, from the
  phone's copies or proxies.
- Later: the same app on iPad and on the Mac (a SwiftUI multiplatform target).

**The camera and the editor in one app, paired with the owner's server:** [APP.md](APP.md) (2026-12-12).

### 5.4 Shared with a future Tonalité for iOS

The Metal runner, the naga build step, the `CVPixelBuffer` → texture path, the EDR display and the Rust core bridge
are written as a **Swift package of their own**, so a native Tonalité app reuses them unchanged. Building them here
first is the groundwork for Tonalité on Metal.

## 6. The interface: CapCut's ease, LumaFusion's depth

The aim is that a first edit needs no learning, and that nothing a professional expects is missing once they look
for it. Tonalité already works this way (a plain control first, the specialist ones inside `More`).

- **A main storyline with connected clips** by default: clips on the main track close up when one is removed;
  titles, overlays and audio attached above or below move with the clip they belong to. This is what makes CapCut
  quick.
- **Tracks when wanted:** the same timeline shown as numbered video and audio tracks, with locking, soloing and
  muting, for LumaFusion-style layering. One model, two views (a decision, HANDOFF.md).
- **The bottom bar follows the selection**: what you can do to *this* clip, in large touch targets, one tap away.
- **One-tap automation** where it saves time and its result can be inspected: *Sync audio*, *Match exposure*,
  *Normalise loudness*, *Auto-duck music under speech*; captions later.
- **Depth in the inspector:** keyframes on every parameter, the full Tonalité colour controls, LUTs, speed ramps,
  audio EQ and compression, exact numeric entry.
- **Gestures:** pinch to zoom the timeline, drag clip ends to trim with haptic snaps, two-finger scrub, long-press to
  move.
- **Desktop web:** source and program viewers, a multi-track timeline, a media bin, J/K/L and the usual three-point
  editing keys.

Neither app's look, names or assets are copied; the ideas are general to editors.

## 7. The project and its history

- A project is **one JSON file** in the projects root: sequences, tracks, clips (by key and last known path), sync
  groups (AUDIO-SYNC.md), grades (Tonalité's `EditParams` per clip), effects, keyframes, markers.
- **Edits are operations** (insert, overwrite, ripple, roll, slip, slide, split, move, set a parameter), defined
  once in `nle-timeline` and compiled for the server, the iPhone (native) and the browser (wasm), so every client
  applies an edit identically.
- **History** is Tonalité's branching tree: undo, named versions, snapshots. Offline edits from two devices merge
  as operations; a true conflict becomes a branch, never a loss.
- **Keys:** a clip is keyed by content, as Tonalité keys a photo. A full SHA-1 of a 20 GB file is slow, so the key
  is a SHA-1 of the size and sampled blocks at once, with the full hash later (a decision, HANDOFF.md).
- **Interchange:** OpenTimelineIO export (Apache-2.0), so a project can be finished in Resolve or Kdenlive.

## 8. Export

- Decode the originals (ffmpeg, LibRaw, or the MCRAW decoder), run the same ingest, grade, composite and output WGSL
  on wgpu, encode with ffmpeg on the GPU, mux audio rendered from the same mix.
- Presets: **HDR10**, **HLG**, **SDR**, each in HEVC or AV1, 10-bit; ProRes (422 HQ) as a master where the owner
  wants an intermediate.
- Progress over SSE, the result in the outbox, and delivery into Immich (Tonalité's `deliver` hook) where it is
  configured.

## 9. What comes from Tonalité, and how

The recommended shape (a decision, HANDOFF.md): **a separate repository** with Tonalité as a **git submodule** at
`third_party/tonality`, using its crates by path. Tonalité stays a photo editor. Where a piece must change to be
shared, it changes in Tonalité as a generalisation.

| Tonalité piece | Use here |
|---|---|
| `tonality-raw`, `shaders/ingest/` (RCD, highlights), `crates/engine` ingest | RAW video frames (ProRes RAW, CinemaDNG, MCRAW) |
| `tonality-color` (`EditParams`, `pack()`, LUTs), `tonality-color-wasm` | each clip's grade, on every client |
| `shaders/develop/*`, `tonality-shaders`, `tonality-uniform` | as is, plus `shaders/video/` (ingest, output transforms, composite, transitions) |
| `tonality-engine` (`Gpu`, the headless device) | the server's renderer |
| `crates/xmp/src/history.rs` | the history tree, extracted into a small crate with no XMP toolkit, so it builds for iOS and wasm |
| `tonality-template`, module `intake` | the upload folder and its naming |
| `tonality-api`: roots and their checks, `person`, sign-in, `hooks`, exports and SSE, `immich_source` | patterns copied first, shared crates extracted second |
| `web/src/lib/ui/kit/`, `surfaces/`, the style guide | the web client's look; the iOS app's design language |
| `dev/` (container, `run`, `serve`, `bootstrap`), `install`, `deny.toml`, the attribution checks | copied and adapted |

New: `nle-media` (probe, keys, proxies), `nle-sync` (audio sync), `nle-timeline` (model and operations), `nle-render`
(the export compositor), `shaders/video/`, the iOS app and its Swift package, the web timeline.

## 10. Phases

Phase 0 exists to fail early on what is risky. Each later phase ends with something usable.

| # | Phase | Done when |
|---|---|---|
| 0 | **Spikes.** (a) Metal on the iPhone: Tonalité's develop shaders, through naga, on the iPhone 17 Pro's own 4K HLG HEVC from VideoToolbox, shown in EDR, beside an SDR clip placed at 203 nits. (b) The server on the owner's files: **done on 2026-12-06** (probes, the D5 split, NVENC proxy speeds, ProRes RAW through a patched ffmpeg; HANDOFF.md); left: Final Cut Camera ProRes RAW, and ffmpeg's Vulkan path. (c) Audio sync on the owner's real camera + microphone pairs (AUDIO-SYNC.md, §8). (d) The web: 10-bit AV1 and HEVC proxies through WebCodecs into WebGPU, on Chromium on Linux and on Android. (e) A 4 GB background upload from the iPhone surviving the app being closed. | each spike's measurements are in HANDOFF.md, and this plan is amended where one failed |
| 1 | **Server and media: the owner's cameras.** The workspace, the submodule, `nle serve`, roots, probe, keys, the proxy ladder, thumbnails, waveforms, the job queue, SSE; ingest for Rec.709, xvYCC, full-range and HLG (PQ beside it); split takes, Sony's XML, frame-rate conforming, orientation and portrait projects; SDR and HDR mixing. AVCHD and deinterlacing when interlaced footage turns up. | the server proxies a day's iPhone, ZV-1 and D5 footage, and a page plays it |
| 2 | **Audio sync.** `nle-sync` on the server; sync groups in the project; drift correction; the cameras synced to each other as well as to a recorder. | a day's clips line up with the recorder's files, and with each other, without a hand on them |
| 3 | **iPhone app, first version.** The Swift package, the Rust core, browse, import and background upload, the timeline (storyline, trims, splits, connected clips), playback in EDR, grading with Tonalité's controls, sync groups. | a cut is made on the iPhone from iPhone, ZV-1 and D5 footage |
| 4 | **Export.** The render worker, HLG / HDR10 / SDR presets, the outbox, Immich delivery; parity on all three renderers. | the export matches the iPhone's preview within the thresholds |
| 5 | **The web client.** The editor for the Linux desktop and Android, on the same operations. | a cut started on the iPhone is finished on the desktop |
| 6 | **Finishing.** Titles, transitions, keyframes, speed ramps (the iPhone's high frame rates as slow motion), audio EQ, compression, ducking, loudness; captions; OTIO export. | a short film is finished entirely on the phone |
| 7 | **RAW and log video** (earlier if the owner asks: §4.7). ProRes RAW, then Apple Log and Apple Log 2, CinemaDNG and MCRAW through Tonalité's ingest; RAW proxies in camera space. | a ProRes RAW clip from the iPhone 17 Pro grades as a Tonalité photo does |
| 8 | **Further.** Offline editing with pinned proxies; the iPad and Mac targets; Tonalité on iOS from the shared package. | — |

## 11. Licensing

Apache-2.0, like Tonalité, under Tonalité's rules (CLAUDE.md). Video adds these:

- **ffmpeg** is run as a separate program, never linked. A published image ships an **LGPL build** (no x264, no
  x265, no `--enable-gpl`, no `--enable-nonfree`), with NVENC (its headers are MIT), VA-API, OpenH264 (BSD-2) and
  SVT-AV1 (BSD-3-Clause). An operator may use their own ffmpeg.
- **Blackmagic RAW**: the SDK is free but its licence forbids redistribution, so it is a module the operator turns on
  after installing it; nothing of it is ever in the repository or an image.
- **Apple frameworks** (AVFoundation, VideoToolbox, Metal, PhotoKit) are used through their public APIs in the iOS
  app only; nothing of Apple's is redistributed.
- **Codec patents:** H.264 and HEVC are encumbered; hardware codecs and Cisco's OpenH264 binary are the usual answers
  for a personal server. AV1 is royalty-free. Noted, not solved.
- **Patches to ffmpeg** (the ProRes RAW Bayer patch, §4.7) are LGPL like the files they change, kept in a folder of
  their own with that licence stated, applied to the server's own ffmpeg build, and sent upstream.
- **Never copy** from Kdenlive, MLT, Shotcut, OpenShot, Olive, Videomator, Audacity or any GPL / AGPL project.
  OpenCut and FreeCut (MIT) and the MCRAW Rust decoder (Apache-2.0) may be read and ported with credit.
