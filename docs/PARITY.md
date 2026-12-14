# Parity with the server

*The work left for Tonalité for iPhone to do what Tonalité's server (LeoSavard/tonality-editor) does, and to use
what the server does for a phone. Written 2026-12-14 from PORT.md's map, DESIGN.md ("Your own server"),
SERVER-OFFLOAD.md, the server's MODULES.md, VIDEO.md and ONE-SERVER.md, and its routes (`crates/api/src/lib.rs`).*

Parity has three sides, and each has its rule:

- **The photo editor.** Every tool of the web editor's phone surface, on the phone, with the same words, order and
  math (PORT.md, "The rule"). Each tool's render is held to the server's by Tonalité's bounds (mean ΔE2000 ≤ 0.5,
  p99 ≤ 2) through an evidence case (docs/CI.md).
- **The server for the phone.** Every route under `/api/device/` the server offers, used by the app where the
  server's capabilities say it may (DESIGN.md, "Offers follow the server").
- **Video.** The phone's editor and the server's `video` modules on the same operations, so a cut made on either
  renders the same on both (ONE-SERVER.md, "One rendering, three places").

What is **not** parity: the desktop surface, sign-in, the folder browser, Immich and intake (PORT.md, "Not
ported"), and the phone's own camera, photo mode and guided panorama, which the server has no counterpart of
(SERVER-OFFLOAD.md says which of those the server is to take).

## Where it stands

### The photo editor's tools (the web's `catalog.ts` against `Tool.swift`)

| Group | Tool (web) | On the phone | Missing |
|---|---|---|---|
| Crop | Crop and straighten (keystone) | — | All: the geometry matrix in the view pass, the export's crop, the overlay (`CropOverlay.svelte`), straighten by a line. Needs `EditParams.geometry` in the recipe. |
| Rendering | Tone rendering | Done | — |
| Light | Light | Done | Info on each slider (PORT.md). |
| Light | Texture, Clarity, Dehaze (`presence`) | — | The local-contrast pyramid (`local[2]`, DESIGN.md "What it costs"), then the three sliders. |
| Light | Curve | Master curve | The channel curves (R, G, B). |
| Colour | White balance | Done | — |
| Colour | Mixer | Saturation, vibrance | The per-hue bands (hue, saturation, luminance by band; `MixerBand`). The recipe already holds them. |
| Colour | Colour grading | Done | — |
| Colour | LUT (module `luts`) | — | A `.cube` file brought in from Files or the share sheet, the look pass after develop, the LUT list. |
| Effects | Black and white, colour film, grain | The look, the developers, colour film's curves, grain | Film 5a (a negative inverted by its density), 5b (stocks as files, docs/STOCKS.md, Help → Stocks), 5d (alternative processes). |
| Effects | Depth (module `depth`) | — | Lens blur and haze by distance, tap to focus. Needs a depth map: photo mode's own (the LiDAR's, in the DNG), a portrait's, or the server's. |
| Detail | Sharpening and noise | — | Milestone 6. |
| Detail | Retouch (`spots`) | — | Spots healed from a source, as the web's `RetouchSection`. |
| Lens | Lens | — | Distortion, chromatic aberration, vignetting, defringe. `CIRAWFilter` applies the file's own lens corrections already; what the user adds is the tool. |
| Masks | Masks | The sky's edge (`SkyMatte`); nothing in the UI | Milestone 5: Vision's subject and person masks, brush and gradients, a colour range, the edge controls, local adjustments through a layer; model masks from the server (below). The web's `MasksPanel`, `GradientHandles`, `LayerControls`. |
| History | History | Done | Virtual copies (module `copies`); the snapshots bar (`SnapshotsBar.svelte`), to check against the web. |
| — | Presets (`/api/presets`) | — | A preset made from an edit, applied to another; kept on the phone, and on the server when paired. |
| — | Soft proofing (module `proof`) | — | A printer profile's proof and gamut warning. The server does it with LittleCMS; on the phone, ColorSync or the server. A view only. |
| — | The incomplete edit (`IncompleteEdit.svelte`) | — | An edit with a field the phone can't render is not rendered at all, and a panel says what is missing (DESIGN.md §4 of the server, "What an edit needs"; `tonality_color::needs`). Needed before library mode, when the phone meets the server's edits. |
| — | The readout (`Readout.svelte`), the selection bar | — | To check against the web's phone surface. |

### The server for the phone (`/api/device/…`)

| The server offers | Since | The app | Missing |
|---|---|---|---|
| Pairing, capabilities, unpairing | #37 | Done (`YourServer`, `Server`) | The `video` capability in `Capabilities` (SERVER-OFFLOAD.md, "Capabilities"). |
| Footage: a take's files into the videos folder | #38, #41 | Done (`FootageQueue`, Takes) | — |
| A take developed on the server | #47 | — | ONE-APP.md step 8: Settings → Develop (on this phone, on my server, or ask); progress; Save to Photos from the server's movie. |
| A clip rendered through its edit | #46 | — | SERVER-OFFLOAD.md, "In the app": Render on your server, the edit translated, the job polled, the file brought back in the background. |
| A timeline exported on the server | planned (`timelines/export`) | — | The project as the phone keeps it, sent; the export brought back. |
| Steadying on the server | VIDEO.md step 7 | — | Waits on the server. |
| Model masks (helper mode) | DEVICES.md step 2 | — | Waits on the server: claims, uploads, masks by name. |
| Full-resolution exports and batches | DEVICES.md step 3 | — | Waits on the server. |
| Library mode | DEVICES.md step 4 | — | Waits on the server: browse the server's folders, develop from its proxy, save into the photo's history (`If-Match`). |
| Merges | DEVICES.md step 5 | The phone merges on its own (Stitch, PhotoMerge) | Waits on the server; `TestSets/pano-trees` checks the two. |
| Photo mode's shots | none planned | — | The owner's call on where photos go on the server. |

**The keystone:** the translation `EditRecipe` ↔ `EditParams` in `Server` (SERVER-OFFLOAD.md, "The edit the
server takes"). A clip's render, the masks, the exports and library mode all send an edit; none can start before it.
Process 2 is the server's develop math, so the fields map one for one, and fields the phone doesn't know are kept,
never dropped (DESIGN.md, "The edit format").

### Video

| | The phone | The server |
|---|---|---|
| Takes developed | On the phone (`MosaicDevelop`); **full size swaps red and blue at green sensels** (SERVER-OFFLOAD.md, "A defect") | On the server (#47), the phone's own WGSL on wgpu |
| Clips, the grade's still, sound | Done | Done (#45, 3c) |
| Timelines, export | Done (`VideoEditor`, `StorylineComposition`) | Done (#50, module `video-editor`); the phone's route planned |
| Steadying | Two kinds, on the phone | VIDEO.md step 7 (`video-steady`) |
| HEVC encoding, Apple Log 2, ProRes RAW | HEVC through AVFoundation; the ProRes RAW decoder is in `RawIngest` (from the clean room) | VIDEO.md step 8 (`video-formats`) |
| Projects shared | On the phone only (`Documents/Timelines`) | On the server only |
| The phone's editor, by itself | — | Trimming by dragging; a clip's own trim and speed; fades between clips; rolling shutter by the motion (VIDEO-EDITOR.md, "Next") |

## The steps

Each is a pull request, installed on the owner's phone when pushed. Sizes: S a day, M a few days, L a week or more.
The order puts what is wrong before what is missing, then what unlocks the most, then the web editor's tools in the
order of its strip.

| # | Step | Size | Done when |
|---|---|---|---|
| 0 | **Correctness.** The recorder's deadlock at the end of a take (fixed 2026-12-14, with the merge's memory); the full-size develop kernels (`rcd_conv_tile`, `rcd_hlg_biplanar`) fixed in tonality-editor's `perf/rcd-fill-tile`, their MSL regenerated by `dev/sync-kernels` | M | tonality-nle's two failing tests pass on the kernels; a take's full and half size agree within a code |
| 1 | **The edit translation.** `Server/EditTranslation.swift`: recipe → `EditParams` JSON and back, unknown fields kept (*built 2026-12-14*, tested against the server's JSON on Linux); an evidence case renders one edit here and on the server (`/api/debug/parity`) within the bounds (*to do*: needs a device token for the Mac and `parity_uploads` on) | M | the case passes against the owner's server for the recipe's every field |
| 2 | **What the server already takes.** `Capabilities.video`; Develop on my server (ONE-APP step 8); Render on your server for a clip (SERVER-OFFLOAD.md's four steps); background downloads with a notification (*built 2026-12-14*, SERVER-OFFLOAD.md "In the app"; to be tried on the owner's phone against the owner's server) | M | a take develops on the server and its movie saves to Photos; a graded clip rendered there plays on the phone |
| 3 | **Crop and straighten.** `geometry` in the recipe, the view pass's matrix, the export's crop, the overlay and keystone | M | the web's `CropSection` cases render alike; History summarises it as the web does |
| 4 | **Presence, the channel curves, the per-hue mixer.** The local-contrast pyramid in Metal; the curves and bands in the UI from the recipe's fields | M | parity cases for Texture, Clarity, Dehaze, each channel curve and each band |
| 5 | **Detail, Lens, Retouch.** Sharpening and noise (milestone 6); the four lens corrections; spots | L | parity cases; the lens tool reads a file's own corrections as the server does |
| 6 | **Masks.** Milestone 5: Vision's masks and the sky's edge as layers, brush and gradients, a colour range, edges, local adjustments; the web's `MasksPanel` on the phone | L | a mask layer's adjustment renders as the server's; the owner's sky photo as the first case |
| 7 | **Model masks from the server.** Helper mode once DEVICES.md step 2 lands: claims, uploads, masks by name, cached rasters; "Sky (from your server)" | M | the server's sky on a camera that isn't an iPhone's |
| 8 | **Depth.** Lens blur and haze from photo mode's LiDAR map, a portrait's depth, or the server's depth mask; tap to focus | M | the web's depth cases on a photo-mode DNG |
| 9 | **Film's rest, and LUTs.** Negatives (5a), stocks as files (5b, docs/STOCKS.md), alternative processes (5d); `.cube` files from Files | M | the server's film cases; a LUT renders as the server's look pass |
| 10 | **History's extras and the edit's rules.** Presets, virtual copies, the snapshots bar; the incomplete-edit panel driven by `needs`; Info on every slider; the readout | M | an edit from the server with a field the phone lacks shows the panel and renders nothing |
| 11 | **Exports and batches on the server, then library mode.** DEVICES.md steps 3 and 4 as the server lands them | L | a full-size export comes back; a photo in the server's folder is edited from the phone into its own history |
| 12 | **Video shared.** A timeline exported on the server; projects kept on the server so a cut started on the phone is finished in the browser (ONE-SERVER.md step 10); steadying and formats on the server as steps 7 and 8 land; the phone's own trim by dragging, a clip's trim and speed, fades | L | the same project renders alike on the phone, the server and the browser |
| 13 | **Merges both ways.** HDR merge, focus stack and HDRI on the phone from `tonality-merge`'s math; the phone's placing and seams to the server; `pano-trees` on both | L | the trees merge alike on both, within the bounds |
| 14 | **Soft proofing**, if the owner wants it on a phone: ColorSync's proof, or the server's table | S | the web's proof case |
| 15 | **Release.** ONE-APP.md step 12 | M | TestFlight from a release tag |

Steps 1 and 2 need the owner's server deployed with #46, #47 and #50. Steps 3 to 6, 8 and 9 need nothing but the
phone and the server's test cases. Steps 7, 11 and 12 wait on the server's own steps, named in each.

## A drive as the library (asked 2026-12-14)

The owner asked whether OpenGateLab's external SSD (its takes written to a folder chosen in Files, kept as a
security-scoped bookmark) made it into the app. It did not: Tonalité records under `Documents/Takes`, keeps its
timelines, clips' edits, exports and merges under Documents too, and reads a drive only through the Files picker
(Merge photos, Add videos). The owner's idea: a drive for the large sets (movies, panoramas), which also carries the
edits to another machine instead of the network. What it would take, as a step of its own:

- **A chosen folder** (Settings → Storage): a bookmark, as the lab kept it; when the drive is there, takes,
  developed films, exports and merges are written to it, and read from it; when it isn't, the phone's, with the
  lab's line ("the drive is not there: takes go to this iPhone").
- **The edits beside the files**, in the server's own forms: a clip's edit as `ClipEdit` JSON, a timeline as the
  project JSON, a photo's edit as its sidecar (`ServerEdit`, built today), so the server mounts the drive as a
  footage root and reads everything without an upload, and the Mac's editor too.
- **What stays on the phone**: the library's index and thumbnails (rebuilt from the drive), the Keychain.
- **The costs**: a security-scoped folder is slower than Documents for many small files (a take's `frames.csv`,
  the mosaic's JSONL), and a take recording at 400 Mbit/s onto a drive through the port is the lab's measured case
  (tonality-nle's HANDOFF), not a new one.

Not started: the owner's call on whether it comes before or after the steps above.

## Open questions for the owner

- **Photos on the server.** Where photo mode's shots and the phone's merges go when sent (SERVER-OFFLOAD.md). Until
  decided, photos stay on the phone.
- **Order.** The web editor's tools first (steps 3 to 6), or the server's work first (steps 2, 7, 11)? The table
  puts the server's existing routes first because they are built and waiting, then the tools.
- **Soft proofing on a phone.** Step 14 is in only if wanted.
- **Merges.** On the phone, on the server, or both (step 13)? The phone's panorama is built; the server has the
  math for HDR, focus stacks and HDRIs.
- **A drive as the library** (above): wanted, and where in the order?
- **Still open from the video plans:** an SDR clip in an HLG render, and the HDR shoulder (VIDEO.md, "Open questions").
