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
  does. It makes the camera's fifty-seven kernels (`MetalKernels`); docs/ONE-SERVER.md step 3 moved it into
  tonality-editor (`video-prores-raw`).
- **The web's develop.** tonality-editor's `shaders/client/develop.wgsl`: a full-screen fragment pass over twenty-one
  `develop/` files, its parameters one uniform block (`shaders/uniforms/develop_params.wgsl`, made from the
  `DevelopParams` struct in `crates/color/src/params.rs`, which also fills it from a recipe), with the tone and black
  and white tables, the whole-frame maps, the density map and the masks as textures.
- **The files.** Photo mode's main DNG: the sensor's whole mosaic. Core Image decodes it for the editor, so both
  sides start from the same texture.

## The steps

1. **Translate the web's develop.** Add `develop.wgsl` to the generator as a compute kernel (an entry that writes a
   storage texture, beside the fragment one, so both stay one source), translated by naga like the camera's. Check
   the translation runs in tests, as `nle-shaders` does for its own.
2. **Fill its parameters from Swift.** A Swift mirror of `develop_params.wgsl`, made by the generator as it makes the
   camera's uniforms, filled from `DevelopParameters`. Where `params.rs` computes something `DevelopParameters` does
   not, that goes into Develop (plain Swift, tested on Linux against the Rust values). The tables and maps the web
   passes as textures, Render already makes.
3. **The harness**, in the app (a Debug screen under Settings, nothing in release builds): a shot's DNG, a recipe, both
   kernels on the same texture, at the screen's proxy and at full size in tiles. It measures what the plan's table
   lists: GPU time per draw (median, 95th percentile, from Metal's counters), the first use (compile, cached), memory,
   a few thousand random recipes with no failure and the same output bit for bit run after run, and agreement in
   ΔE2000 (mean, 99th percentile) against each other. It writes the results to a file to share.
4. **Hot.** The same runs with the phone at "serious", on its charger, screen on: the owner's worst case.
5. **By eye.** An A/B of the two on photos the owner chooses. The owner decides: generated, hand-written, or a mix,
   step by step. Until then no photo pixel moves.

## Not yet

Steps 1 and 2 change tonality-editor or tonality-nle (the generator), and need the owner's go-ahead for where the
generator lives now (ONE-SERVER.md step 3). Step 3 can start with the camera's own generated kernels (`MetalKernels`,
the RAW ingest) against Core Image's `CIRAWFilter` on the same DNG, which needs nothing new from the web editor. That
compares a demosaic, not the develop, so it is a warm-up for the harness, not the answer.
