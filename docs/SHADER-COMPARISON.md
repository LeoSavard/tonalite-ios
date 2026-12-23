# Generated against hand-written: the plan

docs/ONE-APP.md, step 5b ("Generated against hand-written") asks whether the photo develop should move from its
hand-written Metal (`Render`'s `Develop.metal`) to kernels generated from Tonalité's WGSL. The owner, 2026-12-13: "Use
the photo app files to test the shader comparison since they will be high resolution, full sensor images", and the
separate test app is not needed for now. So the test runs in this app, on photo mode's DNGs (docs/PHOTO-MODE.md).

## What is there

- **The hand-written side.** `Render/Shaders/Develop.metal`, one compute pass, from `DevelopParameters` (Develop's
  translation of the editor's params).
- **The generator.** tonality-editor's `crates/capture-shaders` (`tonality-capture-msl`, once Tonalité NLE's `nle-msl`;
  `dev/sync-kernels` runs it) translates WGSL to MSL with naga 30.0.1, as wgpu
  does. It makes the camera's fifty-seven kernels and the ingest's three (`MetalKernels`; P-23); docs/ONE-SERVER.md step 3 moved it into
  tonality-editor (`video-prores-raw`).
- **The web's develop.** tonality-editor's `shaders/client/develop.wgsl`: a full-screen fragment pass over twenty-one
  `develop/` files, its parameters one uniform block (`shaders/uniforms/develop_params.wgsl`, made from the
  `DevelopParams` struct in `crates/color/src/params.rs`, which also fills it from a recipe), with the tone and black
  and white tables, the whole-frame maps, the density map and the masks as textures.
- **The files.** Photo mode's main DNG: the sensor's whole mosaic. Core Image decodes it for the editor, so both
  sides start from the same texture.

## The steps

1. **Translate the web's develop** (*built 2026-12-23, tonality-editor PR #62, its S-44*). `shaders/client/develop.wgsl`
   has a compute entry, `cs`, beside the web's fragment entry: one `develop(pixel)` for both, so the web renders as
   before (its test holds the kernel's picture to the fragment pass's, bit for bit, over five recipes). `tonality-
   capture-msl` translates it as `develop.metal` beside the camera's kernels and describes it in `kernels.json` as
   `kernels.develop`: twenty bindings in three groups, each with the Metal slot the phone binds it at (two uniform
   buffers, seventeen textures, a sampler, the output a storage texture). `dev/sync-kernels` brings it over
   (`dev/kernels-source` says which commit); the camera's fifty-seven kernels are unchanged by it. Synced again at
   a580229 on 2026-12-25 (S-68): `DevelopParams` is 688 bytes with the Channels step's `sites`, and the ingest's
   three kernels (`ingest_downsample`, `ingest_resample`, `xtrans_bin`, P-23's ask) are in the table, read and
   compiled with the others, not yet run by `MosaicIngest`. The Swift model of
   the table reads the new fields (`group`, `dimension`, `format`, a field that is a `struct` with a `count`), and a
   binding of a kind the runner does not know is read, not a crash (`MetalKernelsTests`, on Linux too).
2. **Fill its parameters from Swift** (*built 2026-12-23, branch `develop-kernel`*). The generator writes
   `DevelopUniforms.swift` from the WGSL's structs (`DevelopParams`, `MaskParams`, `MaskLayer`: a property a field,
   `encode(into:)` at naga's offsets, `bytes`); `dev/sync-kernels` moves it into its own plain-Swift target,
   `DevelopUniforms`. `Develop/DevelopPack.swift` fills them from `DevelopParameters` and the recipe as the server's
   `params::pack_with` does, field by field (`fill(_:recipe:display:camera:models:)`): on the camera's side (a photo
   from the server, the reference test) the multipliers, matrix and exposure the server packs; on the phone's
   working image (white-balanced Rec. 2020, the baseline applied) `wbMul` 1, `camToWork` the white balance and
   primaries, `exposure` the person's. **Held to the server's own bytes**: dev/reference's `pack` case runs
   `pack_with` at the pinned commit on twenty-two edits (tone and light, colour, the mixer both ways, film, a colour
   stock, black and white with a type and with a stock, the processes, a negative and presence, Clarity before 14,
   eight mask layers of every kind, a developed file, the file's camera profile, the channels' tool on the
   photosites alone and under Primaries, on the picture with a background, and asked of a developed file) and
   `PackReferenceTests` compares the phone's 688 + 1,696 bytes with the server's, the same bits in every field but `sites` (a lane an ulp off now and then: `cam_to_work`'s f64 turned over itself,
   its last digits the camera port's own) and `cam_to_work` with `sites` under Primaries, where the phone's
   `Primaries.matrix` and the server's `primaries_matrix` round a few ulps of a Float apart (up to 5 seen on an entry
   near 1, within eight ulps of 1 in absolute terms: the Primaries port's agreement, not the pack's). Left at the server's default on the phone, and listed:
   `MaskParams.frame` (the whole image; a loupe's tile is not compared yet), a layer's Temperature and Tint gains
   without the camera's side (1), the HDR headroom lane (every photo is SDR). Two lanes the recipe cannot tell apart
   from the server's edit, inert for pixels: `pipeline.y` (the mixer on the scene) is packed on only where the mixer
   moves, where the server packs its `scene` flag as stored; `local.z` at process version 13 with Texture moved and
   Clarity at 0 is 2 (the phone keeps the new Clarity where Clarity is 0), the server's 1.
3. **The harness** (*built 2026-12-23, unverified: written without a Mac*). `Render/GeneratedDevelop.swift` runs the
   generated kernel through `MetalKernels`' runner on the phone's own textures: the tone LUT as a 1D texture, black
   and white's table and a colour stock's two as 3D tables, the local-contrast map, the haze map, the airlight and
   Clarity's wide band packed into the four-layer array the kernel reads (`Shaders/GeneratedDevelopMaps.metal`, no
   develop maths in it), the density map as it is, the mask layers as 2D views of the phone's array with their
   curves as the server's rows, a linear sampler, the uniforms from `DevelopPack`, 16 × 16 threadgroups.
   `PhotoRenderer.compareGeneratedDevelop(runs:)` runs it and the hand-written kernel on the same source (the photo
   as the develop reads it, at headroom 1, the LUT pass left out of both), twenty times each, and measures mean and
   99th-percentile ΔE2000 between the two pictures over up to a million pixels (the package's `DeltaE.ciede2000`)
   and the median and 95th-percentile GPU time of each from the command buffers, with the kernel's build time and
   whether its binary came from the archive. The Debug screen (Settings → Debug → Generated develop, Debug builds
   alone, `GeneratedDevelopDebugView.swift`) opens a photo from Recent as the editor does and writes the report as
   JSON into the app's Documents folder. Still to do of the plan's table: full size in tiles, memory, the thousands of
   random recipes with the same output run after run, and the server's wgpu output as a third picture.
4. **Hot.** The same runs with the phone at "serious", on its charger, screen on: the owner's worst case.
5. **By eye.** An A/B of the two on photos the owner chooses. The owner decides: generated, hand-written, or a mix,
   step by step. Until then no photo pixel moves.

## Where it stands

Steps 1 to 3 are built (tonality-editor PR #62 and the phone's `develop-kernel` branch, PR #22; synced again at its
a580229 on 2026-12-25, S-68: `sites` filled, sixty-one kernels in the table). What the owner runs on a Mac,
which no Linux session can: `dev/test` (the Render and App targets compile there alone), then the Debug screen on a
real DNG from Recent, and the JSON it writes is the first row of the plan's table. Steps 4 and 5 are the owner's.
The hand-written kernel renders everything the editor shows until step 5 is decided.
