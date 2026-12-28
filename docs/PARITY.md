# Parity with the server

*The work left for Tonalité for iPhone to do what Tonalité's server (LeoSavard/tonality-editor) does, and to use
what the server does for a phone. Written 2026-12-14 from PORT.md's map, DESIGN.md ("Your own server"),
SERVER-OFFLOAD.md, the server's MODULES.md, VIDEO.md and ONE-SERVER.md, and its routes (`crates/api/src/lib.rs`).*

Parity has three sides, and each has its rule:

- **The photo editor.** Every tool of the web editor's phone surface, on the phone, with the same words, order and
  math (PORT.md, "The rule"). Each tool's render is held to the server's by Tonalité's bounds (mean ΔE2000 ≤ 0.5,
  p99 ≤ 2) through an evidence case (docs/CI.md), and the whole develop step to the server's own pass, sample by
  sample (ΔE2000 ≤ 0.1, an edit's mean ≤ 0.02), by the `develop` reference vectors on every machine (docs/TESTING.md,
  "The whole develop").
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
| Crop | Crop and straighten (keystone), Upright | Done (2026-12-14) | — |
| Rendering | Tone rendering | Done | — |
| Light | Light | Done (Info on each slider, 2026-12-15) | — |
| Light | Texture, Clarity, Dehaze (`presence`) | Done (2026-12-14) | — |
| Light | Curve | Done | — (the web has one curve) |
| Colour | White balance | Done; the server's own model where the camera that made the working image is known, the re-adaptation where not (2026-12-26, "Numerics"); the eyedropper (2026-12-26: `WhitePick`, the web's `pickWhite`) | — |
| Colour | Mixer | Done: a RAW's on the scene's light (the server's `Mixer::scene`), a developed file's in OKLab; Primaries (2026-12-15: red, green and blue hue and strength, a white-keeping 3×3 after the white balance, `Primaries.matrix`) | — (a RAW's mixer from before `scene`, in OKLab after the tones, renders there since 2026-12-15: `EditRecipe.mixerScene`, evidence `develop.raw-mixer-after-tones`) |
| Colour | Colour grading | Done | — |
| Colour | LUT (module `luts`) | A `.cube` file brought in from Files (kept on the iPhone by its hash, as the server keeps it), None or one of those kept, Amount, Built for (sRGB, Rec.709 video, Display P3); the look after everything else on the screen, in the loupe, the thumbnail and the export (2026-12-15); a `.cube` shared from another app (2026-12-16) | A LUT the edit names fetched from the user's server (`GET /api/luts/{id}`) when this iPhone hasn't it |
| Effects | Black and white, colour film, grain | The look, the developers, colour film's curves, grain; a scanned film negative (Film negative, Pick the film base, Film contrast γ; its base and balance started from the photo; 2026-12-15). A black-and-white stock from its file (5b, 2026-12-15), read and refused as the web's, rendered by the reference and by Metal, with its screens (Stock: None or one of those kept, Import a stock file…, Export the file, Remove, the missing-stock warning and the incomplete-edit panel's Import its stock file…); under a mask layer, Blacks and Whites give the stock's curve the layer's own steepness, as the web's (2026-12-16); colour film's halation and grain per dye layer (2026-12-16) | A colour (reversal) stock rendered (the web's `slide.rs`: its file is read and checked here, not rendered); a stock fetched from the user's server. (5d, alternative processes: Print's cyanotype and tintype, built with black and white.) |
| Effects | Depth (module `depth`) | Done (2026-12-15): lens blur and haze by distance from a depth map the caller gives (`DepthMap`; the photo's own is read by `ImageDecoder.photoDepth`: a portrait's disparity, photo mode's LiDAR map), in the reference and in Metal, on the screen, in the loupe and in the export; the translation both ways, `missing(depth:)`, History's words; the Depth tool (Lens blur Amount, Focus distance, Depth of field, Tap to focus, Haze; 2026-12-15), the exports, Depth in History's sections, a copied look and a preset | A depth map from the server's model for a photo without its own. |
| Effects | Channels | Done (2026-12-24): the four columns, the finished picture and the photosites, the background and no fill; the reference held to the server's GPU, the translation both ways, History's words. The app and Metal not yet compiled on a Mac | Photosites on a RAW only Core Image reads: the phone doesn't know its camera's colour |
| Detail | Sharpening and noise | Done (2026-12-15), with a mask layer's own sharpness and noise reduction | — |
| Detail | Retouch (`spots`) | Done (2026-12-15): Heal (Poisson membrane on a disc, in log light), Clone and Red eye, first of all the passes, in order; a tap with a tool armed adds a spot, its source chosen where the surroundings look most alike (`RetouchFilter.chooseSource`); the marks over the photo drag. Red eye judges red on the phone's balanced decode (the server on camera light under the as-shot multipliers: the same ratio). | — |
| Lens | Lens | Done (2026-12-15): Distortion, chromatic aberration and vignetting from a DNG's own opcodes (`ImageDecoder.lensProfile`), 0…200 % each, the frame zoomed just enough to stay filled; defringe (purple and green, with their hue bands). The decode leaves the lens uncorrected, as the server's does, so the tool is the only correction. | The server's Sony and Fujifilm tables and the lensfun database, so a Sony ARW or a Fujifilm RAF shows "No lens profile in this file"; an edit whose `lens.profile` isn't `dng` counts as missing. |
| Masks | Masks | Brush, linear and radial gradients, colour range with uniformity; ML-assisted masks: the subject (Vision), the sky (Apple's matte, its edge refined), skin and hair (Apple's mattes); a layer's Amount, Invert, Show, Exposure, Contrast, Whites, Blacks, Temperature, Tint, Saturation (2026-12-15); a layer's Highlights, Shadows, colour mixer, curve, Sharpness and Noise reduction (2026-12-15); a layer's edge: Edge width, Feather, Shift (2026-12-15) ; a depth layer on the photo's own map, with its band of distance (Near edge, Far edge, Feather; 2026-12-16); a colour range kept to skin (On skin, 2026-12-16) | Face and body skin, clothes, any camera's sky and depth for a photo without a map (the server's models, below); Refine edges. |
| History | History | Done; the snapshots bar and virtual copies (2026-12-15) | A copy of a photo on your server (the server's `copies` routes). |
| — | Presets (`/api/presets`), copy and paste the look (`LookTools.svelte`) | Done (2026-12-15) | Kept on the phone (`PresetStore`, the web's file through Files and the share sheet); on the server too when paired: waits on the server, whose presets a paired phone can't reach (a device's token opens `/api/device/…` only; it needs `/api/device/presets`). |
| — | Focus peaking (View) | Done (2026-12-16): the web's measure on the file at full resolution, a tile at a time, pooled to the screen's picture; Focus peaking and Subject in View; evidence `focus.energy-128x96`, `focus.pooled-50x37` | Each face's eyes rated for sharpness (`rateEyes`: needs the faces' landmarks, which the phone's masks don't keep yet). A photo on the server, whose file isn't on the phone: no chip there. |
| — | Soft proofing (module `proof`) | — | A printer profile's proof and gamut warning; a view only. The server does it with LittleCMS. Apple's frameworks can't follow the web's options from Swift (2026-12-15: `CGContext`'s rendering intent is ignored through a printer profile, perceptual, relative, saturation and absolute alike, and the per-step intents of `CGColorConversionInfoCreateFromList` aren't in Swift), so it waits on the owner's choice (DESIGN.md, "Open questions"). |
| — | The incomplete edit (`IncompleteEdit.svelte`) | An edit needing what the phone lacks (a server's edit with a part the phone can't render, `ServerEdit.missing`; a LUT or a stock whose file isn't on the iPhone) isn't shown: the panel names each, offers Import its .cube file…, and Edit without it/them, a new version without those parts (`ServerEdit.without`); 2026-12-15 | A missing stock, once stocks are files; a server's LUT fetched from it. |
| — | The readout (`Readout.svelte`), the selection bar (`SelectionBar.svelte`) | The selection bar done (2026-12-15) | The selection bar: Select in Recent, then Paste look or Apply preset to every photo chosen, each a new version in its history (a photo on the server is left out, with its reason). The readout is the web's desktop surface only (`SidePanel.svelte`): its phone surface has none, so neither has the phone, which keeps the clipping line under the histogram. |

### The server for the phone (`/api/device/…`)

| The server offers | Since | The app | Missing |
|---|---|---|---|
| Pairing, capabilities, unpairing | #37 | Done (`YourServer`, `Server`) | The `video` capability in `Capabilities` (SERVER-OFFLOAD.md, "Capabilities"). |
| Footage: a take's files into the videos folder | #38, #41 | Done (`FootageQueue`, Takes) | — |
| The room left for footage (`footage.space`; a `507` past it) | e35d8cc (2026-12-15) | Done: shown under Send in Takes; a take or Send all larger than it refused before sending | — |
| Where files go, by kind (`/api/device/storage`) | S-72 (2026-12-26) | Done (2026-12-27, on one sheet since 2026-12-28, `WhereFilesGoView.swift`; DESIGN.md, "Before anything goes, where it goes"): the server's words before each send | — |
| A take developed on the server | #47 | Done (step 2: Develop on my server, its progress, the film brought back) | — |
| A clip rendered through its edit | #46 | Done (step 2: Render on your server, the edit translated, the job followed, the file brought back in the background) | — |
| A timeline exported on the server | #50, #54 | Done (2026-12-16, `TimelineOnServer.swift`): by the saved timeline's id with the phone's clip edits, or sent whole; pending takes developed first; transforms, overlays and titles where the capabilities say so | — |
| Steadying on the server | VIDEO.md step 7 | — | Waits on the server. |
| Model masks (helper mode) | DEVICES.md step 2 | — | Waits on the server: claims, uploads, masks by name. |
| Full-resolution exports and batches | DEVICES.md step 3 | — | Waits on the server. |
| Library mode (*pulled forward 2026-12-14*: the owner asked for the phone to edit on proxies of the server's files) | DEVICES.md step 4 | Built on the phone: `ServerPhotos.swift` (the browser, the server's history as the phone's), `EditorModel.openServer` and `saveToServer`, `Decode/ProxyDecode.swift`, `ColorScience/CameraColor.swift`, `Server/Library.swift` | The server's side is live (2026-12-15, SERVER-OFFLOAD.md); the owner ticks `library` per device in Settings → Devices. Then: the loupe at 1:1 (`POST …/loupe`), exports of a server photo (step 3's), labels, deletions and checkouts in History sent up, the half-second draft, and the server's clips on their proxies (its clip list is now a page with tags, VIDEO.md "The library"). |
| Merges | DEVICES.md step 5 | The phone merges on its own (Stitch, PhotoMerge) | Waits on the server; `TestSets/pano-trees` checks the two. |
| Photo mode's shots | none planned | — | The owner's call on where photos go on the server. |

**The keystone:** the translation `EditRecipe` ↔ `EditParams` in `Server` (SERVER-OFFLOAD.md, "The edit the
server takes"). A clip's render, the masks, the exports and library mode all send an edit; none can start before it.
Process 2 is the server's develop math, so the fields map one for one, and fields the phone doesn't know are kept,
never dropped (DESIGN.md, "The edit format").

### Video

| | The phone | The server |
|---|---|---|
| Takes developed | On the phone (`MosaicDevelop`); full size: the server saw red and blue swapped at green sensels, which doesn't reproduce on a Mac's GPU (2026-12-15, `RawIngestTests`; SERVER-OFFLOAD.md, "A defect"); the phone's GPU is untested | On the server (#47), the phone's own WGSL on wgpu |
| Clips, the grade's still, sound | Done | Done (#45, 3c) |
| Timelines, export | Done (`VideoEditor`, `StorylineComposition`) | Done (#50, module `video-editor`); the phone's route planned |
| Steadying | Two kinds, on the phone | VIDEO.md step 7 (`video-steady`) |
| HEVC encoding, Apple Log 2, ProRes RAW | HEVC through AVFoundation; ProRes RAW through Apple's decoder on the device (tonality-nle's spec, decision O4); the clean-room decoder is the server's (`tonality-nle-prores-raw`) | VIDEO.md step 8 (`video-formats`) |
| Projects shared | Done (2026-12-16, `TimelineSync.swift`): every timeline shared with your server, merged item by item, live by the event stream | The same timelines, with their history |
| The phone's editor, by itself | Trimming by dragging, sounds apart, Transform, overlays, titles, the waiting area (2026-12-16); a clip's speed and fades (2026-12-17) | Dissolves between clips; rolling shutter by the motion (VIDEO-EDITOR.md, "Next") |

### Constants held to the server

The server writes its pipeline's constants to `contract/server/pipeline.json` (its worker's `contract` test;
`dev/peer --contract` copies it here) and `Tests/ServerTests/PipelineContractTests.swift` holds the phone's own to
it, by path, within 1e-9, each difference named with both values (PEER.md, "The rule", 5; S-42, P-44). The same
test writes `contract/phone/pipeline.json` from the phone's constants (`TONALITE_CONTRACT_WRITE=1`, as the timeline
example), only the keys the phone implements, and the server's `the_phones_pipeline_is_the_servers` holds that to
its own. A process version bump or a new constant changes both files in the same PR, or the other side's test fails.

Held today (all agree with the server at b7cff3b, its `main` after its PRs #77 and #78, within the test's 1e-9;
every literal the phone types is the server's digit for digit, the one derived matrix named below within 5e-11):
`process.version`, `process.clarity`, `process.cameraToneMap`; `develop.mapLong`; `develop.localContrast`,
`develop.tone` (`baselineEv` is `CameraColor.standInBaselineEV`, which `ImageDecoder.standInBaselineEV` reads),
`develop.light`, `negative`, `defringe`, `mixer`, `film`, `masks`, `haze` whole; `camera` whole (`baselineEv` again,
`blackEv` and `whiteEv` `Tone.cameraBlackEV`/`cameraWhiteEV`, `captureScale` `HLG.captureScale`, which
`RawDeveloper.toOutput` scales by); `levels` whole (`TopOfRange.bins`, `floor`, `share`, `relief`, `declared`;
`Levels.shortOfDeclared`, `clipOfObserved`, `clipCap`); `ingest` but the worker's three generations
(`RawDecode/IngestConstants.swift`, the one place the passes read their literals from: `hiliteHeadroom`,
`hilitePyramidWeights`, `desaturation`, `softWhite`, `reduceLumaEdges`, `reduceSaturationEdges`, `reduceGain`,
`assembleAlphaGain`, `rcdEpsilon`, `rcdLowPassEpsilon`, `rcdClamp`, `hotPixelRatio`, `hotPixelFloor`);
`whiteBalance` whole (`WhiteBalance.planckianU`/`planckianV` as [a₀, a₁, a₂, 1, a₃, a₄], `normalFactors`,
`tintScale`, `temperatureRange`, `inverseScan` in mired, `goldenIterations`); `tone` whole (`Tone.greyEncoded`,
`headroomStops`, `shoulderOrder`, `blacksRange`, `whitesRange`, `lutSize`; `srgb` from `SRGB.linearLimit`,
`encodedLimit`, `slope`, `scale`, `offset`, `gamma`, which `Tone.encode`/`decode` and `SRGB`'s own functions read);
`colour` whole (`luma2020`; `OKLab.toLMS`, `fromLMS`, `lmsToLab`, `labToLms`; `JMh.inRows`, `outRows`, its seven
viewing factors and `mixCentres`; `ColourSteps.rec2020ToAP1`, `ap1ToRec2020`, `gcThreshold`, `gcLimit`, `gcPower`,
`gamutGrow`, `gamutSteps`, `hueHoldEpsilon`; `ChromaticAdaptation.bradford`, `WhitePoint.d65`/`d50`,
`CameraProfile.proPhoto`'s primaries; `rec2020ToP3` and `rec2020ToSrgb` from `DisplayMatrices`, the server's ten
digits copied, which the develop computes with ("Numerics"); and `xyzToRec2020` derived from `RGBColorSpace`'s
primaries, where the server types ten digits); `parity` (`Parity.meanLimit`/`p99Limit`,
`Parity.lab`, `DeltaE.definition`, `Parity.p99IndexRule`: the phone's harness, `Lab.swift`, `DeltaE.swift`,
`PictureDifference` and `Evidence.swift`'s percentile through `Parity.p99Index(_:)`, is that definition). A `Float`
constant is written as its shortest decimal, as the server writes its `f32`s, so `0.985` compares equal to `0.985`.

The server's keys the phone does not implement, so neither writes nor checks:

| Key | Server | Why not |
|---|---|---|
| `process.cameraPoints` | 12 | No constant on the phone marks the camera-points cutover (`ServerEdit.unsaidProcessVersion`, 12, is what an older server writes: another thing). |
| `ingest.generation`, `ingest.metaRevision`, `ingest.cameraGeneration` | 9, 8, 2 | The worker's caches of proxies and metadata; the phone has none. |
| `develop.mapLayers` | 4 | The phone binds its whole-frame maps by name, not as a counted set. |
| `develop.grading.gradeChroma`, `gradeLightness` | 0.06, 0.15 | The phone has the same numbers, as literals in `Develop.swift` (the grade's wheels), not named constants. |
| `develop.sky.*` (`far`, `farReach`, `rough`, `green`, `skyDrop`, `band`, `neighbourhood`) | | The server's sky found from the depth map (`tonality_engine::sky`); the phone's `SkyMatte` has constants of its own, none of these. |
| `parity.meanDeltaE2000`, `parity.p99DeltaE2000` | 0.5, 2.0 | The same two bounds under their older names; the phone writes each once, as `parity.meanLimit` and `p99Limit`. |

### Numerics

The phone's pipeline is held to the server's reference renders, and those are made on Vulkan (an NVIDIA RTX 4000
Ada, `dev/reference`), where the maths is IEEE's. So the phone keeps the same semantics, and spells each formula as
the server's WGSL spells it (2026-12-26; PEER.md P-80):

- **Relaxed math, not fast and not safe.** The Metal compiler's default is fast math: reassociation and contraction,
  NaN and infinity assumed away, `pow`/`exp2`/`log2` the fast variants. The phone compiles every shader *relaxed*:
  each `.metal` in `Sources/Render/Shaders` begins with `#pragma METAL fp math_mode(relaxed)`, the kernels compiled at
  run time from the server's WGSL (`MetalKernels/Kernels.swift`) get `MTLCompileOptions.mathMode = .relaxed` (iOS 18 /
  macOS 15 on, below the phone's floor), and both Xcode projects set `MTL_MATH_MODE = RELAXED`. The project setting
  reaches only the shaders an app target compiles itself: TonaliteKit's are a SwiftPM resource (`Render`,
  `resources: [.process("Shaders")]`, loaded with `makeDefaultLibrary(bundle:)`), compiled with the compiler's
  defaults and no way to pass a flag, so the pragma governs them; it takes precedence over any flag (Metal Shading
  Language Specification, "Floating-point math mode"). Relaxed means: no NaN or infinity assumed away (an infinity or a
  NaN that arises is kept, as the server's Vulkan renders keep theirs), while reassociation and contraction stay
  permitted, as the server's Vulkan drivers also contract; wgpu's own Metal backend compiles its MSL the same way
  (`MTLMathMode::Relaxed`). Not *safe*: measured on the owner's Mac (AMD Radeon Pro 5500M, `DevelopKernel` on
  4224 × 3024, median of 20 runs, 2026-12-26), safe made the develop 1.8–2.8× slower — a RAW with every control
  41–43 → 106–112 ms, film 63–66 → 120–129 ms, black and white 55–61 → 112–116 ms, a neutral RAW and a developed file
  unchanged at about 32 ms — for no measured gain: over the 56 evidence cases the mean ΔE2000 against the Swift
  reference averages 0.0015 under either mode, and no case differs between them by more than 0.00002. Relaxed runs at
  the times `main` had. Neither mode touches the transcendental functions: in the AIR, `pow`, `exp2` and `log2` remain
  `air.fast_pow`, `air.fast_exp2` and `air.fast_log2` under safe as under relaxed. Precise ones would need the compiler
  flag `-fmetal-math-fp32-functions=precise` (Xcode's `MTL_MATH_FP32_FUNCTIONS`; at run time
  `MTLCompileOptions.mathFloatingPointFunctions = .precise`), untimed, left for the owner.
- **No `half` arithmetic, no `fma`.** Shaders compute in `float`; textures of `half` are read into `float` and written
  back. Neither side calls `fma` by name; what the two compilers contract on their own is left to them (relaxed mode
  allows contraction, as Vulkan's drivers do), and is part of the bound the vectors are held within.
- **`exp2`, `log2`, `pow` as the server writes them**, including `sign(x) * pow(abs(x), 1.0/3.0)` for the signed cube
  root (`cbrt_signed`; the Swift reference too, not Foundation's `cbrt`), `x * x * x` for the light ramp's cube, and
  `n = max(order, 1.000001)` in `straight_stops`.
- **Clamps as the server's.** `srgb_encode1`/`srgb_decode1` clamp to 0…1; `tone_encode` to 0…max(headroom, 1);
  `tone_decode` passes white only with headroom; the user's curve continues past 1 only with headroom
  (`user_curve`), a layer's whatever the screen (`layer_curve_at`); the alpha channel's opacity (`site_alpha`) is
  clamped after encoding; the display curve's encode is deliberately unclamped (`tone_display_curve_in`).
- **Tables interpolated by hand**, two texels and a `mix`, as the server does (`lut_sample`, the look's 3D LUT), not a
  sampler's filtering, so the arithmetic is the same on both. The one hardware sample left is the density map's
  bilinear read on the server, which the phone writes out as the four texels and two `mix`es.
- **Map coordinates** `at / k - 0.5`, dividing by `k` (the frame's pixels per map texel), not multiplying by a
  reciprocal: `RegionMap.scale`, `HazeTexture.scale` and `DensityTexture.scale` hold `k` as the server's `map_texel`
  does.
- **`mix`** is `a + (b - a) * t` on both (WGSL's definition; Metal's and the Swift reference's), not `a * (1 - t) +
  b * t`.
- **The develop ends in the display's space**, as the server's `output_transform` leaves it (2026-12-26): Display P3
  on screen, the file's space (sRGB, Display P3 or Rec. 2020) on export, Rec. 2020 for a video frame
  (`DevelopParameters.display`). Present and the histogram convert nothing for the develop's output; the channels'
  finish and the look read the picture there with the server's own matrices for that display (`Channels::uniform`'s
  `to_srgb`, `LookLut::uniform`'s `to_lut`). Before, the develop went to Display P3, clamped, and came back to
  Rec. 2020, and Present went to P3 again: one more matrix each way than the server, in half precision. The one
  picture Present shows that never went through the develop, the camera's rendering beside the edit
  (`ImageDecoder.cameraTexture`, linear Rec. 2020), Present takes to the screen's space itself, with the same constant
  (`PresentSource.rec2020`; the evidence case `present.rec2020-to-p3-half-stop`). A graded video frame did change with
  this: it was held to Display P3 (the develop's old end) and is held to Rec. 2020 now, the container's gamut, as the
  server's `worker/src/timeline.rs` grades it; the frame goes on to HLG in Rec. 2020's primaries either way.
- **The global white balance is the server's model where the camera is known** (the owner, 2026-12-26). The server
  resolves the camera's multipliers and its matrix at the edit's white (`camera::resolve`, `pack_with`) and the shader
  applies them to camera RGB; the phone has the working image, developed at the as-shot white, so where the camera
  that made it is known (the phone's own decode of a mosaic, a server's proxy: `DecodedImage.balance`) its develop
  applies the one matrix that takes that image to the server's rendering at the chosen white
  (`CameraColor.rebalance`: the target's resolution over the inverse of the as-shot's, the baseline exposure
  cancelling), the same uniform the kernel took before. Where the phone has no such camera (a RAW Core Image decoded,
  a developed file) the working image is re-adapted from the as-shot white to the chosen one as before
  (`ChromaticAdaptation.rebalance`, Bradford held on the working space's green): the same matrix for a camera whose
  RGB is Rec. 2020's, a model of its own otherwise. The mask layers' own white is unchanged (the owner's L1: a
  diagonal in Bradford's cone space, `MaskParameters`). Measured by the develop vectors' white-balance edits: the
  `balance` group's camera is of a real one's shape (docs/TESTING.md, "The whole develop"). A white picked from a
  colour follows the model that renders: the film negative's starting white, which makes the inverted picture's mean
  grey (`setNegative`), is the camera's own neutral where the camera made the image
  (`CameraColor.white(neutralising:developedAt:)`: the mean back to camera RGB through the inverse of the proxy's
  matrix, then the server's `neutral_xy`; `DevelopParameters.white(neutralising:asShot:camera:)`), the re-adaptation's
  inverse where not; the old pick under the new model left the mean ΔE 1 to 5 from grey on the owner's cameras.
  Photos already edited on the phone with a white balance of their own open rendered by the new model: up to ΔE 5.7
  apart from before at −1500 K on the vectors' camera, the owner's decision (L9).
- **The display matrices are the server's digits.** `ColorScience/DisplayMatrices.swift` copies `REC2020_TO_P3` and
  `REC2020_TO_SRGB` from `crates/color/src/mat.rs` (ten digits), and inverts them as `mat::inverse` does, operation
  for operation; the phone's own derivation from chromaticities is within 5 × 10⁻¹¹ of them
  (`DisplayMatricesTests`), and stays only for spaces the server has no constant for. `HEADROOM_STOPS` is written
  `2.47393118833241`, `tone.rs`'s digits, in the Swift reference (`Tone.headroomStops`), and the server's `tone.wgsl`
  moves from its nine digits to the same (the same f32 either way); Develop.metal has no literal of its own, it reads
  the uniform.

## The steps

**The order is the owner's (2026-12-14):** the server complements the phone, so the features are built out in the
app, one at a time, in the order of the web editor's strip; the server joins a step only where the phone hasn't the
compute to do a professional-quality job, and then as that step's own offload, not as a step of its own. Steps 1 and
2 came before that rule: they are what the server already offered, built first so the keystone (the translation)
existed. Each step is a pull request, installed on the owner's phone when pushed. Sizes: S a day, M a few days, L a
week or more.

| # | Feature | On the phone | On the server, where the phone can't | Size | Done when |
|---|---|---|---|---|---|
| 0 | **Correctness** | The recorder's deadlock at the end of a take (fixed 2026-12-14); the full-size develop's colour (`rcd_conv_tile`, `rcd_hlg_biplanar`): measured right on Metal (2026-12-15: `RawIngestTests`, and tonality-nle's two tests through wgpu on Metal, full and half size 1 code apart at worst), and on the server's software Vulkan (lavapipe), wrong only on its NVIDIA Vulkan driver, which miscompiled a store by index into a vector; fixed in the WGSL and the phone's kernels regenerated (2026-12-16; SERVER-OFFLOAD.md, "A defect") | — | M | the owner's take at full size on the phone |
| 1 | **The edit translation** (*built 2026-12-14*) | `Server/EditTranslation.swift`: recipe ↔ `EditParams` JSON, unknown fields kept | The evidence case against `/api/debug/parity` (*to do*: `parity_uploads` on) | M | the case passes for the recipe's every field |
| 2 | **What the server already takes** (*built 2026-12-14*, live-tested) | Develop on my server; Render on your server; background downloads; HEVC asked for where the server offers it | The routes themselves (#46, #47, #53) | M | tried on the owner's phone |
| 3 | **Crop and straighten** (*built 2026-12-14*) | `geometry` in the recipe, the map in the present pass, the export's warp, the overlay, History's words, the translation, Upright (Level, Vertical, Full) with the line finder (`Upright.swift`) | None: the phone's GPU does it | M | the web's `geometry.rs` cases pass here (they do); the owner tries it on a photo |
| 4 | **Texture, Clarity, Dehaze** (*built 2026-12-14*) | The local-contrast map's second band and the haze map in Metal (`LocalMap.metal`, `Haze.metal`), their plain-Swift references, the three sliders in the Light group, History's words, the translation. (The channel curves and the per-hue mixer this step once named: the web has no channel curves, and the bands were already on the phone.) | None: the phone's GPU does it | M | the Mac's evidence cases `develop.texture-clarity-*` and `develop.dehaze-*` (they pass); the owner tries it on a hazy photo |
| 5 | **Detail, Lens, Retouch** (*Sharpening and noise, Lens, Retouch built 2026-12-15*) | Sharpening and noise: the wavelet denoise in a stabilized opponent space and the Richardson–Lucy sharpening in Metal (`Detail.metal`, `DetailKernel`), their plain-Swift reference (`Develop/Detail.swift`, with the noise model's estimate), the Detail group's four sliders, History's words, the translation. Lens: the radial model, the fill zoom, the bicubic remap and the defringe in Metal (`Lens.metal`, `LensKernel`), their reference (`Develop/Lens.swift`), profiles from a DNG's opcodes, the loupe's tile decoded with the margin the remap reads, the Lens group (On/Off, a strength per curve, Defringe). Retouch: the spots in Metal (`Retouch.metal`, `RetouchKernel`) and their reference (`Develop/Retouch.swift`), first of all the passes; the Retouch tool (Heal, Clone, Red eye; Size, Feather, Opacity; the list) and the marks over the photo (`RetouchOverlay`) | None foreseen: full-size noise reduction is a few passes on the phone's GPU, in tiles | L | the Mac's evidence cases `detail.denoise-128x128`, `detail.sharpen-128x128`, `detail.both-128x128`, `lens.remap-128x96`, `lens.defringe-128x96`, `retouch.spots-128x96`; the lens tool reads a file's own corrections as the server does |
| 6 | **Masks** (*brush, gradients, colour range and the light and colour a layer adds built 2026-12-15*) | Built: the layers in the recipe (`Develop/Masks.swift`: `MaskLayer`, `MaskGradient`, `Stroke`, `ColorRange`, the reference raster `MaskRaster` and what a layer adds, `MaskParameters`/`MaskMix`, taken by `Develop.apply`), the masks in Metal (`Masks.metal`, `MaskKernel`, one slice of an array a layer) and the develop's sum over them (`Develop.metal`), the screen, the loupe and the export; History's words; the translation (what the phone doesn't render is kept); the Masks tool (`MasksPanel`, `MaskOverlay`'s gradient handles, one finger paints, Show greys what the mask leaves out in the present pass); ML-assisted masks on the phone (`ImageDecoder.modelMasks`: Vision's subject, Apple's sky, skin and hair mattes, 8-bit at the masks' size; a layer on one reads it, `ModelMask`, evidence `masks.model-128x96`), made when asked or when the edit has a layer on one; the layers' masks through the lens correction, as the web's (a gradient, the strokes and a model's mask stay on what they were drawn over; a colour range judges the corrected frame; evidence `masks.lens-128x96`); a layer's curve (Highlights and Shadows are its points at 75 % and 25 %), colour mixer and Detail in the engine, on the screen and in the export, with History's words and the translation (evidence `masks.tone-detail-128x96`, `masks.tone-detail-file-128x96`); a layer's edge (`MaskEdge`: the mask averaged down, blurred, thresholded with a smooth step, as the server's `edge_plan`; Masks.metal's `mask_edge_*`; evidence `masks.edge-128x96`), with its controls, words and translation; the handles and taps through the lens correction (2026-12-16) | The model masks the phone has no model for (hair, skin, clothes, the sky of any camera): helper mode's claims, uploads and masks by name, cached rasters, "Sky (from your server)" — once DEVICES.md step 2 lands | L | a mask layer's adjustment renders as the server's (the Mac's evidence case `masks.layers-128x96` passes); the owner's sky photo as the first case |
| 7 | **Depth** (*built 2026-12-15*) | Lens blur and haze from photo mode's LiDAR map and a portrait's depth; tap to focus. Built: the recipe's `lensBlur` and `haze`, the map refined to the photo's edges, the gather blur and the haze in plain Swift (`Develop/Depth.swift`) and in Metal (`Depth.metal`, `DepthKernel`), wired into `PhotoRenderer` and `Exporter`, the translation, History's words, the Mac's evidence cases `depth.*`; the Depth tool in Effects (`DepthPanel`: Lens blur, Focus distance, Depth of field, Tap to focus, Haze), the exports, the Depth section of presets and copied looks | A depth map for a photo without one, from the server's `depth` module | M | the web's depth cases on a photo-mode DNG |
| 8 | **Film's rest, and LUTs** (*LUTs and negatives built 2026-12-15; black-and-white stocks built 2026-12-15; alternative processes built with black and white; halation and grain per dye layer built 2026-12-16; colour stocks wait on the ISO tables*) | Negatives (5a), stocks as files (5b, docs/STOCKS.md), alternative processes (5d); `.cube` files from Files | None | M | the server's film cases; a LUT renders as the server's look pass |
| 9 | **History's extras and the edit's rules** (*presets, copy and paste, the snapshots bar, virtual copies, the selection bar, the incomplete-edit panel, Info on the sliders built 2026-12-15; the readout is the web's desktop only*) | Presets, virtual copies, the snapshots bar; the incomplete-edit panel driven by `needs`; Info on every slider; the readout | Presets kept on the server too, when paired | M | an edit from the server with a field the phone lacks shows the panel and renders nothing |
| 10 | **Exports and batches** | Full-size exports are built; a batch of a few photos (*built 2026-12-15*: Select in Recent, Export to Photos, each through its edit with Export's last settings, `BatchExport.swift`) | Batches of many photos and whole folders, and library mode (the server's folders browsed from the phone, edits saved into each photo's history) as DEVICES.md steps 3 and 4 land | L | a batch comes back; a photo in the server's folder is edited from the phone into its own history |
| 11 | **Video's rest** | Trim by dragging, a clip's trim and speed, fades; steadying measured on the server used when the phone's would take too long | A timeline exported on the server; projects kept there so a cut started on the phone is finished in the browser (ONE-SERVER.md step 10); AV1 where the phone's AVFoundation has no encoder | L | the same project renders alike on the phone, the server and the browser. The server's half is deployed (tonality-editor `video-prores-raw` b829b0d, 2026-12-15): `/api/device/library/video/timelines` (list, create; `{id}` with ETag, PUT with If-Match and X-Tonality-Session, merged or forked as the photo edit's merge; `history`, `history/checkout`, `history/{node}/label`), and ProRes RAW clips developed once on the first proxy request (422 before) |
| 12 | **Merges both ways** (*HDR merge and focus stack of photos taken before built 2026-12-17, docs/MERGES.md; the camera's brackets and bursts, merged as they are taken, built 2026-12-17 and not yet run on a phone, docs/PHOTO-MODE.md*) | HDRI from `tonality-merge`'s math; the guided panorama, HDR merge and focus stack are built, and the camera takes brackets and bursts | Panoramas of many frames, where the phone's memory runs out: the phone's placing and seams sent, the merge done there | L | `pano-trees` merges alike on both, within the bounds |
| 13 | **Soft proofing**, if the owner wants it on a phone | ColorSync's proof | Or the server's table | S | the web's proof case |
| 14 | **Release** | ONE-APP.md step 12 | — | M | TestFlight from a release tag |

**The develop as a generated kernel** (docs/SHADER-COMPARISON.md; not a step of the strip, the owner's question of
which develop renders): steps 1 to 3 built 2026-12-23 (tonality-editor PR #62, branch `develop-kernel`). The
uniforms the phone packs for it (`Develop/DevelopPack.swift`) are held to the server's own `pack_with` byte for byte
(`PackReferenceTests`, dev/reference's `pack` case, twenty-two edits, the Channels step's `sites` among the fields); the harness that runs both kernels on a photo
(`Render/GeneratedDevelop.swift`, the Debug screen) waits for a Mac. The hand-written kernel renders until the
owner's A/B.

Library mode, step 10's server half, came forward on 2026-12-14 at the owner's ask ("edit on proxies for files that
are on the server; same for the web app"): the phone's half is built (the table above), the server's is asked.
The owner's "same for the web app" means the web's video editor on clip proxies (ONE-SERVER.md step 10; confirmed
2026-12-15), since the web already edits its photos on proxies; that is the server side's step.

Steps 3 to 5, 8 and 9 need nothing but the phone and the server's test cases. The server's parts of 6, 7, 10 and 11
wait on the server's own steps, named in each, and are built when the phone's part of that step is.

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

**Built, first part (2026-12-17)** (`Storage.swift`): Settings → Library chooses a folder of a drive in Files (a
bookmark, as the lab keeps its folder) or goes back to this iPhone; while the drive is there, new takes, videos, pictures,
shots and exports go to it, in the phone's own layout, so a file's key is the same on either; files are looked for on
the drive first, then the phone (the library's scan, the takes list, the develop queue, the send queues); the phone's
files stay where they are until moved; with the drive unplugged its clips are missing and new files go to the phone,
the settings saying so. **Moving the phone's files** (Settings → Library, "Move this iPhone's … to the drive", after a
confirmation): each file of Takes, Videos, Pictures, Shots and Exports is copied to the same path on the drive, its size
checked, then removed from the phone; a file already on the drive is left alone. The edits beside the files are
**set aside** (the owner, 2026-12-17): their server is older and has no USB-C, so the drive never goes onto it. The workflow is to shoot on the phone or the cameras, bring the footage to a laptop, push it
from there to the server, and edit afterwards on the phone or the laptop. So the server's proposal (a clip's edit as
`<film>.xmp` beside it, timelines picked up from `Timelines/*.json`, a writable drive root) is not needed. The phone
keeps writing its library to the drive as built (`Takes/run-…/take-NN/…`, `Videos/…`, `Pictures/…`, `Shots/…`,
`Exports/…`); the server's "Send footage" page (a folder dropped, planned, sent resumably; phone takes keep their folder
and sidecars) reads it from the laptop. A change to that layout is told to the server, so it still knows a take's
folder.

## Open questions for the owner

- ~~**Edits and timelines kept in step between the phone and the server**~~ Decided 2026-12-15 (docs/SYNC.md,
  "The owner's calls"): the server holds the master history, devices pull and push, offline edits merge three-way
  field by field, conflicts are shown per setting; timelines get the same history as photos.
- ~~**Photos on the server.**~~ Decided 2026-12-15: the person's Immich library when there is one, else a folder
  chosen at install, else limited server storage; capabilities report the space left, which the phone's upload
  screen is to show (SYNC.md step 3).
- **Library mode's rest** (above; approved 2026-12-15, the server building the routes as proposed): exports of a
  server photo from the server, a 1:1 loupe, History's labels, deletions and checkouts sent up, the server's clips
  on proxies; the merge rule's conflict screen is built on the phone (`ConflictSheet`) and waits for the server's
  merge to be deployed. ("Same for the web
  app" is the web's video editor on clip proxies, confirmed 2026-12-15: the server's step.)
- ~~**Order.**~~ Decided 2026-12-14: features first, one at a time; the server only inside a step that needs it
  (above).
- ~~**Soft proofing on a phone.**~~ Decided 2026-12-17: not on the phone.
- **The owner's other calls, 2026-12-17:** merges on both the phone and the server; a drive as the library before
  merges; SDR in an HDR timeline decided by an A/B before the drive; titles in one open font on every device (which
  font, against the licence rule, asked).
- ~~**Merges.**~~ Decided 2026-12-17: both.
- ~~**A drive as the library**~~ Decided 2026-12-17: wanted, before merges.
- ~~**BiRefNet HR on the phone**~~ Asked 2026-12-17, decided 2026-12-18: not on the phone. The owner: "I would change
  the ML-assisted mask to server assisted masks (only if a server is connected) the phone would always run its vision
  algorithm and the subject button would only show if a subject was found. Then the server hands over mattes to the
  phone." So: Vision's subject (and an iPhone photo's own sky, skin and hair) made without asking, Subject offered
  only where one was found; with a paired server, its masks for the phone's own photos (helper mode's claims, uploads
  and masks, tonality-editor DEVICES.md step 2; asked of the server, docs/PEER.md P-8). **Built 2026-12-19:** the
  masks are made when a photo opens (no button); "Server-assisted masks" shows where the paired server says
  `masks.assets`, and the press is the person's ask (as a send asked for in Takes is): the photo claimed by its SHA-1,
  sent only where the server hasn't it (Server's `DeviceAssets.swift`), the masks read, then `History.branch`. A
  version on the server's masks that can't have them (not paired, not reachable) shows the iPhone's own, says why,
  and offers to read them again. The server's subject takes the place of Vision's in that branch (my reading, told
  to the owner). **2026-12-19, the owner's ask:** a photo without its own depth takes the server's
  depth mask as its depth map (nearness at eight bits, `ModelMask.depth`): Lens blur, haze by distance, tap to focus
  and the editor's exports read it, in the branch on the server's masks; the Depth panel of a photo without depth
  offers Server-assisted masks. A Portrait's or the LiDAR's depth is always kept over the server's. Also built that day:
  **Refine edges** where the server can refine (`POST …/masks/refine`, the refined subject read under `?v=refined` as
  the web does); **Forget this photo on your server** (`DELETE`); a version on the server's masks reads them again
  without sending the photo, and where the server has forgotten it (a week after its last use) says so and sends it
  only on Try again; the **batch export** reads the server's masks and depth for such a version, never sending the
  photo, and says why where it can't.
  The owner, the same day, on how they arrive: the photo is known to the server by its SHA-1 and uploaded only where
  the server doesn't have it (the claim, as earlier builds did); "the server then provides a mask or depth map over the
  full picture that the phone then applies to a new history branch that starts at the original photo, then applies the
  masks, then everything else that has been applied after that when the mask was requested." So History gains a branch
  from the original: a step for the server's masks, then the steps of the version open when they were asked for, each
  made again after it; the branch it was asked from stays as it was, with the phone's own masks. A version therefore
  records whose masks it uses.
- **Still open from the video plans:** an SDR clip in an HLG render, and the HDR shoulder (VIDEO.md, "Open questions").

### Ingest: one spelling on both sides, and the differences that stay (2026-12-26)

The owner (2026-12-26): every formula of the pipeline in one canonical form, written identically on the phone and the
server, the server's WGSL and Rust being the form. The ingest's Swift (`RawDecode/IngestPasses.swift`) now spells
each step as its shader does — `mix` as `a + (b - a) * t`, `dot` where the shader has `dot`, a vector's largest
channel as `max(c.r, max(c.g, c.b))`, `all(rgb < white)` for the three comparisons, `sum / max(n, 1)` in
`hilite_fill`, `desat²` inside the reduce's loop — the same values on the kept vectors to the digit but one proxy's
last bit (PEER.md P-81 has the before-and-after). `Levels.swift`, `Mosaic.swift`, `Ingest.swift` and `Picture.swift` were read
against `levels.rs`, `raw/src/lib.rs` and `engine/src/ingest.rs` the same day and already matched, `reducedSize` in
double precision as the server's `downsample` is. `Picture.resampled`, the proxy's last bilinear pass, is the server's
`resample.wgsl` and `RgbaF32::resampled` since the server wrote that pass out in plain arithmetic (its S-71, PR #78,
`INGEST_GENERATION` 9): the floor and fraction in integers, `a + (b − a)·t` per axis in that order, in place of an
emulated sampler's 1/256 weights (P-84; the kept ingest vectors made again at d3afd67, the Bayer proxy the CPU's to
the bit). Three differences are kept, each on purpose:

- **Degenerate white points.** `CameraColor.neutral` and `asShot` return D65 where the server's `neutral_xy` and
  `as_shot_xy` have no guard and return NaN: a neutral with a zero, a NaN or an infinity, or a zero multiplier. Only a
  broken file reaches them; on any other input the two agree.
- **Swift has no `clamp`:** `clamp(x, 0, 1)` is `min(max(x, 0), 1)` throughout; the same value.
- **`doub`'s Bayer block** is four scalars where the shader has one `vec4f`; the operations and their order are the
  same (read side by side 2026-12-26), and a `k[c] = 1` store where the shader `select`s component `c` (a driver's
  bug the shader works around) is the same value.

The sRGB curve has the server's two spellings (`ColorScience/TransferFunction.swift`): `SRGB.encode`/`decode`,
unclamped and mirrored, is `dcp.rs`'s `srgb_encode`; `encodeClamped`/`decodeClamped` is `shaders/common/transfer.wgsl`'s
`srgb_encode1`/`srgb_decode1` (and `lut.rs`'s). Callers today all clamp before the plain pair or mirror `dcp.rs`
(`Develop/Channels.swift` → `channels.rs`/`channels.wgsl`, which clamp their own input; `Masks/SkyMatte.swift` → the
server's sky guide, clamped before; `Render/PresentKernel.swift` → `look.wgsl`'s `srgb_decode1` on a constant in 0…1),
so none changes value; a new caller whose twin is the WGSL takes the clamped pair.
