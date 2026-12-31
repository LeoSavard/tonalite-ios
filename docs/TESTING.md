# Testing

*Tonalité for iPhone. Asked for by the owner, 2026-12-17: "Build a crawler, a stress test and a regression test for
the app. The goal is to break it before a user does and fix the bugs they uncover."*

Before a release tag `vX.Y.Z` is pushed, and only then (the owner, 2026-12-19: "Run the regression test and
usability tests on release tags only, they take too much time for incremental updates"). An everyday change runs
the tests of what it touched: `dev/test --changed` for the engine (the test targets its diff reaches, worked out from
the package graph; below), and `dev/crawl --changed` for the screens (the tests of the files it touched; below). What an everyday
change breaks elsewhere is found at the release, and fixed before its tag.

```sh
dev/regress            # everything below for the engine; PASSED or FAILED with each failing test's name
dev/regress --linux    # and the engine's tests as the Beelink runs them (Docker or Podman, the official Swift image)
```

It exits with 1 on any failure and keeps each step's whole log in `~/.cache/tonalite-regress/<time>/`
(`TONALITE_REGRESS_OUT`). There is no list of failures known in advance: a test that fails is fixed, or the tag
waits. A bug found is cut down to the fewest steps that show it, written as a test that fails, fixed in the engine,
and the test kept.

## An everyday change

`dev/test --changed [BASE]` runs the engine's tests a change can reach, and nothing else (the owner, 2026-12-22:
"streamline the test suite, CI runner, crawler, regression testing, so that it takes less time for updates to be
released/deployed"). BASE is `origin/main` unless given (`dev/test --changed origin/web-ui-port` on a branch stacked
on it); the change is `git diff BASE...HEAD`, what is not committed yet, and new files. `--list` prints the plan (each
path, its target, the targets depending on it, the test targets) and stops; other arguments go to the test command
as ever. The rules, kept in `dev/test`:

- `Packages/TonaliteKit/Sources/<Target>/…` is its target. Every target depending on it, through any number of
  others (`swift package describe`), is reached, and every test target depending on a reached target runs: a change
  in ColorScience runs all but StillTests and StitchTests, one in Cut runs CutTests, FuzzTests, HistoryTests,
  RenderTests and ServerTests. `Tests/<TestTarget>/…` runs that test target.
- `Package.swift`, `dev/test` itself, or a path of the package no target owns: everything.
- What a test reads outside the package: `contract/`, NOTICE, LICENSE, the app's `credits.json` and project file
  (ContractTests, CreditsTests) run ServerTests; `TestSets/` runs RenderTests.
- `App/`: the style guide is held over the app's sources (`StyleTests`, in ServerTests); the screens' own tests are
  `dev/crawl --changed`'s, which the plan says.
- `docs/`, `*.md`, the other `dev/` scripts, `.github/`: no test reads them, "nothing to run".
- A `.metal` file is its target's like any file, but Linux compiles the Metal modules to nothing: on a Mac with
  Xcode its targets' tests run; elsewhere the plan is printed and nothing runs for it.

`dev/crawl --changed [BASE]` does the same for the screens (the owner, 2026-12-30: "is it possible to segment those tests so
they only run on the modules affected by a change or a series of changes?"). `dev/crawl-map` names, for each file of the app
and each target of the package, the tests that go through what it draws or does; a file no line names is an error, here and
in `StyleTests`, so that none is changed with nothing run for it. `--list` says which would run and about how long, beside the whole's
three hours: a change to one panel is a minute or two, one to the photo camera a quarter of an hour, one to what every page
stands on (`Style.swift`, `ContentView.swift`) half an hour. BASE takes a series of changes as one: the last release's tag, or the branch
this one stands on. The map is what somebody judged: a break in a screen the change was not thought to reach is found at the
release, where everything runs.

A change inside a target runs that target's tests whole, not one file's: one test by hand is still
`-only-testing:<bundle>/<test>`. The Beelink and the release tag run everything (docs/CI.md).

## The engine

What `dev/regress` runs, in order:

| Step | What | Where it is |
|---|---|---|
| The engine's tests | `dev/test`: every module's tests. On a Mac with Xcode, all of them; on Linux, the plain-Swift modules (docs/CI.md). | `Packages/TonaliteKit/Tests` |
| The fuzz's soak | The timeline's fuzz for longer: 12 seeds from 20261218, 400 changes each, once from an empty timeline and once from a crowded one (`TONALITE_REGRESS_SOAK="<first seed> <changes> <seeds>"`). | `Tests/FuzzTests` |
| The memory check | On a Mac with Xcode, alone in its process. | `Tests/RenderTests/CompositionStressTests.swift`, `CompositionMemory` |

### The kernels' table, and the develop's entry

`swift test --filter KernelTableTests` (`Tests/MetalKernelsTests`, plain Swift: Linux too): the shipped
`kernels.json` reads, with the camera's fifty-seven kernels, the ingest's three (P-23: in the table, not yet run) and
the develop (S-44, S-68), sixty-one; every binding is of a kind the
runner knows, and one it does not is read without a crash (the kernel that has it is refused alone, by `build`); the
develop's entry is the fragment pass's bindings in three groups at the slots the phone binds; the generated
`DevelopUniforms.swift` structs are the table's uniforms, their sizes and every field at naga's offset, and encode a
field at the offset the table says.

### The camera's kernels: a failure and the archive

`dev/test -only-testing:RawIngestTests/KernelsTests` (Mac, the GPU; docs/DESIGN.md, "The camera's kernels"): a kernel
whose source does not compile, and one without the function its table names, are thrown by `prepare` as a
`KernelFailure`, `dispatch` into a real encoder encodes nothing and `check` throws, not a crash; a kernel's binary is
kept in its archive and the next runner reads it back (`archived`); an archive file overwritten with other bytes, cut
short, or gone with its folder is compiled again and rewritten; a changed source replaces its binary; another key's
folder is removed. `TONALITE_KERNEL_TIMES=1` adds the build times of every shipped kernel: with nothing cached, with
the system's Metal cache warm, compiled into an archive, and read from it.

### Against the server's own code

Where the server's implementation of a step is validated, the phone's is held to it by number (the owner,
2026-12-19: "you can build against it as a reference and validate using delta E as a measure of correctness"). The
server's own Rust runs on fixed inputs and writes what it gives as vectors; a Swift test runs the phone's code on the
same inputs and measures the difference in ΔE2000, sample by sample.

| Part | Where |
|---|---|
| The harness: a small Rust program linked to tonality-editor's crates, one module a case | `dev/reference/` (`src/main.rs`, `src/common.rs`, `src/camera_profile.rs`, `src/dng.rs`, `src/slide.rs`, `src/local_contrast.rs`, `src/develop.rs`, `src/pack.rs`; the `gpu` feature links `tonality-engine` and its `wgpu`) |
| The server's commit the vectors are made from | `dev/reference/server-commit` |
| The script: checks that commit out under `~/.cache/tonality-ref` (never another checkout), builds the harness, writes the vectors | `dev/reference-vectors` |
| The vectors kept in the repository: made of formulas alone, nothing of anyone's | `Packages/TonaliteKit/Tests/DevelopTests/Fixtures/reference/<case>-<name>.json` |
| What the Swift tests share: finding a case's files, reading one, ΔE2000 over a set of colours (max, mean, 99th percentile, the worst sample) | `Tests/DevelopTests/ReferenceVectors.swift` |
| A case's test | `Tests/DevelopTests/CameraProfileTests.swift` (`CameraProfileReferenceTests`), `Tests/DevelopTests/SlideTests.swift` (`SlideReferenceTests`), `Tests/DevelopTests/ClarityTests.swift` (`LocalContrastReferenceTests`), `Tests/DevelopTests/DevelopReferenceTests.swift` (`DevelopReferenceTests`), `Tests/DevelopTests/PackReferenceTests.swift` (`PackReferenceTests`) |
| The constants both pipelines share, held by path to the server's `contract/server/pipeline.json` (copied by `dev/peer --contract`), and the phone's `contract/phone/pipeline.json` written for the server's test (`TONALITE_CONTRACT_WRITE=1`); docs/PARITY.md, "Constants held to the server" | `Tests/ServerTests/PipelineContractTests.swift` (`swift test --filter PipelineContract`; plain Swift, runs on Linux) |
| The develop kernel's uniforms (docs/SHADER-COMPARISON.md step 2): the server's `pack_with` on twenty-two edits, its `DevelopParams` (688 bytes, the Channels step's `sites` among them) and `MaskParams` bytes in hex, each edit as the server writes it, and whether it packed the channels' pass over the picture; the phone's `DevelopPack` held to them byte for byte, every field the same bits but the photosites' rows (a lane an ulp off now and then: the camera matrix's f64 turned over itself, its last digits the camera port's own) and the camera matrix and those rows under Primaries (within eight ulps of a Float at 1 in absolute terms, the Primaries port's own agreement) | `dev/reference/src/pack.rs`, `Fixtures/reference/pack-edits.json`, `PackReferenceTests` |

```sh
dev/reference-vectors                      # writes the kept vectors again; `git diff` then shows what changed
dev/test -only-testing:DevelopTests/CameraProfileReferenceTests
```

Needs Rust (`cargo`) and the network once, for the server's commit and the harness's crates; the tests need neither,
on a Mac or on Linux: they read the JSON. Every vectors file says its case, its name and the server's commit. To move
to a newer server, put its commit in `dev/reference/server-commit` and run the script: the difference in the vectors
is what the server changed, and the tests say whether the phone still agrees.

**Vectors that can't be kept here.** A camera maker's or Adobe's profile is theirs: it is read at test time and its
vectors go outside the repository, into `TONALITE_REFERENCE_DIR` (default `~/.cache/tonalite-ios-reference`). The
tests read that directory too when the variable names it (`dev/test` passes it on):

```sh
dev/reference-vectors camera-profile --file <a DNG with its profile, or a .dcp> --name <name> --grid dense
TONALITE_REFERENCE_DIR=~/.cache/tonalite-ios-reference dev/test -only-testing:DevelopTests/CameraProfileReferenceTests
```

**The camera profile** (`camera-profile`; docs/DESIGN.md, "The camera profile"). Inputs: camera RGB over the cube,
ProPhoto colours round the hue wheel at several saturations and values, colours past ProPhoto's edge, neutrals; under seven edits (as shot, at each
calibration's temperature, between them with a tint, past the warmer one, and as shot at +1.5 and −2 EV, which move
where the LookTable is read). The harness packs each edit as the server does (`pack`), runs the pass (`dcp::apply`
inside what `client/profile.wgsl` does around it, on the CPU, as the server's own test of that shader does) and the
develop's first steps, and writes the scene colour in linear Rec. 2020. The Swift test takes the same camera RGB
through `CameraColor.proxyMatrix` (the phone's working image), `CameraProfileSource.rendering` and
`CameraProfilePass`, and compares; then again after the whole develop. The limit is 0.005 ΔE2000 for every sample (the
aim was 0.5): both sides compute the same formulas, the server in single precision. It also checks that without the
pass the phone is more than 2 ΔE from the vectors, so the vectors do exercise the tables.

| Vectors | Samples × edits | Scene ΔE2000, max / mean | Developed, max |
|---|---|---|---|
| `synthetic` (kept): a camera and a profile of formulas, two forward matrices, two HueSatMaps 12 × 6 × 1, a LookTable 6 × 4 × 3 | 346 × 7 | 0.00002 / 0.000002 | 0.00001 |
| The owner's Nikon D5 DNG, Adobe Standard (not kept): HueSatMaps 90 × 30 × 1 at 2856 and 6504 K, LookTable 36 × 8 × 16 | 2,562 × 7 | 0.00003 / 0.000003 | 0.00002 |
| Adobe's Nikon D5 Camera Standard `.dcp` (not kept): no HueSatMap, a LookTable 90 × 16 × 16 spaced as sRGB encodes | 2,562 × 7 | 0.00007 / 0.000004 | 0.00003 |

No sample sits on ProPhoto's own edge (a channel at exactly zero). The pass leaves a colour with a negative channel
untouched, so on the edge rounding decides whether the tables apply: with samples at saturation 1 the `.dcp`'s
vectors differed from the phone by up to 48 ΔE on 92 samples, every one of them within 10⁻⁶ of the edge and the two
sides a rounding apart on which side. The grid now stops at saturation 0.98 and has samples well past the edge
instead; the step at the edge is the server's rendering, and the phone's with it (docs/PEER.md, P-20).

The Metal kernel is held to the Swift reference in turn, by evidence (docs/CI.md): `develop.raw-camera-profile`,
`…-value-map`, `…-negative` and `develop.camera-profile-texture-clarity-64x64`, max ΔE2000 0.006 on the Mac that made
them.

**The colour film stocks** (`slide`; docs/DESIGN.md, "Colour film stocks"). The phone renders a stock from what
the server sends: its model (`SlideModel`) and its profile (`SlideProfile`, the response table). The harness makes both
with the server's own code (`Slide::model`, `Slide::profile_sized`), the layers' exposures for each edit's light with
`SlideModel::exposure_lut` under `spectral::light`, as `pack_with` does, and runs the per-pixel step,
`slide_colour` in `shaders/develop/slide.wgsl`, written out on the CPU in double precision (no Rust function computes
it). Each vectors file holds the model, the profile as its route's bytes (base64), the scene colours and, for each of
six edits (daylight at −2, 0 and +2 EV, tungsten, the white balance's light at 3200 K and at 7500 K + 1 EV), the slide
in linear Rec. 2020. The Swift test builds its own exposure table from the model, reads the profile from the bytes and
renders every sample (`Slide.colour`), then again through the whole develop with every tone at its default. Limit
0.005 ΔE2000 for every sample; it also checks that tungsten moves the slide by more than 2 ΔE on average.

Since the harness's CPU copy of the shader is the harness's own, the script also builds it with its `gpu` feature
(`tonality-engine`, wgpu: Metal on the Mac) and renders each edit through the server's real develop pass (`--gpu`):
the edit packed by `pack_with` with the model provided, one pixel a sample whose camera RGB puts the sample's light at
the stage, every tone at its default, Rec. 2020 out, so what comes out is the slide. Each edit then also holds `gpu`
(that output) and `gpuScene` (the light the stage saw, from the half-precision texture), and the Swift test holds the
phone to the shader itself, limit 0.1: the pass writes RGBA16F, whose rounding alone is worth up to about 0.065 on the
brighter greys. `TONALITE_REFERENCE_GPU=0` builds without it (no GPU; the vectors then lack `gpu`, and that test skips
them).

A profile is measured through two licensed standards (ISO 5-3's Status A, ISO 7589's sensitometric daylight) that
neither repository carries. The kept vectors use the server's stand-ins for them (`slide::stand_in_standards`: narrow
bands and D55, no standard) on stocks of formulas: the server's `synthetic-colour-stock.json` and two made in
`slide.rs` (`slow`: ISO 50, contrasty; `fast`: ISO 400, soft), so the step is tested on any model and profile. A real
stock's model and profile, from a server that has the standards, are vectors that can't be kept here:

```sh
curl -H "Authorization: Bearer $TOKEN" $SERVER/api/device/library/stocks/<id> > stock.json         # read-only
curl -H "Authorization: Bearer $TOKEN" $SERVER/api/device/library/stocks/<id>/profile > profile.bin
dev/reference-vectors slide --model stock.json --profile profile.bin --name <id>
dev/reference-vectors slide --stock synthetic --side 65 --name synthetic-full    # the server's full table size
TONALITE_REFERENCE_DIR=~/.cache/tonalite-ios-reference dev/test -only-testing:DevelopTests/SlideReferenceTests
```

| Vectors | Samples × edits | ΔE2000 max / mean, the CPU's copy | The server's GPU pass |
|---|---|---|---|
| `slide-synthetic` (kept): the server's synthetic stock, a profile 17³ | 284 × 6 | 0.000011 / 0.000001 | 0.061 / 0.008 |
| `slide-slow` (kept): ISO 50, contrasty, a profile 9³ | 284 × 6 | 0.000023 / 0.000002 | 0.062 / 0.008 |
| `slide-fast` (kept): ISO 400, soft, a profile 12³ | 284 × 6 | 0.000015 / 0.000001 | 0.064 / 0.009 |
| `synthetic-full` (not kept, 8 MB): the server's synthetic stock, a profile 65³ as the server makes it | 284 × 6 | 0.000011 / 0.000001 | 0.064 / 0.009 |

No real stock has been tested: the owner's server listed none in colour on 2026-12-19. The step has no edge to avoid
(every branch meets the next continuously), so the grid covers black, a grey ramp from −12 to +6 stops, a hue wheel
at four saturations and four levels, and colours with negative channels. The Metal kernel is held to the Swift in turn
by evidence: `develop.raw-slide`, `develop.raw-hdr-slide-tungsten`, `develop.raw-slide-white-balance`, max ΔE2000
0.005 on the Mac that made them.

**Texture and Clarity** (`local-contrast`; docs/DESIGN.md, "Clarity, from process version 14"). The per-pixel change
is the server's shader `local_contrast`, which its `tonality_color::params::local_contrast_stops` mirrors on the CPU;
the harness calls that and `Presence::uniform` over a grid: four sets of the map's coefficients (the texture band's,
the edge-preserving band's, the wide band's) × three black-and-white ranges (a RAW's at the cameras' points, one
moved, a developed file's) × the source's log luminance from −11 to +2 stops × the exposed pixel 1.5 stops under,
0.585 over and 2 over, under ten settings on both sides of process version 14 (Clarity ±, Texture with it, at 13 and
14). With `--gpu` it also makes the map of a 120 × 72 frame of formulas with the server's own passes (`map_source`,
`local_map`; windows of 1, 3 and 4 texels) and reads its two layers back. The Swift test (`LocalContrastReferenceTests`)
checks each setting's uniform exactly and each change to within 10⁻⁹ stop, and builds `LocalMap` from the frame as the
half-precision texture held it, each band's base within 2 × 10⁻⁴ stop of the server's, and the change each map makes
under Clarity +60, +100 and Texture 60 with Clarity −40 within the same. `ClarityTests` also reproduces the server's
own test vector (its S-28) within 2 × 10⁻⁶. The Metal kernel is held to the Swift by evidence:
`develop.texture-clarity-14-64x64`, `-2048x2`, `develop.clarity-14-lowered-64x64` (and the old Clarity's,
`develop.texture-clarity-*`, unchanged at process 2).

| Vectors (server 69fab25) | Values | Worst difference |
|---|---|---|
| `local-contrast-grid` (kept): per pixel | 504 samples × 10 settings | 0.0 stop |
| the same file's map, the server's GPU (Metal) against `LocalMap` | 120 × 72 texels, three bands | base 2.2 × 10⁻⁵ stop; change 4.2 × 10⁻⁵ stop |

**The whole develop** (`develop`; docs/DESIGN.md, "Checked against the server's shaders"). The owner, 2026-12-22: the
two pipelines are to agree "in terms of delta E" on every step, "a user must have the exact same result on both
platforms". The harness runs the server's develop pass itself (`tonality_engine::DevelopPass`, `client/develop.wgsl`
and every shader it requires) on the GPU over 528 linear Rec. 2020 colours (black; a grey ramp over 15 stops in half
stops; 18 hues at three strengths over 9 stops; four beyond Display P3; six with a negative channel), the camera's
matrix Rec. 2020's and its white D65, under 76 edits in eight groups, one file each: `tone` (exposure, Blacks and
Whites, the curve, the pad, Out-of-gamut colour), `light` (white balance and tint, Highlights, Shadows, Contrast,
Texture, Clarity at process 13 and 14, Dehaze), `colour` (the mixer on the scene and in OKLab, Vibrance, Saturation,
the primaries, colour grading, two brush layers with the light and a curve and a mixer band, a layer's own white),
`film` (a negative, colour film with its interlayer and halation, grain and grain per dye layer), `mono` (the
sensitivities, filters and lights, four developers, the processes, a stock from its file), `developed` (a developed
file under the same controls) and `balance` (the global white balance alone, below). Each edit is the server's `EditParams` at process version 14, packed by its own
`pack_with`; the phone's test (`DevelopReferenceTests`) reads it through the phone's translation (`ServerEdit`), so the
translation is held too. What the pass reads of the whole frame is given to both sides in place of maps made from a
picture: Texture and Clarity's models (the identity first), Dehaze's transmission and airlight, the density map, each
layer's weights, cycling by sample; grain is drawn at the sample's column of a 4000-pixel frame, under which the pass
is given no maps (it would read them at a quarter scale). The output is Display P3, display-linear, clamped, in half
precision, as the pass writes it; the server's one CPU mirror of a stage, `params::light_stops`, is written beside
the GPU's result where the light controls move. Limits: 0.1 ΔE2000 for every sample and 0.02 for an edit's mean, the
rounding of half precision on a light grey being up to 0.09; a sample over it is explained in the test, never hidden.

The seventh group, `channels` (2026-12-24), is the channels' tool on the photosites and on the finished picture, over a
colour and over nothing, its opacity compared too. Its limits are 0.15 and 0.025: the server makes that picture in a pass
of its own, so it is rounded to half precision twice. The other files were kept as they
were when it was added (`server-commit` moved to the commit that has the tool) until 2026-12-25, when every file but the
ingest's was made again at server main 1b95e60, on this machine. Made again, they change for two reasons, neither of
them the tool (made at 5598057 and at the tool's commit, all fourteen are the same to the digit):

- `ingest-*`, `slide-*` and `local-contrast-grid`: the GPU they are made on. On an NVIDIA card under Vulkan they come out
  the same at 69fab25 and at 5598057, and differ from the kept ones by rounding (the ingest's by one half-float step at
  most; proxies 0.02 ΔE2000 on average). That is enough to fail `IngestReferenceTests`, whose limit on a proxy's mean is
  0.001, so make those three where the kept ones were made (a Mac, by the server session's account, 2026-12-25). The
  ingest vectors were kept at that earlier rendering (69fab25) until the owner chose the machine that writes them
  (2026-12-25), then made again on the Mac (9324c1e). Where the 0.02 came from is settled (2026-12-26). It was first
  put down to the store of a half float (the Mac's AMD cuts toward zero, `Half.Storage`), but the server measured its
  own NVIDIA under Vulkan and its software renderer cutting toward zero too (its PEER.md, S-38, 2026-12-22), so the
  store is the same on both; the cause was the proxy's bilinear resample (`ingest/resample.wgsl`), which read its four
  texels through a hardware sampler, whose weights are fixed point in steps of the vendor's choosing (1/256 on the Mac,
  what `LinearPicture.resampled` emulated): the server measured its NVIDIA and lavapipe disagreeing on 38 % of a
  proxy's values (mean ΔE2000 0.012 to 0.018) while their full-size pictures agreed, and wrote the pass out in plain
  arithmetic, the same on every GPU and on a CPU (its PEER.md, S-71; branch `resample-explicit`, its pull request #78,
  `INGEST_GENERATION` 9). `LinearPicture.resampled` is that expression (P-84), and the three ingest vectors are made
  again at server d3afd67 on this machine's NVIDIA: against them the Bayer proxy is the CPU's to the bit and the
  shifted one a half step off in two values of 4,320, the drift gone; what a GPU still decides is the demosaic's
  last-bit ties (the Mac's and the NVIDIA's full-size pictures 23, 17 and 7 halves apart, one step each). Since
  2026-12-26 a vector made by the harness records what it was made on: `adapter` (`wgpu::AdapterInfo`: name, vendor,
  device, backend, driver), `halfProbe` and `halfRounding` (below, "The decode").
- `develop-*`: the server's default for Out-of-gamut colour, 100 at 69fab25 and 0 since 2dde5b9 (the owner's "Clip by
  default"). An edit here that doesn't name it renders its colours beyond the display differently; the phone follows, and
  its test passes on either set.

| Vectors (server 1b95e60, NVIDIA RTX 4000 Ada, Vulkan) | Values | Max / mean ΔE2000 | Worst sample |
|---|---|---|---|
| `develop-tone` (kept) | 528 × 10 | 0.068 / 0.0064 | the ramp's grey at 0.25, the same under the default, Blacks and Whites and the pad: half precision's step |
| `develop-light` (kept) | 528 × 14 | 0.068 / 0.0064 | the same grey under Highlights and Shadows |
| `develop-colour` (kept) | 528 × 11 | 0.184 / 0.0083 | a dark blue under a layer's own white (`masks-white`, explained below); 0.068 / 0.0066 without it |
| `develop-film` (kept) | 528 × 6 | 0.068 / 0.0070 | the same grey under colour film |
| `develop-mono` (kept) | 528 × 11 | 0.068 / 0.0057 | the same grey under the panchromatic and the orthochromatic films |
| `develop-developed` (kept) | 528 × 10 | 0.086 / 0.0070 | the ramp's grey at 0.5, at the default |
| `develop-channels` (kept; limits 0.15 / 0.025) | 528 × 8 | 0.130 / 0.0132 | the same grey at 0.5, a developed file's photosites |
| `develop-balance` (kept) | 528 × 6 | 0.048 / 0.0073 | a dark orange under 7446 K and tint −12 (both controls moved) |
| `cpu.lightStops`, the server's CPU against `Tone.lightStops` | 3156 values | 2.6 × 10⁻⁷ stop | |

The first run (2026-12-22) found two disagreements, both fixed on the phone: a developed file with a `negative` in its
edit was inverted (the server's `pack_with` zeroes it: "a developed file is a picture already, never a negative to
invert"; max 121, mean 74 over the edit), and a mask layer's mixer bands in an edit without `mixer.scene` went on the
scene's light, where the server reads them in OKLab after the tones, as it does the global ones (max 39, mean 0.28;
the translation now reads a layer's bands as the web renders them). One stays, explained in the test and the owner's
to decide: a layer's own white balance is the server's multipliers in camera RGB (`mask_gains`) and the phone's a
diagonal in Bradford's cone space over the global one, the same on neutrals and apart on saturated colours (max
0.184, mean 0.025, 15 samples of 528 over 0.1, under the owner's 0.5 mean); the test holds that edit to 0.3 / 0.05.
The Metal kernel is held to the Swift in turn by the evidence cases (docs/CI.md).

The eighth group, `balance` (2026-12-26), is the global white balance alone, on a camera of a real one's shape: the
camera-profile case's synthetic camera without its profile (two calibrations, 2856 K and 6504 K; as-shot multipliers
1.9, 1, 1.6; a baseline exposure of 0.4), which the server resolves at 5946 K, tint 7.9. The other groups' camera is
Rec. 2020 itself, under which the phone's two ways of changing the white are one matrix, so they measured nothing of
the difference. The samples are that camera's RGB; the phone's test makes its working image of them as its decoder does
(`CameraColor.proxyMatrix`, the as-shot white's multipliers and matrix and the baseline), then develops it under the
as-shot and five white-balance edits: the temperature 1500 K either way, the tint 20 either way, both at once. The
Bradford re-adaptation of the working image (`ChromaticAdaptation.rebalance`, the only way until then) measured against
the server's own resolution at the chosen white: the as-shot 0.039 / 0.0074 (the proxy path itself), −1500 K 5.71 / 2.31
(p99 4.78; 514 of 528 over 0.1), +1500 K 2.11 / 0.73, tint +20 0.081 / 0.043, tint −20 0.104 / 0.056, both 2.43 / 0.74.
The server's model on the phone (`CameraColor.rebalance`, the owner's choice of 2026-12-26; docs/PARITY.md,
"Numerics"): 0.035 / 0.0074, 0.031 / 0.0071, 0.044 / 0.0074, 0.036 / 0.0073, 0.048 / 0.0075, the as-shot unchanged;
the seven other files' edits came out the same to the digit (their camera is the working space), and the seven files
themselves byte for byte the same when made again for this group. The fallback stays for a RAW Core Image decodes and
a developed file (`DecodedImage.balance` is nil there); a mask layer's own white is as it was (above).

**Adding a case**:

1. `dev/reference/src/<case>.rs` with `pub fn run(args: &[String]) -> Result<(String, serde_json::Value), String>`:
   the vectors' name and body. Call the server's functions; emulate nothing that can be called. `common.rs` has the
   arguments' reading, the short writing of numbers and HSV to RGB. Add the server's crate to `Cargo.toml` if it
   isn't `tonality-color` (one that builds LibRaw needs `jpeglib.h`; `src/dng.rs` reads a DNG's tags itself for that
   reason).
2. A line in `main.rs`'s `match`, and in `dev/reference-vectors` where the kept vectors are written.
3. A Swift test that reads the files with `ReferenceVectors.files(case:)`, decodes its own shape, and checks
   `ReferenceVectors.Difference` against a limit; say in the test why the limit is what it is, and explain any sample
   above it rather than raising it.
4. Keep the vectors small (hundreds of samples, numbers written short) and made of formulas; anything from a file
   that isn't ours goes to `TONALITE_REFERENCE_DIR`.

### A ProRAW, phone against server

`RenderTests/ProRAWParityTests` (opt-in: `TONALITE_PRORAW_CASES=<folder>`, passed on by `dev/test`): a folder per
photo, each with what the owner's server answered for it by read-only `GET`s, never committed: `original.dng`
(`…/assets/{key}/original`), `proxy.bin` and `proxy.bin.headers` (`…/proxy?long_edge=2048`, with its `X-Width` and
`X-Height`), `meta.json` and `edit.json`. Kept on the Mac in `~/.cache/tonalite-ios-raw-cases` (the test runner reads
no temporary folder of another process).

- `measure`: the file decoded by the phone (Core Image, as a local file is) at the proxy's size against the proxy
  through `ImageDecoder.decode(proxyPixels:)`, tone map off and on: the exposure offset in stops (the median of the
  luminances' log ratio over 4 × 4 blocks, and the same over blocks above 1), and ΔE2000 of the two developed alike
  (sRGB, 4 × 4 blocks) with a default edit and with the photo's own. Off must stay within mean 1 and 99th centile 4.
- `loupe`: the loupe's tile (`decodeRegion`, 512 px, at the centre and at the photo's brightest pixel) box-averaged to
  the proxy's scale, as the server makes its proxy, against the proxy's pixels it covers, ΔE2000 in the scene's light
  (L\*a\*b\* with white at 4). Without the tone map, as the loupe now decodes a server photo, within mean 1 and 99th
  centile 4; with it, as it did, printed.

Measured 2026-12-21 on seven ProRAWs (docs/DESIGN.md, "A ProRAW, phone and server"):

| | Exposure (stops) | Above 1 | Default edit ΔE2000 mean / p99 | Photo's edit mean / p99 | Loupe mean / p99 |
|---|---|---|---|---|---|
| Tone map off | −0.007 to −0.001 | −0.005 to +0.010 | 0.02–0.50 / 0.67–1.66 | 0.00–0.77 / 0.00–3.07 | 0.05–0.87 / 0.27–3.59 |
| Tone map on | −0.79 to +3.14 | −2.85 to 0.00 | 0.34–26.1 / 4.5–43.2 | 0.17–25.6 / 0.0–50.0 | 1.0–42.0 / 2.5–76.1 |

In the app: `ServerPhotoCrawl/testTheLoupeOnAServerProRAWIsTheFilesWithoutItsToneMap` (`dev/crawl` gives it the first
Apple ProRAW among its photos as `TONALITE_STAND_IN_PRORAW`): the loupe on the ProRAW opened from the stand-in server
is the loupe on the same file opened on the phone with its tone map turned Off, to the bit.

### The RAW decode

The phone's RAW decode (docs/DESIGN.md, "The RAW decode, the server's") is checked in two halves, so that neither
needs the other's code:

**The unpack**: the mosaic the phone reads from a file, against LibRaw's of the same file (the mosaic's samples, the
black and white levels, the pattern, the crop, the orientation, the as-shot multipliers). LibRaw runs as a black box
on the owner's Linux machine (docs/CLEAN-ROOM.md, "The oracle"); its dumps of a file (`mosaic.pgm` from
`unprocessed_raw`, `identify.txt` from `raw-identify -v`) are compared with the phone's unpack of the same file by
`raw-unpack oracle <file> <folder>` (`dev/raw-oracle <folder of folders>` for all of them): equal, or the difference
explained ("The oracle's answers", below). Where the folder also has `server.libraw.json`, what the server's own
LibRaw build held for the file (docs/PEER.md, S-22), the same command compares against that too, and it is the
reference where the two LibRaws differ ("The server's readings"). `raw-unpack readings <file> <folder>` prints, for
any file, what the server read beside what the file's own directories state. Two of the phone's own unpacks (a NEF's and the same shot's DNG's) are
compared by `raw-unpack compare <a.mosaic> <b.mosaic>`. Without the oracle, the unpackers are held to files made in the tests (`UnpackTests`: a
lossless JPEG encoder and a TIFF writer of the tests' own, every predictor, restart intervals, tiles, packed bits, an
active area, a linearization table, the server's own two tests of a DNG's levels and crop, the phone's own DNG;
`NEFUnpackTests`: a NEF laid out as docs/specs/NEF.md describes, with its MakerNote, and each thing not verified
refused, and the formats as plug-ins; `SeveralSamplesTests`: two samples a sensel; `CameraEntryTests`: the cameras'
entries from DNGs made there, what must agree and what varies, every file the package carries valid against the
schema and as the tool writes it, the D5's numbers, and, with `TONALITE_CAMERA_SOURCES=<a folder the source DNGs are
under>`, each entry made again from its sources and compared byte for byte, an entry whose sources are absent passed
over; `CameraLibraryTests`: the names, the three layers in their order, a value that varies used only where it was
seen, an Adobe DNG learned into a folder; `FrameTests`: the visible image of a file that is no DNG, cut from the raw
image as the entry's frame says, the frame made from a server's reading, two readings that disagree refused;
`ARWUnpackTests`: an ARW laid out as docs/specs/ARW.md describes, refused for its white balance and whole with one
given, and each thing not verified refused).

**The decode**: the picture the phone makes of a mosaic, against the server's own ingest of the same mosaic. The
harness's `ingest` case (`dev/reference/src/ingest.rs`, the `gpu` feature) runs `tonality_engine::ingest` through wgpu:

| What | Command | Where the result is |
|---|---|---|
| Mosaics of formulas (RGGB; GBRG with a crop and a quarter turn; X-Trans), kept; made at server d3afd67 (its PR #78: the proxy's resample explicit arithmetic on both sides, `resample.wgsl` and `LinearPicture.resampled`, S-71/P-84) on this machine's NVIDIA RTX 4000 Ada under Vulkan, 2026-12-26 | `dev/reference-vectors` | `Tests/RawDecodeTests/Fixtures/reference/ingest-*.json`; `IngestReferenceTests` (plain Swift), `MetalIngestTests` (the GPU) |
| A real file | `dev/raw-check <file.dng> <name>` | prints the unpack, then ΔE2000 of the plain Swift ingest against the server's: the maximum, the mean, the 99th percentile, the pixels above 0.5 (`RawFileTests`) |
| The same on the GPU | `TONALITE_RAW_FILE=<file> TONALITE_RAW_VECTORS=~/.cache/tonalite-ios-reference/ingest-<name>.json swift test --filter RawDecodeTests.MetalIngestTests` | as above, for the Metal ingest |
| The GPU against plain Swift, as evidence | `dev/test "-only-testing:RenderTests/RenderTests/ingest(shifted:)"` | evidence cases `ingest.bayer-128x96`, `ingest.shifted-128x96` (docs/CI.md) |
| Through the decoder, into the editor's working image | `dev/test -only-testing:RenderTests/MosaicDecodeTests` (`TONALITE_NEF_FILE=<a D5 NEF>` adds the NEF through the decoder) | also: an Adobe DNG opened is learned, another DNG is not |
| A real NEF beside the same shot's DNG | `TONALITE_NEF_FILE=<file.nef> TONALITE_NEF_DNG=<file.dng> swift test --filter RawDecodeTests.NEFFileTests` (and `TONALITE_RAW_VECTORS=…/ingest-<name>.json` for the server's ingest of the DNG's mosaic) | the same mosaic and levels; ΔE2000 of the plain Swift ingest of the two, and of the NEF's colour against the DNG's |
| The cameras' entries | `raw-unpack camera-table -o Packages/TonaliteKit/Sources/RawDecode/Resources/Cameras <dng or raw file>…` (every source of a camera together; Adobe Lightroom's or Adobe DNG Converter's DNGs alone; a NEF or an ARW with the server's `server.libraw.json` beside it gives the entry its visible image) | one file a camera and `makes.json`; it says which values vary; the same DNGs give the same bytes (`TONALITE_CAMERA_SOURCES=<folder> swift test --filter RawDecodeTests.CameraEntryTests`) |
| What a DNG's opcode lists hold | `raw-unpack opcodes <file.dng>` | each opcode's name, version and flags; a GainMap's area, pitch, points and the range of its gains (DNG 1.7.1, chapter 7). Nothing is applied |
| Which sample of a sensel LibRaw's mosaic is | `raw-unpack planes <file.dng> <oracle folder>` | for a DNG of two samples a sensel: each sample and their sum against `mosaic.pgm` |
| The note on the first open (docs/DESIGN.md, "The camera's kernels") | `dev/test -only-testing:RenderTests/FirstOpenNoteTests`; `TONALITE_CRAWL_ONLY=FirstOpenCrawl dev/crawl <copy.nef> [<copy.jpg>]` | shown for a RAW while the kernels are not made and the build not recorded, not once recorded, again for another build, never for a JPEG; in the app (`-TonaliteFirstOpenSeen ""` clears the build for a launch) a JPEG opens without it, the NEF with it, and launched again the NEF without it |
| The status line's words | `TONALITE_CRAWL_ONLY=RawDecodeCrawl dev/crawl <copy.dng> <copy.nef> [<copy of another format>]` | a DNG and a D5 NEF say "RAW", another format "RAW, Apple’s decode" |
| The server's mosaic, read (S-23) | `swift test --filter ServerMosaicTests` | the server's example becomes the mosaic the ingest takes; the zlib stream inflated from file to file; the samples kept by ETag (`304`, a new ETag replaces them, the budget); `422` is nil; the original under its name |
| The server's mosaic against the phone's own unpack | `TONALITE_NEF_FILE=<a D5 NEF> swift test --filter ServerMosaicCrossCheckTests` (a stand-in made of the example's shape and the phone's unpack); with `TONALITE_LIVE_DEVICE=~/.config/tonalite/device.json TONALITE_LIVE_SERVER=<server>` [`TONALITE_LIVE_PHOTO=<a name in the device's Recent>`, default `_D5N5327.NEF`] the owner's server too, GETs only | the phone's unpack of `…/original` equals `…/mosaic`'s samples, levels, pattern, orientation, crop, white balance, matrix and clip level; a server before S-23, a photo not in Recent or `422` is said and passed |
| A mosaic handed in, through the decoder | `dev/test -only-testing:RenderTests/MosaicDecodeTests` ("A mosaic unpacked elsewhere…") | the same picture as the file's own unpack; the clip level given is taken, not measured |
| The loupe's tile from a mosaic handed in | `TONALITE_NEF_FILE=<a D5 NEF> dev/test -only-testing:RenderTests/MosaicDecodeTests` ("The loupe's tile of a mosaic…", and the NEF test) | the same pixels as the file's tile; the samples read once for the picture and its tiles; a lens margin around it |
| A server photo's original, kept | `dev/test -only-testing:ServerTests/ServerMosaicTests` (`theOriginalIsKeptByItsETag`) | kept under its name by ETag; asked again with `If-None-Match`, a `304` keeps it; the budget lets the least lately read go |
| The loupe on a server photo, in the app | `TONALITE_CRAWL_ONLY=ServerPhotoCrawl/testTheLoupeOnAServerNefIsTheFilesLoupe dev/crawl <copy.nef>`; `TONALITE_CRAWL_ONLY=ServerPhotoCrawl/testTheLoupeOnAServerJpegIsTheFilesLoupe dev/crawl <copy.jpg>` (the first JPEG or HEIC given is the stand-in's photo with no mosaic, `TONALITE_STAND_IN_ORIGINAL`) | the loupe's tile, digested by the app (`-TonaliteLoupeDigest`), is the same file's opened on the phone; the NEF's never asks for `…/original`, the JPEG's asks once |
| A server photo opened from its mosaic, in the app | `TONALITE_CRAWL_ONLY=ServerPhotoCrawl/testANefDevelopedFromTheServersMosaic dev/crawl <copy.nef>` (dev/crawl unpacks the NEF with `raw-unpack` for the stand-in server, `TONALITE_STAND_IN_MOSAIC`) | opened from `…/mosaic` and `…/mosaic/data`, never the proxy, "RAW" at the mosaic's size; opened again, the samples are not sent again |
| The server's `edit` event (S-43), read; what it asks of the open photo; the saves kept to be sent again | `swift test --filter ServerTests` (plain Swift, runs on Linux): `theServersEditEventIsRead` and `theServersCapabilitiesAreRead` (`contract/server/event-edit.json`, `events.kinds`), `anEditEventNamesThePhotoAndItsHead`, `Tests/ServerTests/EditSyncTests.swift` | the example framed as the stream sends it reads as the photo's key, head and etag; reload only when the head moved with nothing unsaved and no save on its way, else behind, else nothing; a newer save replaces the older of the same photo and keeps its failures; backoff 1, 2, 4… 60, 60 s; the queue's JSON holds the key and the edit alone |
| An edit made elsewhere on the open server photo, in the app (*written 2026-12-22 on Linux, not yet run on a Mac*) | `TONALITE_CRAWL_ONLY=ServerPhotoCrawl/testAnEditMadeElsewhereComesToTheOpenPhoto dev/crawl`; `…/testAnEditMadeElsewhereWaitsWhileThePhoneHasChanges` | the stand-in pushes `edit` on its stream: with nothing unsaved the phone reads `…/edit` again and the Exposure slider shows the other side's value, nothing saved from the phone, and Undo is on: one Undo brings the slider back to the value before (the refresh is one undo step, as a version opened is); with a change unsaved the slider keeps the phone's and the checkpoint that follows is merged by the stand-in (`mergedSaves` 1) |
| A save the server can't be reached for, sent again (*written 2026-12-22 on Linux, not yet run on a Mac*) | `TONALITE_CRAWL_ONLY=ServerPhotoCrawl/testASaveTheServerCouldNotBeReachedForIsSentAgain dev/crawl` | the stand-in drops three `PUT …/edit` unanswered (`failSaves`): one notice "Couldn't reach your server to save…", then the save lands on its own with no merge |
| Panoramas on your server, in the app (written on Linux, 2026-12-23; both passed on the Mac's simulator that day) | `TONALITE_CRAWL_ONLY=ServerPanoramasCrawl dev/crawl` (no photo needed: a library of its own, paired with the stand-in server by its link; docs/CRAWL.md, "The stand-in server") | `testAPanoramaIsSentMergedThereAndOpened`: a package in Shots listed with its frames counted and Merge on this phone beside Send, sent whole to a server that takes no merge of the phone's (the stand-in holds each file at its size, the long frame came in three pieces, the record last, the plan asked first), its first merge seen under way and then filed, and that merge opened in the editor by its key; `testTheWaysOfAPanoramaOnYourServer`: the server's own merge asked for, stopped (the stand-in says `cancelled`) and asked for again until filed, the way that needs more memory than is free cautioned, then failing with the server's sentence and Try again, the larger made and opened by its key; `testAPanoramaMergedHereFromThePageIsSentFinished` (2026-12-24, not yet run): one taken in the stand-in camera merged from the page and sent as its picture, no frame sent or offered; `testTheFramesOfAPanoramaDrawnSmallerAreSentAfterIt` (2026-12-24, not yet run): one drawn at 0.6 of its frames' size sent finished, its frames offered with how much larger, sent after, the larger on offer |

ΔE is taken through the file's own colour: camera RGB to Rec. 2020 at the as-shot white, the stand-in baseline
exposure in (`CameraColor.proxyMatrix`), which is what the develop starts from. Measured 2026-12-20 (server commit
054d9de; Intel MacBook Pro, AMD Radeon Pro 5500M):

| Mosaic | Plain Swift, full size | Plain Swift, proxy | Metal, full size | Metal, proxy |
|---|---|---|---|---|
| The made ones (3) | max 0.046, mean ≤ 0.0002 | max 0.030, mean ≤ 0.0001 | 0 (every value equal) | max 0.024 |
| Nikon D5, Lightroom's DNG, 5584 × 3728 (3 files) | max 1.7 to 2.4 at 5 to 8 pixels of 20.7 million, mean 0.00001, p99 0 | max 0.25 to 0.44, mean 0.0001, p99 0 | 0 (every value equal; one file) | max 0.15, mean 0.0001, p99 0 |
| The made ones (3), measured again 2026-12-26: server d3afd67, NVIDIA RTX 4000 Ada (Vulkan), the resample explicit on both sides | max 0.043, mean ≤ 0.00003 (the X-Trans every value equal) | max 0.011, mean ≤ 0.00001 (the Bayer and the X-Trans every value equal; the shifted two values a half step off) | not run | not run |

The pixels above 0.5 in plain Swift are ties of the demosaic's direction tests, where a CPU and a GPU round the last
bit apart; the proxy's residue was the bilinear resample's fixed-point weights until the server wrote that pass out in
plain arithmetic (S-71, 2026-12-26), and is now a value here and there a half step off (two of the shifted proxy's
4,320; one in some sixty thousand on the server's measure), where single precision's last bit crosses a half's edge
(a GPU may fuse the blend's multiply into its add). Not measured yet: the unpack's samples against LibRaw's (below),
and the phone's own GPU (how it stores a half float). The server's is (its PEER.md, S-38): toward zero, as the Mac's;
the harness's probe measured the NVIDIA's the same (`halfProbe` 1).

**What a vector says of its GPU** (since 2026-12-26; `dev/reference/src/common.rs`, `gpu::describe`). The kept
ingest vectors were made on one GPU and come out 0.02 ΔE2000 apart on another (above, "Against the server's own
code"), so an `ingest` or `slide` vector written by the harness now carries `adapter` (`wgpu::AdapterInfo`: `name`,
`vendor` as its PCI id, `device`, `backend`, `driver`, `driverInfo`) and how that GPU stores a half float, measured,
not inferred from the vendor: a 2 × 2 picture of 1 + ¾ of a half float's step at 1 goes through the engine's own
reduction to one pixel (`Ingest::downsample_and_read`, `ingest/downsample.wgsl`, which stores to `rgba16float`; the
mean of four equal values is exact, so only the store rounds) and comes back as `halfProbe`: 1 gives `halfRounding`
"towardZero", 1 + 2⁻¹⁰ "nearest", anything else leaves `halfRounding` out with the value there to explain.
`TONALITE_HALF_ROUNDING=towardZero|nearest` overrides the measurement (the probe is still recorded). The Swift side
(`IngestVectors.storage`) emulates the store the vector names (`Half.Storage.named`) in `Ingest.demosaic`, `proxy`
and `LinearPicture.reduced`; a vector that doesn't say is taken as toward zero, what the Mac that made the first ones
did. The kept three say (since 2026-12-26: NVIDIA RTX 4000 Ada, `halfProbe` 1, "towardZero"). The slide vectors only record it: `SlideReferenceTests`
emulates no store (its `gpuScene` is the half the texture held, written by the harness).

#### The oracle's answers

*2026-12-20, in the clean room (docs/CLEAN-ROOM.md): LibRaw 0.21.2 (`libraw-bin` 0.21.2-2.1ubuntu0.24.04.2) run as a
program on five of the owner's Nikon D5 photos, two NEFs (uncompressed, 14 bits) and three Lightroom DNGs (lossless
JPEG tiles; Lightroom 8.3.1, DNG 1.7), two of the DNGs being of the NEFs' shots. `dev/raw-oracle /room/oracle`.*

| | The three DNGs | The two NEFs |
|---|---|---|
| The samples against `mosaic.pgm` | **Not checked**: the five `mosaic.pgm` could not be opened in the room (they carry another container's SELinux category; every other file there opened). `raw-unpack oracle` compares them once they can be read; it was tried on a PGM made from the phone's own mosaic, which it reads, and on one changed sample, which it finds | **Not checked**, the same |
| The samples, phone against phone | | Each NEF's mosaic equals the same shot's DNG's, sample for sample (20,817,152 samples; lowest 370 and 374, highest 16383) |
| The image's size, the margins | 5584 × 3728, none: agrees | 5584 × 3728, none: agrees |
| The pattern | RGGB: agrees | RGGB: agrees |
| The orientation (`flip`) | 5 for Orientation 8, 0 for Orientation 1: agrees | 5 for Orientation 8: agrees |
| The black level | 400 for each sensel of the 2 × 2 repeat: agrees | 400 (the file's own, MakerNote 0x003d): agrees |
| The white level | "Highlight linearity limits" 15520, the WhiteLevel: agrees, as far as that line is LibRaw's white (it prints no `maximum`) | **Not checked**: the line says 15311 and no `maximum` is printed; the phone takes the camera's entry's 15520 (docs/specs/NEF.md, question 1) |
| The crop | "Raw inset" 5568 × 3712 at 8, 8, the DefaultCrop: agrees | The same inset is printed; the phone crops nothing, as the server's picture of a NEF is whole (docs/specs/NEF.md, question 4) |
| The as-shot multipliers | Agree to the six digits printed | Agree to the six digits printed (the file's own, MakerNote 0x000c) |
| "XYZ->CamRGB matrix" | The DNG's ColorMatrix2 (D65), to the four decimals printed: agrees | The same nine numbers: the entry's D65 matrix agrees, and the claim that LibRaw's matrix for the D5 is the DNG's ColorMatrix2 holds |
| ColorMatrix1 and 2, their illuminants | A and D65, to four decimals: agree | |

The eight open questions of docs/specs/DNG.md: the specification answers the fourth (the pattern starts at the
ActiveArea's corner); the dumps answer the fifth to six digits; the rest stay open, each for a file the five are not
(a LinearizationTable, an ActiveArea inside the image, a mirrored orientation, an opcode list in the raw IFD,
calibration signatures that differ) or for a number `raw-identify` does not print (`maximum`). Said one by one there.

**The second run, the same day.** The `mosaic.pgm` files were made readable and five files added (Adobe DNG
Converter 19.1's DNGs of the server's Canon EOS 5D Mark IV, Sony ILCE-7M3 and Fujifilm X-T3 test files and of
`_D5N8587`, and an iPhone's ProRAW). `dev/raw-oracle /room/oracle`:

| File | Against LibRaw |
|---|---|
| The five of the first run | **The samples agree, every one**, with everything else as above (the NEFs' white and crop still not checked) |
| `_D5N8587-converter.dng` | Everything agrees; its mosaic and levels are also Lightroom's DNG's of the shot, in every value |
| `sony-a7m3.dng` | Everything agrees: 24.3 million samples, 6048 × 4024, black 512 × 4, white 16300, the crop 6000 × 4000 at 12, 12, both matrices as CameraCalibration · ColorMatrix (the calibration is not the identity). Its OpcodeList3 leaves the mosaic alone |
| `fuji-xt3.dng` | Everything checked agrees: 26.0 million samples of a 6 × 6 array, black 1022 × 36, white 16383, the matrices composed. Not checked: the pattern (`raw-identify` prints sixteen letters for it; the samples stand for it). The picture is not made: the ingest's X-Trans kernel is not on the phone |
| `canon-5d4.dng` | Two samples a sensel: LibRaw's mosaic is the first of each (`raw-unpack planes`: 0 of 31.3 million differ; the second differs in 31.1 million), and the phone now reads that. Its visible image is the ActiveArea (6720 × 4490 at 148, 54), as the phone's, and the samples agree. **One difference**: the crop. The phone's is 0, 0, 6720 × 4480 from the ActiveArea's corner, as the file states; LibRaw prints an inset at left 296, top 108, twice the margins (docs/specs/DNG.md, question 10; docs/PEER.md, P-27) |
| `IMG_3762.DNG` | Not unpacked (a linear DNG); LibRaw does not open it either |

**The cameras' entries** (`Resources/Cameras`): the Nikon D5's from four DNGs that state the same calibration and
levels (nothing varies: ColorMatrix1 and 2 under A and D65, ForwardMatrix1 and 2, identity CameraCalibrations,
AnalogBalance 1, BlackLevel 400 × 4 on a 2 × 2 repeat, WhiteLevel 15520, all at ISO 1600); the Canon's, the Sony's
and the Fujifilm's from one DNG each. Each is made again from its sources byte for byte
(`CameraEntryTests.anEntryMadeAgainFromItsSourcesIsTheFile`, 4 of 4). Only the D5's is used by an unpacker, and only
for it is LibRaw's matrix for the camera's own file known to be the DNG's ColorMatrix2 (docs/specs/DNG.md, question
11).

#### The server's readings

*2026-12-21, the third run: `dev/raw-oracle /room/oracle` on forty files. Thirty were added, one from each group of
the owner's library of 101,481 RAW and DNG files (`specs/library/census.md`), each with libraw-bin 0.21's dumps as
before and `server.libraw.json` from the server's LibRaw 0.22.2. The script exits 0.*

| Files | The phone | Against the server's reading and LibRaw's mosaic |
|---|---|---|
| Nine mosaic DNGs: a D7000's and a D3200's own, a D3's from Camera Raw, three X100F's (two mirrored), an EOS M3's (ActiveArea inside), two Huawei phones' | Unpacked | **Everything agrees, 16 checks each**: every sample, the size, the pattern (the 6 × 6 too), the flip, the black levels, the white level (`maximum` is the WhiteLevel), the as-shot multipliers to the last bit, the crop |
| A D5's NEF (`_D5N5757.NEF`) | Unpacked | 13 checks agree, among them the white level, 16383, since the change below. Not checked: the crop (LibRaw has an inset, the phone and the server's picture are whole) |
| The ten files of the earlier runs | As before | No server reading; against libraw-bin as before, all agree. The 5D Mark IV's crop is no longer compared with `raw-identify`'s line (docs/specs/DNG.md, question 10) |
| Five linear DNGs (three ProRAWs, a panorama, an HDR merge) and `IMG_3762.DNG` | Not unpacked: already demosaiced | The two JPEG XL ones LibRaw does not unpack either |
| A D3's uncompressed NEF | Not unpacked: no entry for the camera | docs/specs/NEF.md, question 10 |
| Five compressed NEFs (D7000, D5300, D3000, D3200, D3400) | Not unpacked | No public document of the compression (docs/specs/NEF.md, question 5) |
| Two ARW, three CR2, two RAF, an RW2, an ORF | Not unpacked: no unpacker | No public document of the formats: `docs/specs/ARW.md`, `CR2.md`, `RAF.md`, `RW2.md`, `ORF.md` say what is known and what is asked |

What the readings changed on the phone:

- **A NEF's white level is the sample's bits all set** (16383 for the D5), no longer the entry's 15520: the server's
  `maximum` is 16383 for the four 14-bit bodies and 4095 for the three 12-bit ones (docs/specs/NEF.md, "The white
  level"). A D5's NEF is now 0.08 EV darker than the same shot's DNG, as on the server: through one colour, the
  NEF's picture at 16383 against the DNG's at 15520 is a mean ΔE2000 of 0.85 and a 99th centile of 1.26
  (`_D5N8587`; 0.81 and 1.27 for `_D5N8479`), and more where the DNG clips and the NEF does not yet (the largest,
  20.6 and 7.2). At one white level the two pictures are the same, as before (the table below).
- **A DNG's crop whose corner is off the filter array's repeat** moves up to it, as the server's LibRaw has it: 14, 6
  and 4255 × 2832 for the D3's DNG that states 13, 6 and 4256 × 2832; 18, 24 and 5998 × 3997 for the X100F's that
  state 16, 21 and 6000 × 4000 (docs/specs/DNG.md, question 12; `UnpackTests.aDefaultCropIsTheFrame`).

What they answered of docs/specs/DNG.md's questions: the white level (1), the LinearizationTable (2: LibRaw's mosaic
is after the table), the multipliers' last bit (5), every orientation, mirrored ones too (6), the OpcodeList2 of a
mosaic (7: a GainMap and a FixVignetteRadial are not applied, by LibRaw or the phone), LibRaw's doubled inset (10),
and four more cameras whose LibRaw matrix is their DNG's ColorMatrix2 (11). Open still, and absent from the whole
library: an ActiveArea with an odd corner (3) and calibration signatures that differ (8).

Not compared: `rgb_cam` and `pre_mul`, which LibRaw makes from the matrix and the multipliers in a way no public
document at hand gives; `raw-identify`'s "XYZ->CamRGB" line stays the check of the matrix.

#### The uncompressed formats

*2026-12-21, the fourth run: `dev/raw-oracle /room/oracle` on forty-two files (the D3's NEF and the ILCE-7RM4's ARW
were there; Adobe DNG Converter's DNG of each was added). The script exits 0.*

| File | The phone | Against LibRaw's outputs and the server's reading |
|---|---|---|
| `LSP_4925.NEF` (Nikon D3, uncompressed, 14 bits) | **Unpacked now**: the entry `Nikon/D3.json` from the converter's DNG; the visible image 4284 × 2844 from column 2 of the 4288, the server's | 11 checks agree: all 12,183,696 samples, the size, the pattern, the flip, the black level (0: the entry's, the file has none), the white level 16383, the multipliers. Noted, not counted: **the matrix, four of whose nine numbers are 0.0001 from LibRaw's** (the entry's are Adobe's: docs/specs/NEF.md, question 3) |
| `LSP_4925-converter.dng` | Unpacked | 9 agree, nothing left out |
| `CRF00150.ARW` (Sony ILCE-7RM4, uncompressed, 14 bits) | **Refused by the phone: its white balance is in Sony's private tags alone** (docs/specs/ARW.md, question 1). Compared all the same, the server's multipliers given to the unpack: the entry `Sony/ILCE-7RM4.json`, the visible image 9568 × 6376 of 9600 | 11 checks agree: all 61,005,568 samples, the size, the pattern, the flip, the black level 512 (the entry's), the white level 16383 (the file's tag 50717), the matrix. Not checked: the multipliers (given), the crop (none for a file that is not a DNG) |
| `CRF00150-converter.dng` | Unpacked | 10 agree, nothing left out; its samples are the ARW's (one checksum) |
| The other thirty-eight | As in the third run | The same counts; the D5's files now through the entry's frame (the whole image), nothing changed |

A raw file that is no DNG is refused by the script's first step when the phone refuses it; when the white balance is
all it lacks, the comparison runs with the server's and the line ends "the phone refuses it".

**The D3's NEF against the converter's DNG of the same shot** (`NEFFileTests`, as the table below): the same
samples, the DNG's 4284 columns being the NEF's columns 2 to 4285; the same black level and pattern; the NEF's
matrix the DNG's under D65 to the bit. The ingest's picture through one colour, at one white level: ΔE2000 max 0.38,
mean 0.00001, 99th centile 0. The NEF's colour against the DNG's under ColorMatrix2 alone: max 0.38, mean 0.00004.
Against the DNG's own colour (both calibrations, as shot 5033 K): max 0.78, mean 0.22, 99th centile 0.54. At its own
white level (16383 where the DNG says 15892, 0.04 EV): mean 1.28, 99th centile 29, max 48: this photo has blown
highlights, which the DNG clips at 15892 and the NEF at 16383, so the two differ most there. That is the server's
difference between the formats (the brief: "follow the server"), larger on this photo than on the D5's two.

**The Huawei phones' GainMaps** (`raw-unpack opcodes`): four maps a file, one a sensel of the repeat, 3 × 4 points,
optional, **every gain exactly 1.0 in both files**. Applied or not, the pictures are the same; what the server does
with a gain map that is not 1 cannot be seen from these (docs/specs/DNG.md, question 7). Not implemented.

**A NEF against the same shot's DNG**, plain Swift, full size inside the DNG's crop, every third pixel a side, the
NEF at the DNG's white level so that the rows speak for the unpack (`NEFFileTests`; at its own, see above):

| | `_D5N8587` (as shot 3523 K) | `_D5N8479` (as shot 3025 K) |
|---|---|---|
| The ingest's picture, one colour for both | max 0.22, mean 0.00000, p99 0 | max 0.06, mean 0.00000, p99 0 |
| The NEF's colour against the DNG's under ColorMatrix2 alone | max 0.23, mean 0.00002, p99 0 | max 0.06, mean 0.00001, p99 0 |
| The NEF's colour against the DNG's own (both calibrations) | max 1.66, mean 0.24, p99 0.64 | max 1.54, mean 0.38, p99 1.14 |
| The NEF's picture against the server's ingest of the DNG's mosaic | max 2.38 at 8 pixels of 20.7 million, mean 0.00001, p99 0 | no vectors |

The first two rows are what the phone answers for: the residue is the multipliers' last digits (the camera's
fractions in the NEF, the reciprocals of Lightroom's six decimals in the DNG). The third is not the phone's: the
server gives a file that is not a DNG one matrix, at 6504 K, and a DNG its two interpolated at the shot's white, so
under tungsten a NEF and its DNG are that far apart on the server too. The fourth is the DNG's own row above (the
demosaic's ties).

### The merges

`RenderTests/MergesTests.swift` merges made-up RAWs through the editor's decode (docs/MERGES.md). Since a DNG of a
mosaic decodes as the server decodes it (v0.2.3; "The RAW decode", above), three of its expectations were tied to
Core Image's decode and were restated for the new one (2026-12-21, the v0.2.3 regression run):

| Test | Until v0.2.2 (Core Image) | Now (the server's decode) | Why |
|---|---|---|---|
| `eachDecodeStopsMeasuringARawUnderTheMergesNearWhite` (was `coreImageStopsMeasuringGreenAtNineTenthsOfWhite`) | A green stops at 90 % of the white; a clipped green beside red 0.95 and blue 0.99 rebuilt at 0.96 to 0.98 | A green is measured to the ingest's clip level (0.92 stays 0.92); one at or over the white comes out at 0.999; the pale patch comes out white (all three over 0.97) | The ingest measures to its clip level (`Levels.ingestClip`, about 98 %) and rebuilds what clipped at or above it. Core Image is still asked of the same mosaics (it decodes RAWs the phone does not unpack, and every linear DNG, the merges' own): its 90 % is checked as before. The merges' 85 % is under both. |
| `aBracketOfRAWsMergesAsBrightAsItsMiddleFrame`, the 90th centile against the radiance | The merge within 1.25 times its middle frame (23 % against 22 %) | Where the bright frame measured, within 1.25 times its middle frame (6.0 % against 5.3 %; 5.3 % before the clip flags); where only the dark one did, under that frame put in place (21.7 % against 26.3 %; 21.0 % before the flags) | The merge's code did not change. The new demosaic (RCD) is much sharper (the middle frame alone at 7.0 % from 22 %); at the scene's pixel-hard edges the merge puts the frames held off in place by a bilinear sample and drops the middle frame's sample (one of its four taps near white, though weighed 0: 14.3 % becomes 11.2 % without that; or a ghost against the softer estimate), falling back to the dark frame's (the server's merge does the same). Held still, the same bracket merges at 6.9 % against 7.0 %. Medians and the other checks are unchanged. |
| `whatTheIngestRebuiltIsNoMeasurementInAMerge` (new, 2026-12-21) | — | A camera whose green saturates at 70 % of its declared white: the middle frame's lamp is rebuilt by the ingest (flagged, decoded at 0.70 of white, under the merges' 85 %), the dark frame measured it. The merged lamp's green is −0.05 % from the scene's (90th centile of the distance 1.7 %); without the flag, −56.3 % (the rebuilt 0.70 taken for a measurement). The decode's alpha is 0 on the lamp in the middle frame only, 1 on the ground; the editor's picture stays opaque | The ingest's clip flag (its alpha) reaches the merge (`MosaicDecode.ClipMask`, `decodeRows`' alpha, `Decoded.clipped`), as the server's merge reads it (docs/MERGES.md, "Clipped samples"). With it, the bracket above: 90th centile against the radiance 15.5 % (14.3 % before), median 0.97 % (0.95 %), greens −0.33 % (−0.39 %). |
| `theTestChartsBracketAndBurstMergeAsTheCamerasWould`, the size | 1024 × 768 | 1022 × 766, the size its own frame opens at | The chart's mosaic starts on blue (BGGR); the ingest puts a mosaic on the RGGB phase (`Ingest.phase`: a column and a row off, whole 2 × 2 blocks), as the server's does. Every frame opens at that size, and the merge is its frames'. |

### The fuzz of the timeline

`Sources/TimelineFuzz` is the timeline's page without its screen: every change a person can make to a timeline is a
value (`TimelineOp`: a clip added, a cut and what its bubble was told, a trim, a move, a speed, a fade, a sound
separated or brought back, overlays and titles added, moved, trimmed and removed, a clip moved between the storyline
and the lanes, the box's moves and removals, the settings), applied as the page applies it. A seed gives a sequence
of them (`TimelineGenerator`, on SplitMix64, the same on every machine), which mostly asks for what a person would
and sometimes for what the page must refuse (a time before 0, a lane past the last, a speed of 0).

After every change the timeline must keep every rule written at the top of `TimelineInvariants.swift`, each with a
name: of the timeline as it stands (no piece empty or backwards, cuts inside their clips, fades within their pieces,
no two overlays over one another on a lane, lanes closed up and within -16 to 16, a sound apart's owner, the length,
the file read back equal to itself) and of the change (a cut's two ends, its fades as chosen and its sounds cut with
it; bringing a sound back takes that clip's and no other's; a trim moves only the edge dragged; the box's pieces
move together). History must have words for the change, the right ones (`Fuzz.words` in the tests), and a timeline
sent to your server's form and read back must be the timeline.

- Every run (`Tests/FuzzTests/TimelineFuzzTests.swift`): seeds 1 to 24, 250 changes each from an empty timeline, and
  seeds 101 to 112 from a crowded one (`TimelineGenerator.crowded`: every lane of both sides taken, which a run from
  nothing seldom reaches). A few seconds. Plain Swift: the Beelink runs it too.
- A soak: `TONALITE_FUZZ_SEED=<first seed> TONALITE_FUZZ_STEPS=<changes a seed> TONALITE_FUZZ_RUNS=<seeds>
  TONALITE_FUZZ_START=<empty|crowded|both> dev/test -only-testing:FuzzTests`. Without a seed it takes the clock's and
  prints it. Thirty seeds of 2000 changes from both starts take about ten minutes on the Intel Mac.

**A failure, and how to see it again.** A failure prints its seed, the change it broke on, the rule's name and what
was wrong, then the fewest changes found that still break that rule (delta debugging: the run is cut down by taking
changes out while the rule still breaks), written as Swift to paste into a test, and a line to run it again:

```
timeline fuzz: seed 20261220 broke “words” at step 1505 of 2000
  <what was wrong, in words>
the shortest sequence found that breaks it (4 of 1505 changes):
  <each change, as Swift>
again: TONALITE_FUZZ_SEED=20261220 TONALITE_FUZZ_STEPS=2000 TONALITE_FUZZ_START=empty dev/test -only-testing:FuzzTests
```

The same seed gives the same changes on any machine, until the generator itself is changed (a new kind of change, or
a new draw in an old one, moves every seed's sequence: the changes printed are what to keep, in a test, not the
seed). `TONALITE_FUZZ_TRACE=1` prints each change before it is made, for a run that stops the process. The test to
keep is the few changes applied to a timeline and what must be true after, in `Tests/CutTests/TimelineRulesTests.swift`
beside the others, with the seed in its comment.

### The stress test of composing and exporting

`Tests/RenderTests/CompositionStressTests.swift`, on Apple platforms: timelines from the same generator, made into
what AVFoundation plays and exports (`StorylineComposition.make`) from a small library of movies and pictures the
test writes itself (a clip of two frames, one without sound, one whose sound stops before its picture and one
whose sound goes on after it), and read back against the timeline:

- the composition is as long as the timeline, to a tick of its clock (1/600 s);
- its stretches run from the start to the end with nothing between them, and each shows the pieces the timeline has
  there and no other, in their order (lanes under the storyline, the storyline, lanes over it), each from where the
  timeline has it to a tick, from the right second of the right file at its speed (its last frame, where its
  picture has ended and its sound goes on);
- every sound is where the timeline has it, from the right second of its file, and nothing else is heard; its level
  through its fades is the timeline's (`Project.faded`);
- the mix's ramps are in order and none is over another (`MixRamps`: AVFoundation stops the app over one that is);
- a few frames are drawn through the grading compositor, and a timeline of six seconds or less is exported and the
  movie's length, frame and sound checked. The frames are small (256 on the long side: the test is of what is laid
  where, not of pixels), and a frame under 144 on its short side is not exported (HEVC refuses 128 × 72 on the Intel
  Mac).

Every run composes seeds 1 to 24 (120 changes each, composed every sixth change) and six seeds from a crowded
timeline, then the worst cases on purpose: one frame (and one a third of a tick long), two hundred clips cut at no
tick, clips on all thirty-three lanes at once, 4× then ¼×, fades that cover their whole piece, an overlay past the
storyline's end, a clip whose sound outlasts its picture, pictures only, titles only, a sound apart whose clip was
removed.

A failure prints the seed, the rule and the fewest changes that still break it, as the fuzz does, and its line:
`TONALITE_FUZZ_SEED=<seed> TONALITE_FUZZ_STEPS=<changes> dev/test -only-testing:RenderTests/CompositionStress`.

### The memory check

`CompositionMemory`, in the same file, runs only with `TONALITE_MEMORY=1` and alone
(`TONALITE_MEMORY=1 dev/test -only-testing:RenderTests/CompositionMemory`; `dev/regress` does): the number it reads
is the whole process's, and the other tests' memory would be counted with its own. It prints what it measured.

- A crowded timeline composed, a frame drawn and all of it let go, 120 times: after the first 20 the process is no
  larger (less than 0.3 MB a round).
- The grader's textures: eight graded layers, then one for a while, and the seven no longer shown have given theirs
  back.
- A graded timeline of three layers exported at 1280 × 720: the process is no larger at the end than a quarter of
  the way in.

It says whether memory comes back, on a Mac. It does not say how much an iPhone has, nor how many clips an iPhone
decodes at once: thirty-three lanes of clips compose and export on a Mac, and that many decoders on a phone are
untested. Memory is judged on the phone (docs/VIDEO-EDITOR.md).

## The app's screens

`dev/crawl` drives the app on a simulator (docs/CRAWL.md): the walk, and a test for each feature, which show that
the screens work. Four more are there to break them. They are in `App/TonaliteCrawl`, run through `dev/crawl`, and
are not part of the walk:

| Tests | What | On the Intel Mac, after the build |
|---|---|---|
| `Regress` | Each bug found on the screens, as the fewest steps that show it. Each was seen to fail on the app without its fix. | 5 minutes |
| `ScreensCrawl` | The screens, sheets and menus nothing else reached: each control used, and what it did checked. | 17 minutes |
| `Stress` | Touches at random from a seed in each of six places of the app, with checks every few of them. | 4 minutes at 20 actions a place |
| `Memory` | Each screen opened and closed again and again, the app's memory read after each closing. | 25 minutes |

Before a release tag, with the walk itself (`dev/crawl <a copy of one photo>`):

```sh
TONALITE_CRAWL_ONLY="Regress ScreensCrawl" dev/crawl
TONALITE_CRAWL_ONLY=Stress dev/crawl      # a seed from the clock, printed; TONALITE_STRESS_SEED chooses it
```

and `TONALITE_CRAWL_ONLY=Memory dev/crawl`. Give each its own run: all of them in one take over three hours. As for
the engine, a failure is fixed or the tag waits, and a bug found goes into `Regress` as a test that
fails before it is fixed. With more than one simulator booted, `TONALITE_SIMULATOR` says which (docs/CRAWL.md).

### A library of its own

These tests press anything, so they don't run on the simulator's own library and settings. A debug build takes
three launch arguments for it (`Storage.swift`, under `#if DEBUG`; a release has none of this):

- `-TonaliteLibrary <folder>`: the videos' library (takes, videos, pictures, exports, timelines, clips' edits) is
  that folder of the Mac's in place of the app's Documents. With it the app reads no pairing (no server, whatever
  the simulator is paired with), never writes into Photos (Save to Photos and a take's Add to Photos refuse), and
  Photos' Recent is kept in the folder and begins with the pictures of its `Recent photos`.
- `-TonaliteSettingsKept <file>`: the app's settings are written to the file and set to their defaults, so a run is
  the same whatever was chosen on the simulator. `-TonaliteSettingsBack <file>` puts them back; each test's
  teardown launches the app once more with it. (A test process killed before its teardown leaves the simulator's app
  on default settings until the next of these tests ends.)

`StressLibrary.swift` makes the folder anew for each launch: three small movies with sound (4, 6 and 2 seconds), a
picture, and the timeline "Stress", which uses them every way the page offers (three clips in the storyline, one at
twice its speed; a clip and a title on lanes over it, a picture on a lane under it). Where a test asks, Photos'
Recent begins with a few photos (one a panorama), or the timeline is forty short pieces. `StandIn.swift` launches
the app on it and has what the tests share (a control tapped by its identifier, a picker's choice, a menu let go,
an export waited for).

What still comes from the simulator: Photos' and Files' pickers (opened and cancelled, never chosen from), and the
camera, which a simulator doesn't have (`dev/crawl` gives it a stand-in take to play).

#### The stand-in take's sound

A phone's take has the microphone's sound in its mosaic movie, which the develop keeps in the clip. So the stand-in
take has one too (2026-12-23): `dev/crawl` makes it with `take-develop mosaic-take … --sound aac`, which writes a
1 kHz sine at −12 dBFS peak on both channels for the whole take (`--tone <Hz>`, `--tone-level <dBFS>`; `--sound lpcm`
for 24-bit PCM), in the phone's format, AAC 256 kbit/s, 48 kHz, stereo (`HLGMovieWriter`'s). The samples are plain Swift
(`Video/StandInTone.swift`); `StandInSound` gives them to the writer beside the frames, ahead of them when the writer
waits for it, and the movie is ended at its last frame. Without `--sound`, `mosaic-take` writes no sound, as before.
The stand-in camera's Record copies the whole take folder, its movie's sound with it; Takes' develop puts it in
`developed.mov` (its `develop.json` says "the mosaic's, as it was recorded"). Why: without it the timeline's level
meter had nothing to read on the camera's clip, and `LevelCrawl.testAPiecesLevelAndTheMeter` failed with "peak −∞"
(now, the clip brought down to −5.5 dB, the meter reads a peak of −18, 2026-12-23); the clip's page draws its waveform too.
`StandInSoundTests` (RawIngestTests) checks the tone's samples on every machine, and, on a Mac, a movie written as
`mosaic-take` writes it: AAC and PCM, two seconds, the peak within a decibel of where it was put (AAC) or exactly (PCM).
LevelCrawl takes the newest clip in Videos: run the walk, or `CameraCrawl` (the walk's camera alone, a few minutes),
before it: `TONALITE_CRAWL_ONLY="CameraCrawl LevelCrawl/testAPiecesLevelAndTheMeter" dev/crawl <photo>`.

### The stress test

`Stress.swift`: one test a place (`testPhotos`, `testEditor`, `testVideos`, `testTimeline`, `testCamera`,
`testSettings`), each a run of `TONALITE_STRESS_ACTIONS` actions (20 by default) drawn from the seed
(`TONALITE_STRESS_SEED`; the clock's when none is given, and printed) by SplitMix64, one sequence a place. Before
each action the test reads the whole screen (the accessibility tree, flat: `Look`), names the screen in front by
what only it has, and draws the action from what is there:

- a tap on a control, a tap anywhere, a double tap, a hold, a drag, a drag from one control to another;
- a burst of three to eight taps 50 to 140 ms apart; a tap and then a touch 0.1 to 0.45 s later, while the sheet or
  menu it opened is still opening;
- two fingers: a pinch, a drag, a twist, and a second finger tapping while the first drags (played through
  XCTest's own event synthesis, `StressTouches.swift`; checked with Xcode 26.5);
- the phone turned, and turned in the middle of a drag; the app sent to the Home screen and brought back, also in
  the middle of a drag;
- odd text into a text field: nothing, spaces, some 300 characters, emoji, right to left, a right-to-left override,
  stacked marks, a path, quotes and slashes, 0, −1, a number too large, 1e309, NaN, a decimal comma, ½;
- for the timeline, three short scripts as well (clips imported from the takes' list, a title added, a waiting
  piece carried onto the timeline), since random touches seldom fill a timeline.

It stays in its place: a run found on another screen at two checks running is brought back by that screen's own
way out, and the place's own way out is pressed one action in twelve only. It never presses what leaves the app or
writes outside the stand-in library (Add or Save to Photos, Share, AirDrop, Send, Pair, Unpair, a link in the
Glossary's page); iOS's own pickers and the share sheet are only left.

**The checks.** Before every action:

- the app is running, in front (a stop is a crash, or the app was killed);
- it answers (the screen read) within `TONALITE_STRESS_HANG` seconds (5); three slow answers running fail the run.

Before the first action, after every fifth and at the end:

- its memory (`phys_footprint`, read from the Mac through `proc_pid_rusage`) is under `TONALITE_STRESS_MEMORY_MB`
  (2500; an iPhone stops an app near 3400);
- no alert it can't leave, no blank screen. A screen it has no name for is not a failure: it is written into the
  summary and its tree kept (`stress/<place>-<seed>-unknown-N.txt`), to be given a name in `Look`;
- on a timeline: the time reads as a time ("Playhead at 0:03.20 of 0:14.00") and the playhead is within the length;
  Play, the picture and the timeline are on the screen; Play is off only for an empty timeline that says how to fill
  it, or during an export; the storyline's clips are numbered from 0 without a gap; a chosen block has both trim
  brackets or neither. In the photo editor: no "Can’t open this photo".

**A failure, and how to see it again.** A failure writes into `stress.md` in the crawl's folder (and `dev/crawl`
prints it): the place, what failed, the seed, the last thirty actions in words, and the command for the same run;
beside it a screenshot and the screen's tree (`stress/<place>-<seed>.png`, `-screen.txt`), and the app's crash log
where there is one.

```
## <place>: <the screen>: <what was wrong, in words>

Seed <seed>, after <n> actions of a run of <actions>. Again, the same run:

    TONALITE_STRESS_SEED=<seed> TONALITE_STRESS_ACTIONS=<actions> TONALITE_CRAWL_ONLY=Stress/test<Place> dev/crawl

The last actions:

  <n - 1>. drag video.overlay.1 “Title, lane 2, …” by (-64, 12) in 0.4 s
  <n>. burst of 5 taps on video.split “Cut at the playhead”

The screen then: stress/<place>-<seed>.png; what was on it: stress/<place>-<seed>-screen.txt
```

The same seed draws the same numbers, and the library and the settings are the same at every launch. What a seed
does not hold still is time: each action is drawn from what is on the screen when it is drawn, so an animation a
little slower, a thumbnail not yet made or a film still being composed changes what there is to draw from, and from
there the run is another run. A failure that doesn't come back from its seed is looked for in its last actions,
which are written as a person would make them; the test to keep in `Regress` is those few steps, not the seed.

Each place ends with a line in `stress.md`: its actions, its memory at first, at most and at the end, the slowest
answer, and the screens the test had no name for.

What has been run (2026-12-18, an iPhone simulator on the Intel Mac): seed 1 only, on the six places, at 20 and at
40 actions a place, and the timeline at 30. No crash, no hang and no rule broken; the app's memory was 113 MB at
most (the timeline); one answer took 5.1 s while the Mac was busy with another build. The one failure was the
test's own (it pressed Home while a drag of its own making still played, which XCTest refuses; it brings the Home
screen forward now). The four bugs below were found by reading the code while the tests were written and by
`ScreensCrawl`, none by a seed: one seed is a check that the test runs, not a search. Other seeds, and a long run
(`TONALITE_STRESS_ACTIONS` in the hundreds), are still to make.

### The memory test

`StressMemory.swift`, `Memory`: four tests (Photos and the photo editor; Videos, a timeline and Takes; a
timeline's sheets; the camera and Settings), each on a library of its own, each opening and closing its screens
`TONALITE_STRESS_ROUNDS` times (12) and reading the app's memory after each closing. Growth that goes on fails: more
than `TONALITE_STRESS_MB_A_ROUND` (3 MB) a round, by a line fitted through the last two thirds of the rounds, the
first third being left to the app's own warming up. Each screen's figures are a line in `stress.md`.

The figures of 2026-12-18 (an iPhone simulator on the Intel Mac; megabytes after the first closing and the twelfth,
and the slope over the last eight):

| Screen | First | Twelfth | A round |
|---|---|---|---|
| Photos | 54 | 59 | +0.41 |
| The photo editor, a photo from Recent | 65 | 69 | −0.14 |
| Videos | 64 | 67 | +0.14 |
| A timeline | 77 | 78 | +0.05 |
| A timeline, played for a second | 81 | 92 | +0.60 |
| Takes | 91 | 91 | 0 |
| The timeline's settings | 85 | 99 | +0.93 |
| The timeline's history | 99 | 99 | 0 |
| The import list of the takes | 99 | 100 | +0.01 |
| The camera (a stand-in take) | 59 | 65 | +0.17 |
| Settings | 66 | 68 | +0.13 |

Nothing fails. Two lines climb about a megabyte a round while they are among the first things a new app does (the
timeline's settings; a timeline played for a second); in a run where the app had been through other screens first,
the settings went from 91 to 95 and the timeline played stayed at 99 to 100. Twelve rounds don't tell an app still
warming up from a slow leak: forty would.

#### The forty-round run (not made yet)

The test that settles those two lines. It is the same memory test, longer, on the two tests that hold them:

```sh
TONALITE_SIMULATOR=<a simulator's UDID> TONALITE_STRESS_ROUNDS=40 \
  TONALITE_CRAWL_ONLY="Memory/testATimelinesSheets Memory/testVideosAndATimeline" dev/crawl
```

- **How long:** about fifty minutes on the Intel Mac. Nothing else should use the simulator, and a build running
  beside it slows the screens enough to fail a wait.
- **Where the figures are:** `stress.md` in the run's folder (`~/.cache/tonalite-crawl/<time>-<simulator>/`), a line
  a screen: the megabytes after each closing, and the slope over the last two thirds of the rounds.
- **How to read it:** the lines "The timeline's settings" and "A timeline, played for a second".
  - *Warming up:* the figures level off (the last ten rounds within a megabyte or two of each other) and the slope
    falls well under the twelve-round one (+0.93 and +0.60 MB a round). Nothing to fix; note the figures here.
  - *A leak:* they climb to the end at about the same megabyte a round (some 40 MB over the run). Then find what a
    round leaves behind (Xcode's memory graph on the simulator after a few rounds by hand), fix it, and keep the
    forty-round figures here as the test that shows it.
- **It fails by itself** only above `TONALITE_STRESS_MB_A_ROUND` (3 MB a round): a slow leak passes, so the figures
  are read, not only the result.
- **On the phone:** the simulator's figures are not the phone's (docs/CRAWL.md); a leak found here is worth seeing
  once on the device, where memory is what ends the app.

A timeline's page adds an observer of its player's time that it never takes away (`VideoModel.init`). Read, it
holds nothing: its block has the page's model weakly, and the player goes with the model. Measured, a timeline
opened and closed twelve times is one megabyte larger at the end, where a page kept alive with its player and its
film would be several each time. Left as it is.

This says whether a simulator's memory comes back. What an iPhone has, and where it stops the app, is judged on
the phone (docs/VIDEO-EDITOR.md).

### The screens nothing else reached

`ScreensCrawl.swift`. Before it, the walk and the features' tests reached: Home; Photos (a photo opened, the kinds
of merge); the photo editor's groups and tools, View, the Export sheet, the Glossary; Videos (a new timeline); a
timeline (clips from the takes' list, drags into and over the storyline, the box, Transform, titles, the
settings' Shape, the empty exports list); the camera's screens; Settings; pairing, with `--server`. What had no
test, and has one now:

| What | Test |
|---|---|
| The + menu's sources: Photos' picker and Files' (opened, cancelled), the takes' list, Text; the waiting area cleared; a title let go on the storyline | `testTheImportMenu` |
| A waiting piece carried into the storyline, over it (a new lane), under it, and let go off the timeline | `testFromTheWaitingAreaOntoTheTimeline` |
| The timeline's settings: the SDR A/B shown for HLG and PQ and gone for Rec. 709; H.264 with HDR says so; a custom size with odd text; rate, fill, sound | `testTheTimelineSettings` |
| History: a version's ⋯ and its held menu, Name… with odd names, Open, Delete later versions… | `testTheTimelineHistory` |
| An export on this iPhone, the exports list, an export played, shared (the share sheet closed) | `testAnExportAndTheExportsList` |
| Videos: new timelines under odd names (emoji and right to left, 340 characters, slashes and quotes, spaces only), Rename, a card held and its timeline deleted, a clip held | `testTheVideosPage` |
| Undo, Redo, Cut at the playhead (refused at a clip's first frame, in words), Undo and Redo pressed fast | `testUndoRedoAndSplit` |
| Settings → Library with a stand-in drive: Choose a folder (cancelled), Move with its question, Use this iPhone | `testSettingsLibraryWithADrive` |
| The camera's settings: Develop where, Reset to defaults | `testTheCameraSettings` |
| Photos' Recent: a photo held and removed from Recent, one opened and closed, Select and Cancel | `testPhotosRecent` |
| Videos' Add video (Photos' picker and Files', cancelled); a clip's page: its sound off and on, its menu, the video deleted after a question, and the timeline that used it opened and played | `testAClipsPage` |
| A clip's page in the timeline's viewer (2026-12-21): no AVKit controls, the strip of the clip alone, a drag seeks, a pinch scales the time (the same drag seeks less), a tap on the picture plays and a second pauses | `ClipPageCrawl.testTheClipPlaysInTheTimelinesViewer` |
| Every clip's sound drawn: the stand-in timeline's lane video and first storyline clip say "Its sound drawn" | `ClipPageCrawl.testEveryClipsSoundIsDrawn` |
| A piece's own level (2026-12-22, S-27): a clip chosen, its Level slider dragged down, History says Level; played, the level meter beside the timeline (level with its rows, 2026-12-23) reads a level; the slider dragged while it plays, the playing goes on (heard while dragged, P-38; the mix itself is `SoundApartTests.aDraggedLevelIsHeardAsItWouldBeKept`) | `LevelCrawl.testAPiecesLevelAndTheMeter` |
| The timeline page's layout (2026-12-23): upright, the 16:9 picture as wide as the page, the timeline at least two rows, the meter left of it and as tall as half of it at least; sideways, the picture over half the height, the timeline and Play in reach, with a clip chosen too (sizes written beside the screenshots) | `TimelineLayoutCrawl.testThePictureAsLargeAsItCanBe` |
| Full screen (2026-12-23): opened from the picture's corner over the whole screen, played (Pause), the controls gone after their 3 s and back on a tap, paused, scrubbed to the middle, turned sideways (the picture the screen's height, the controls there), left by its button with the page's playhead where it was left, and by a swipe down | `TimelineLayoutCrawl.testFullScreen` |
| Copy look in one tap from a version's menu, then Paste beside Undo saying what it takes | `LookToolsCrawl.testCopyInOneTapPastesFromTheTopBar` |
| Remove from Recent in the selection bar asks a second tap (not given); a photo opened from Recent steps to the next and back | `SelectionCrawl.testRemoveAsksAgainAndThePhotosNeighbours` |
| "N faces found." under the credits of your server's masks | `ServerMasksCrawl.testEachPersonHasAMaskOfTheirOwn` |
| Each person's own mask (the server's S-26), with the stand-in server's `people`: `person-1` and `person-2` read, People offering Subject, Person 1, Person 2 in that order, "each person" credited, a layer named "Person 2" | `ServerMasksCrawl.testEachPersonHasAMaskOfTheirOwn` (a photo given) |

Still reached only at random, by the stress test: Takes' Develop, Play, Delete and Free up space (the stand-in
library has no take of the camera's); a clip's Clear the grade; Merge photos' cut seams; in the photo editor, Name
this version, Copy as new, Export's Revert, the negative, retouch, the film stocks' help. Not reached without a
server: Open from your server, the + menu's server clips, the sheets for a timeline changed on two devices, Export
on your server (the tests with `--server` and the stand-in server reach some: docs/CRAWL.md). Not reached on a
simulator: a real camera, a drive on the port, the phone's own limit on memory, heat.

### The bugs found

Each is a test in `Regress.swift`, seen to fail with its fix taken out and to pass with it in.

| What a person saw | Why | The fix | The test |
|---|---|---|---|
| A box's choice on the timeline was let go by the first change made to it: a group moved once had to be boxed again (docs/VIDEO-EDITOR.md, "The box": a tap lets it go, nothing else). And every change was laid out twice. | The page takes a library's timeline that differs from its own for a change come in from another device. A save stamps the timeline with its time, so after each of its own saves the page's copy differed, and the page took its own change in as a stranger's. | `VideoModel.keep()`: the page's copy takes the library's stamp after a save. | `testTheBoxStaysAfterAMove` |
| After Undo, Redo, a version opened or later versions deleted, the bin removed clips nobody had chosen, and could stop the app. (Hidden until the bug above was fixed: the choice was let go a moment after every change.) | What a box chose is kept as places in the timeline's lists, and those had become another timeline's. | `VideoModel.chooseNothing()` in each of them; the places checked before a removal. | `testTheBoxAfterRedo` |
| Export pressed twice at once: two exports of one film under one name, and "Can’t do that" with AVFoundation's "Cannot Save … The requested file name is already in use". | `export()` was entered twice before either had said an export was under way. | One export at a time. And, by reading only: progress that comes in after the end is let go (it could leave the page saying "Exporting" for good). | `testExportPressedTwice` |
| In Photos' Recent, a tap on the photo beside a panorama did nothing; VoiceOver's frame of the panorama's tile ran over its neighbour and off the screen. | A tile's picture fills its box and is cut to it for the eye, not for a touch: a wide picture lay, unseen, over the next tile. | The picture takes no touch and is not part of the tile's frame; the box does and is. The same where the same picture is drawn: your server's photos and clips, a clip's card (an upright clip's picture is far taller than its card). | `testATileBesideAWidePhoto` |
| Each time a clip was graded, the frame it was graded on appeared among the photos of Recent (the owner, 2026-12-18). | The frame was opened as a photo shared from another app is, which Recent lists. | A clip's frame is opened without a place in Recent (`EditorModel.receive`, `recent: false`). | `testAGradedClipsFrameIsNotInRecent` |
| Sideways, the timeline's picture was gone (the owner, 2026-12-19). | The page was one column: a phone's height left the picture none. | Sideways, the picture beside the rest, half and half (`VideoEditorView.body`). | `testThePictureSideways` |
| The photo editor's panel went back to its first height each time the app was opened anew (the owner, 2026-12-19). | Its height was the page's state only. | Kept in the settings (`toolSheetShare`). | `testThePanelKeepsItsHeight` |
| A NEF on the server whose edit had the server's lensfun correction: Edit without it left the panel up, and every edit after going back to the original was merged as another device's (the owner, 2026-12-19). | The recipe kept the correction, and the next save wrote it back; a version opened on the phone wasn't current on the server, so its saves named a stale base. | Edit without takes the parts out of the recipe too (`ServerEdit.recipe(_:without:)`); a server photo's versions are opened, named and deleted on the server (docs/PEER.md P-16). | `ServerPhotoCrawl`, against the stand-in server, which now merges a stale save and answers a save after 1.5 s; `editWithoutHoldsAfterTheSave` |

Found and left, for the owner or for another day:

- The page takes a timeline changed on another device "unless a trim is under way here", its comment says; nothing
  in it waits for the trim to end. A change from your server during a trim would replace the timeline under the
  finger. It needs a server to show, and what should happen then is a choice.
- An export that fails shows AVFoundation's whole error, domain and code included, under "Can’t do that".
- The camera's last shot and a picture on the timeline are drawn the same way as Recent's tiles were (filled, then
  cut for the eye). Whether a touch beside them goes astray was not looked into, and neither was changed.

