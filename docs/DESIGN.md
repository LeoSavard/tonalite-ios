# Design

*Tonalité for iPhone. Decisions are dated; change them here first, then in code.*

## Goals

1. A RAW editor for iPhone, released to the public on the App Store.
2. Every pixel and every model runs on the phone: Metal on the GPU, Vision and Core ML on the Neural Engine.
3. Built from Apple's frameworks and our own code. Third-party code only under plainly permissive licences
   (CLAUDE.md, "Licensing").
4. Edits are non-destructive and live in the user's Photos library.

## Decisions (2026-12-07)

| Topic | Decision | Why |
|---|---|---|
| Minimum OS | iOS 26 | Newest SwiftUI and design language with no fallback code; iPhone 11 (A13) and newer. |
| Language and UI | Swift 6, strict concurrency; SwiftUI | The platform's current idiom. Data races are compile errors. |
| Look | Tonalité's style guide (tonality-editor, docs/STYLE.md), in SwiftUI | The owner's choice (2026-12-07): the two editors look and behave alike. The same layout on a phone (top bar, photo on mid-grey, the open group's sheet, the tool strip), the same neutral greys and one blue, the same thumb-first slider (no jump, detent, finer as the finger rises, hold for fine mode, double tap resets). Native where the platform does better: haptics at the detent, Photos' own permission and pickers. The system typeface, since IBM Plex's licence (OFL) is not one this app takes. |
| Licence | Apache-2.0, public repository | Same as Tonalité; patent grant; compatible with the App Store. |
| RAW decode | Core Image `CIRAWFilter` | Apple's decoder, shipped with the OS: Apple ProRAW and the camera list Apple maintains, no licence obligations. It returns linear, scene-referred data when its look is turned off (`boostAmount = 0`, no default tone curve). A decoder of our own (DNG first, from the public spec) only if we need control `CIRAWFilter` doesn't give. LibRaw is out: LGPL/CDDL. |
| Rendering | Metal compute, written in Metal Shading Language | No translation layer. Half-float (`rgba16Float`) textures in linear Rec. 2020; an `MTKView` with extended dynamic range, so highlights use the iPhone's HDR screen. |
| Neural | Vision first, Core ML second | Vision's subject, person and sky masks, faces and saliency run on the Neural Engine with no model to ship. Core ML for anything else, with permissively licensed weights only. Depth from the photo's own depth data (Portrait mode) before any model. |
| Edits | PhotoKit adjustment data | Edits are saved in the Photos library as our recipe (`PHAdjustmentData`) plus a rendered image. Apple Photos shows the result and can revert it; reopening in our app restores the full recipe. The Files app is a second source of photos. |
| Inspecting | Tonalité's histogram, clipping marks and loupe, on the device | The histogram counts the developed photo as the screen shows it, on the GPU, after each draw. The loupe decodes only a square of the file at full resolution (Core Image), developed with the same recipe. |
| Match the camera | Ported from Tonalité, compared at 240 pixels on the GPU | The camera's rendering is the JPEG embedded in the RAW when it has the RAW's proportions, else Apple's default rendering. Two additions to Tonalité's search: it also tries the photo's own spot on the tone pad (a new photo's 50, 25 is off its grid), and a fit that ends further away than it began changes nothing. A DNG saved by Lightroom embeds Lightroom's rendering, not the camera's. |
| Saving | In the app, at Tonalité's pace; Photos on export | The owner's choice (2026-12-07): edits live in the app and save themselves as the web editor does: a draft 500 ms after a change, a checkpoint 4 s after a gesture ends, a save when the app leaves the screen. Each photo's history is a tree with Tonalité's rules (`History`): a checkpoint folds into the current step while it is under three minutes old and adjusts a setting the step already did; editing from an older version branches; past 300 versions the plainest are squashed. Save to Photos renders and stores the current version in the library (as above), and that version is kept for good. An edit Photos holds that the history lacks (another device's) becomes the current version on opening. |
| Recipe | A versioned `Codable` struct | Small (it is stored in the library for every edited photo), with a process version so an old edit keeps rendering the same. |
| Export | ImageIO | HEIC, JPEG, 10-bit HEIF, TIFF and DNG, with the original's metadata carried over. |
| Code layout | One app target; the engine in local Swift packages (`Packages/TonaliteKit`) | Engine modules build and test with `swift test`, without the app. The app target holds only UI and wiring. |
| Releases and CI | GitHub Actions for major releases only; everyday CI on the owner's Linux machine (docs/CI.md) | The developer's Mac is not trusted to produce release binaries; GitHub minutes are kept for releases. |

## The pipeline

```mermaid
flowchart LR
  photos["Photos library<br/>or Files"] --> decode["CIRAWFilter<br/>linear, Rec. 2020"]
  decode --> develop["Metal develop<br/>exposure, white balance,<br/>tone, colour, detail"]
  neural["Vision / Core ML<br/>masks, depth"] --> develop
  develop --> screen["MTKView<br/>HDR screen"]
  develop --> save["PhotoKit<br/>recipe + rendered HEIC"]
  develop --> export["ImageIO<br/>export"]
```

- While editing, the develop chain runs on a screen-sized proxy, so each slider change renders within a frame.
  Full resolution is rendered in tiles, for zoom and export, to stay inside iOS's per-app memory limit.
- Every develop step has a reference implementation in Swift, in `TonaliteKit`, which the tests compare the Metal
  kernel against (mean ΔE2000 ≤ 0.5, as in Tonalité). The reference is the specification; the kernel is fast.

## Modules of `TonaliteKit`

| Module | Holds | State |
|---|---|---|
| `ColorScience` | Colour spaces from their primaries, chromatic adaptation, white balance (temperature and tint), CIELAB, CIEDE2000 | Started |
| `Develop` | The recipe (`EditRecipe`, process 1), and the Swift reference of each develop step | Started: exposure, white balance, tone, saturation |
| `Render` | Metal kernels, the render graph, the photo view (`PhotoRenderer`, extended dynamic range) | Started: colour matrix, develop, display |
| `Decode` | Files to linear Rec. 2020 textures: `CIRAWFilter` with its look off, other formats with their HDR gain map; the as-shot white | Started |
| `Export` | The full-size render: an SDR HEIC with an HDR gain map, the original's metadata kept | Started |
| `Evidence` | Signed, checkable results of Mac-only tests (docs/CI.md) | Started |
| `Library` | PhotoKit: access, a photo's original (its RAW first), saving an edit (adjustment data and render), reverting | Started |
| `Match` | Match the camera (Tonalité's): a RAW's look fitted to the camera's rendering with the editor's own controls; plain arithmetic, the renders handed in | Started |
| `History` | Each photo's edit history (a tree of versions, Tonalité's folding rules, summaries) and the app's store of it (a JSON file per photo in Application Support) | Started |
| `Neural` | Vision requests and Core ML models, producing masks as textures | Not started |

## Milestones

1. **Foundation**: repository, rules, `ColorScience` with tests, CI on the Beelink (docs/CI.md).
2. **See a photo**: pick a photo from the library, decode it with `CIRAWFilter`, show it linear on the HDR screen.
3. **First edit**: exposure, white balance, tone and saturation in Metal; save to Photos; revert; reopen.
4. **Export**, through ImageIO.
5. **Masks**: Vision's subject, person and sky masks, and local adjustments through them.
6. **Detail and lens**: sharpening, noise reduction, the lens corrections stored in the file.
7. **TestFlight**: signed builds from CI.

## Process 1, the first develop step

Tonalité's own develop math (tonality-editor: crates/color, shaders/develop, DESIGN.md §7), ported to plain Swift
(`Develop.swift`, `Tone.swift`, `Colour.swift`) and mirrored per pixel in `Develop.metal`; the Mac's evidence holds the
two together for a RAW at SDR, a RAW on an HDR screen and a developed file. The recipe stores Tonalité's slider units.
In order, in linear Rec. 2020: white balance and exposure; the light (Highlights, Shadows and Contrast on luminance in
stops from grey); for a RAW, the mixer's bands and Vibrance on the scene in J, M, h and gamut compression (ACES RGC);
the tone map (a RAW's base curve from Blacks and Whites, with a logistic toe and a shoulder; a developed file's levels)
and the user's curve, luminance scaled so hue is kept; the tone pad (X: per-channel blend with hue held; Y: bright
colours toward white); Saturation in OKLab; for a developed file the mixer in OKLab and Vibrance; colour grading; out
to Display P3, colour beyond it met at constant lightness and hue (a RAW) or clipped.

What is not Tonalité's: on an HDR screen (headroom H over SDR white) the shoulder reaches H, its white point moves up
log2(H) stops, the user's curve continues past 1 at slope 1, and a developed file keeps what it holds above white.
At H = 1 it is exactly Tonalité's rendering. This, and the export's HDR headroom (two stops), are **placeholders**
until the owner chooses by eye from an A/B on real photos. Not yet ported: Highlights by region (it needs the
local-contrast map), Texture, Clarity, Dehaze, masks, black and white, film, lens corrections; Tonalité's baseline
exposure for RAWs (1.15 EV) is not applied yet, pending a look at CIRAWFilter's own baseline on the device. A changed
curve is a new process number: saved edits keep rendering with the process they name.

Saving renders the full image in one piece for now (three half-float copies of it: about 1.2 GB for 48 MP). Tiled
rendering, as planned above, replaces this if the iPhone's memory limit is reached.

## Open questions for the owner

- The app's public name and bundle identifier (placeholder: `com.leosavard.tonalite`).
