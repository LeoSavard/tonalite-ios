# Design

*Tonalité for iPhone. Decisions are dated; change them here first, then in code.*

*Planned and decided 2026-12-12: this app and Tonalité NLE's iPhone app become one app, Tonalité, with one server
([ONE-APP.md](ONE-APP.md)). The decisions below change as its steps land.*

## Goals

1. A RAW editor for iPhone, released to the public on the App Store.
2. Every pixel and every model runs on the phone by default: Metal on the GPU, Vision and Core ML on the Neural Engine.
   The user's own Tonalité server can take heavy work, if they pair one ("Your own server").
3. Built from Apple's frameworks and our own code. Third-party code only under plainly permissive licences
   (CLAUDE.md, "Licensing").
4. Edits are non-destructive and live in the user's Photos library.

## Decisions (2026-12-07)

*The interface the web and the phone share (the owner, 2026-12-16: one doc in tonality-editor, linked from here, not
copied): tonality-editor's docs/UI.md, with its sources and the points still open for the owner. What is the phone's
alone (the camera, its gestures) stays in this repository's docs, pointing back to it.*

| Topic | Decision | Why |
|---|---|---|
| Minimum OS | iOS 26 | Newest SwiftUI and design language with no fallback code; iPhone 11 (A13) and newer. |
| Language and UI | Swift 6, strict concurrency; SwiftUI | The platform's current idiom. Data races are compile errors. |
| Look | Tonalité's style guide (tonality-editor, docs/STYLE.md), in SwiftUI | The owner's choice (2026-12-07): the two editors look and behave alike. The same layout on a phone (top bar, photo on mid-grey, the open group's sheet, the tool strip), the same neutral greys and one blue, the same thumb-first slider (no jump, detent, finer as the finger rises, hold for fine mode, double tap resets). Native where the platform does better: haptics at the detent, Photos' own permission and pickers. The system typeface, since IBM Plex's licence (OFL) is not one this app takes. |
| The port | A translation of Tonalité's web editor, file by file (docs/PORT.md) | The owner's choice (2026-12-07): "a translation to iOS rather than a different project to maintain". The same screens, words, defaults and rules as the web editor on a phone: Home (since 2026-12-13 two zones, Photos with Recent and Videos with the timelines and clips), Settings, the Glossary, the top bar, the column on the photo, the tool sheet and strip, the View and Export sheets. The platform only where the web has a stand-in for it. |
| Licence | Apache-2.0, public repository | Same as Tonalité; patent grant; compatible with the App Store. |
| RAW decode | Core Image `CIRAWFilter` | Apple's decoder, shipped with the OS: Apple ProRAW and the camera list Apple maintains, no licence obligations. It returns linear, scene-referred data when its look is turned off (`boostAmount = 0`, no default tone curve). A decoder of our own (DNG first, from the public spec) only if we need control `CIRAWFilter` doesn't give. LibRaw is out: LGPL/CDDL. |
| ProRAW's own tone map | On or off, saved with each photo (`EditRecipe.cameraToneMap`), on for a new one; the switch heads Light | The owner's choices: "I would say on" after the A/B (2026-12-08), then "an On/Off setting saved by photo, with the default being On" (2026-12-08), as the web editor's Light offers it (`EditParams::camera_tone_map`). Apple's ProRAW carries a local tone map (DNG's ProfileGainTableMap) that Photos applies: without it a backlit ProRAW is far darker than in Photos (the owner's report, 2026-12-07: median 0.04 against Photos' 0.25). It is applied in the linear light before the develop (`CIRAWFilter`'s `localToneMapAmount`); saving, exporting, the loupe and Match the camera follow the photo's switch (the loupe as the picture on screen was decoded: a server photo's, whose picture is the server's proxy, never has it). **The server applies no tone map yet** (process 12; the branch below): a ProRAW with the switch On does not render as the server renders it, 0.5 to 3.1 stops apart on the owner's photos (mean ΔE2000 3 to 26; "A ProRAW, phone and server"); Off, it does (mean ΔE2000 under 0.8). Asked of the server in docs/PEER.md P-33; the default stays the owner's (On) until they say otherwise. A photo opens decoded as its edit says (read before the file is decoded); turning the switch, Undo or a version over it decodes the photo again. An edit stored before the switch has none and opens On, as the phone's single setting showed it (on by default). With it, Tonalité's default rendering comes within ΔE 2.6 of the camera's (1.6 after Match the camera), against 19.0 and 9.2 without. The web editor reads the same map from the DNG, from the DNG 1.6 specification (tonality-editor, branch `profile-gain-table-map`, not merged), and both apply it as the specification says ("The decode, as the server's", below); there an edit made before its process version 13 stays Off, as the server showed it then. |
| The decode | As Tonalité's server decodes ("The decode, as the server's", below) | The owner's request (2026-12-08): "I want the phone and server to develop the image in the same way." Core Image's own settings for a RAW (its per-camera baseline exposure, its shadow bias, its lens corrections, its extended dynamic range for Apple's files) are set to what the server does. |
| Rendering | Metal compute, written in Metal Shading Language | No translation layer. Half-float (`rgba16Float`) textures: the decoded photo in linear Rec. 2020, the developed picture in the display's linear space (Display P3 on screen; the file's on export; Rec. 2020 for a graded video frame, which was held to Display P3 before and to the container's gamut now, as the server's `worker/src/timeline.rs` grades), as the server's develop leaves it (2026-12-26); the camera's rendering beside the edit, undeveloped Rec. 2020, is taken to the screen's space by Present alone (`PresentSource`); an `MTKView` with extended dynamic range, so highlights use the iPhone's HDR screen. |
| Neural | Vision first, Core ML second | Vision's subject and person masks, faces and saliency run on the Neural Engine with no model to ship. Vision has no sky (or any scene) segmentation: an iPhone photo's own mattes (sky, skin, hair, teeth, glasses, Portrait), which Core Image reads from the file, come first; other cameras' sky comes from the user's server, or later a permissive model. Core ML for anything else, with permissively licensed weights only. Depth from the photo's own depth data (Portrait mode) before any model. |
| Edits | PhotoKit adjustment data | Edits are saved in the Photos library as our recipe (`PHAdjustmentData`) plus a rendered image. Apple Photos shows the result and can revert it; reopening in our app restores the full recipe. The Files app is a second source of photos. |
| Photos from other apps | The share sheet: Tonalité is an editor for images and RAW files; a shared file is kept by its content's hash | The owner's ask (2026-12-08): "edit images from the share menu in Immich", which may give the outgoing file the wrong extension but usually delivers the RAW. The app declares itself an `Alternate` editor for `public.image` and `public.camera-raw-image`, so it is offered in Immich's share menu, Files and Mail; iOS copies the file into the app (`ReceivedFiles`). Its type is read from its content (ImageIO), never its name: Apple's decoders read a ProRAW named `.JPG`, or with no extension, as the RAW it is. It is kept in Application Support under a hash of its content (`shared:<hash>`), so the same photo shared again continues its edit and its history; its name gets the extension that matches. It is listed in Recent, and the twelve most recent shared files are kept (a RAW can be 100 MB): older ones leave Recent and their files go, their edits stay. It isn't in the library, so Save into Photos doesn't apply: Export makes the photo of it. The web editor's stand-in is opening a file from a folder or from Immich. A share extension was not chosen: it can't open the app, and its memory limit is too small for a RAW. A look's `.cube` file comes the same way (2026-12-16): the app declares a type for the extension, which no system type names, as a viewer of it; it goes into the LUTs and the photo open stays open, with a word on where to choose it. |
| Inspecting | Tonalité's histogram, clipping marks and loupe, on the device | The histogram counts the developed photo as the screen shows it, on the GPU, after each draw. The loupe decodes only a square of the file at full resolution (Core Image), developed with the same recipe. Its square (the owner, 2026-12-21: the loupe was "very large and kind of in the way"; `LoupeOverlay.side`, `corner`) is 30 % of the photo area's width, at most 150 points (it was 45 % and 220, as the web's phone layout still is: docs/PEER.md P-32). It is kept off what it looks at: in the empty band above or below a letterboxed picture where there is one (the larger band, the square made smaller to fit it down to 70 % of its side), else at the top left, moved to the top right, beside the column of buttons and under the histogram when it is shown, when the mark is under the top left square. It is placed by where the loupe looks once the finger lifts, so it doesn't jump while a finger moves the mark; a tap can't land under it (the tap hits the square), a drag at fit can. A server photo's loupe reads the server's mosaic its picture was developed from, or the photo's original brought from the server where it has no mosaic ("A server photo's picture": The loupe). |
| Match the camera | Ported from Tonalité, compared at 240 pixels on the GPU | The camera's rendering is the JPEG embedded in the RAW when it has the RAW's proportions, else Apple's default rendering. Two additions to Tonalité's search: it also tries the photo's own spot on the tone pad (a new photo's 50, 25 is off its grid), and a fit that ends further away than it began changes nothing. A DNG saved by Lightroom embeds Lightroom's rendering, not the camera's. |
| Saving | In the app, at Tonalité's pace; Photos on export | The owner's choice (2026-12-07): edits live in the app and save themselves as the web editor does: a draft 500 ms after a change, a checkpoint 4 s after a gesture ends, a save when the app leaves the screen. Each photo's history is a tree with Tonalité's rules (`History`): a checkpoint folds into the current step while it is under three minutes old and adjusts a setting the step already did; editing from an older version branches; past 300 versions the plainest are squashed. Save to Photos renders and stores the current version in the library (as above), and that version is kept for good. An edit Photos holds that the history lacks (another device's) becomes the current version on opening. When the app comes back to the screen and Photos' edit has changed (reverted in Photos, or edited elsewhere), that becomes the current version, with a notice. |
| Recipe | A versioned `Codable` struct | Small (it is stored in the library for every edited photo), with a process version so an old edit keeps rendering the same. |
| Export | Tonalité's Export sheet, written with ImageIO | As the web editor's: JPEG (quality 60–100) or a 16-bit TIFF, at full size or a long edge of 4096, 2048 or 1024 pixels, in sRGB, Display P3 or Rec.2020, with the original's metadata carried over. In one step, as the web's: the file is made and handed to where Save to says, Photos (a photo of its own, beside the original) or the share sheet. Export is in the sheet's top bar and the sheet opens at full height (the owner's report, 2026-12-08). The choices are remembered, except the colour, which starts from Settings' output space. HEIC with an HDR gain map and DNG come later. |
| Code layout | One app target; the engine in local Swift packages (`Packages/TonaliteKit`) | Engine modules build and test with `swift test`, without the app. The app target holds only UI and wiring. |
| Your own server | Optional; helper mode first; paired with a device token | The owner's choice (2026-12-07). The app is complete without one. Heavy work (model masks, full-resolution export, batches, merges) can go to the user's own Tonalité server. A device token, not Tailscale alone, so a phone can reach a server behind the user's own domain. Details below. |
| The owner's notes from the iPhone (2026-12-08) | Out-of-gamut colour starts at Clip; View splits the edit against the version compared and shows the camera's rendering beside it; press and hold the photo for the version compared; History drawn as a tree; From Photos and From Files; the hand also sets the side of the tools on its side; a vertical swipe over the sliders scrolls; fine mode ends at a touch elsewhere; the tone pad takes typed numbers and has a fine mode; colour film | Each the owner's note, made on the web editor too where it has the same screen (tonality-editor branch `owner-notes-2026-12-08`). Out-of-gamut colour at Clip: a new photo's recipe has 0; a recipe stored before, which always named it, keeps what it named, and one that names none was made when 100 was the start. The split shows the version compared on the left of a line that drags, the edit on the right, both the same recipe's renderer passes on one screen (`PhotoRenderer.split`, the present kernel's column span). The camera's rendering is the JPEG the RAW embeds, or Apple's default rendering, in a pane beside the edit at the same zoom and position, decoded once per photo at the screen's size (`ImageDecoder.cameraTexture`). The tone pad's fine mode shows a fifth of the pad around its marker with a line per step; the web's pad has none yet. Colour film is the server's per-channel rendering (below). |
| Releases and CI | GitHub Actions for releases only (a tag `vX.Y.Z`); everyday CI on the owner's Linux machine (docs/CI.md) | The developer's Mac is not trusted to produce release binaries; GitHub minutes are kept for releases. |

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
| `Develop` | The recipe (`EditRecipe`, process 2), and the Swift reference of each develop step | Started: exposure, white balance, tone (Highlights by region's map, `LocalMap`), saturation |
| `Render` | Metal kernels, the render graph, the photo view (`PhotoRenderer`, extended dynamic range) | Started: colour matrix, develop and its region map, display |
| `Decode` | Files to linear Rec. 2020 textures: `CIRAWFilter` with its look off, other formats with their HDR gain map; the as-shot white. Photos shared from other apps, read by content and kept by hash (`ReceivedFiles`) | Started |
| `Export` | The full-size render: an SDR HEIC with an HDR gain map, the original's metadata kept | Started |
| `Evidence` | Signed, checkable results of Mac-only tests (docs/CI.md) | Started |
| `Library` | PhotoKit: access, a photo's original (its RAW first), saving an edit (adjustment data and render), reverting | Started |
| `Match` | Match the camera (Tonalité's): a RAW's look fitted to the camera's rendering with the editor's own controls; plain arithmetic, the renders handed in | Started |
| `History` | Each photo's edit history (a tree of versions, Tonalité's folding rules, summaries) and the app's store of it (a JSON file per photo in Application Support) | Started |
| `Masks` | The Swift reference of each mask step: the sky's edge (`SkyMatte`, on the GPU `SkyMatteKernel`). The mask layers themselves (brush, gradients, colour range, and what a layer adds) are in `Develop` (`Masks.swift`), which the develop step takes | Started: the sky's edge |
| `Neural` | Vision requests and Core ML models, producing masks as textures | Not started (Vision's subject mask is in `Decode` for now) |
| `Server` | The user's own Tonalité server: the pairing link, pairing, capabilities, unpairing, and footage (a take's files into the server's videos folder, piece by piece, checked by SHA-256; `FootageQueue`) (plain Foundation, tested on Linux with a stand-in `URLProtocol`) | Started: pairing, footage |
| `Still` | Photo mode's files: the sensor's mosaic as a DNG with the LiDAR's depth inside (`MosaicDNG`, `TIFF`), a shot's description (`Shot`), the frames into a shot's folder (`ShotWriter`), and a made-up chart for where there is no camera (`TestChart`) (plain Swift, tested on Linux; Core Image reads the DNG in the tests on the Mac) | Started: docs/PHOTO-MODE.md |
| `Cut` | The video editor's projects, as Tonalité NLE's web editor keeps them (`project.rs`'s JSON and checks); each clip's own edit (`ClipEdit`: its grade, a recipe of the photo editor; its sound's level; its steadying, by shifts measured on the picture or by the phone's motion beside a take, `MotionSteadying`) (plain Swift, tested on Linux) | Started: docs/VIDEO-EDITOR.md |
| `Stitch` | Panoramas and merges: each frame developed by the editor's ingest (`Picture`), placed by the phone's motion or by their pictures alone (`Align`), the same things found in two frames (`Match`), the frames, their lens's distortion and each frame's warp fitted together (`Lens`, `Adjust`), exposures, fall-off and smoothed tones (`Photometric`), seams cut where frames agree (`Seams`, `MaxFlow`), the render into a linear DNG (`Stitcher`, `Merge`) (plain Swift, tested on Linux) | Started: docs/PANORAMA.md |
| `MultiFrame` | Merges of frames of one view, Tonalité's `crates/merge` translated: homography alignment (`Align`), the HDR merge of a bracket (`HDR`, `Bracket`), the focus stack (`Focus`, `Blend`, `FocusStack`), each one linear DNG; a photo is a value that can be read (`Photo`) (plain Swift, tested on Linux) | Started: docs/MERGES.md |
| `PhotoMerge` | Photos taken before, from any camera, read as the editor decodes them and merged: a panorama or a paper print from close-ups by `Stitch`, a bracket or a focus stack by `MultiFrame` | Started: docs/PANORAMA.md, "From photos taken before"; docs/MERGES.md; docs/PRINT.md |
| `RawDecode` | A RAW file to the linear picture, as the server does it: the unpack of a mosaic from the file (`Unpack`: TIFF, lossless JPEG, DNG, an uncompressed NEF, each format a plug-in, with the cameras' entries made from Adobe's DNGs, one file a camera; written from the specifications alone, docs/CLEAN-ROOM.md) and the server's ingest in plain Swift (`Ingest`, `IngestPasses`, `Levels`, `Picture`), the reference `RawIngest`'s `MosaicIngest` is held to. Plain Swift, tested on Linux | Started: DNG mosaics ("The RAW decode, the server's") |
| `Capture`, `Video`, `MetalKernels`, `RawIngest` | The camera, from Tonalité NLE's NLEKit: the recorder (the sensor's mosaic during a take, in a `.mosaic` file named by when the take began), photo mode's camera (`StillCamera`), its screen and controls, the develop after a take; movies; the kernels translated from Tonalité's WGSL; the RAW frame's develop | Imported (docs/ONE-APP.md); in the app since step 6 ("The camera", below) |

## The camera

The phone's own: the web editor has no camera (docs/ONE-APP.md). The button at the bottom right of Recent opens it in
the mode last used; holding it chooses Photo or Video (`Camera.swift`). Video mode is Capture's camera screen, as
OpenGateLab had it: each time it opens, a run folder under the app's Documents (`Takes/run-<time>-camera-…`), a take
folder in it for each take, which the Files app shows (On My iPhone, Tonalité). Photo mode (`PhotoCamera.swift`;
docs/PHOTO-MODE.md) keeps one moment of the sensor's mosaic as a DNG with the LiDAR's depth inside, and with Three
cameras the ultra wide's and telephoto's frames beside it, in `Shots/shot-<time>/`; the last shot opens in the editor.
A guided panorama keeps each frame's mosaic in `Shots/pano-<time>/`, and Merge (Stitch) makes one linear DNG of a
panorama's frames or of three cameras' (docs/PANORAMA.md). Takes
(`TakesView.swift`) develops the takes on the phone (Capture's `DevelopView`, a continued processing task; the GPU in
the background only for a paid developer team, whose entitlement a personal team can't sign: `App/Signing.xcconfig`) and
sends them to the paired server, only when asked, into its videos folder by the path the server defines
(tonality-editor's `crates/api/src/footage.rs`), each take marked Phone; Sending, 40 %; Phone and server; Server. Each
take has a page: its files and where each is, Develop this take, Share and Save to Photos for what was developed, Send,
Free up space and Delete. Videos (`VideoEditor.swift`; docs/VIDEO-EDITOR.md) cuts what the phone developed into a
storyline, as Tonalité NLE's web editor does, and grades each clip with the photo editor: a still of the clip is edited
there, and the clip's frames go through the same develop (Export's `VideoGrade.swift`). Free up space is offered only once the server has checked the whole take, file by file, and
never happens by itself: it frees the phone's copies of what the server has, keeping the take's description (so it stays
listed) and what the phone developed. A send the person starts goes on when the app leaves the screen, as a continued
processing task whose progress iOS shows; a send the app starts by itself runs while the app is open. Sending by itself
is off until the person turns it on in Settings → Camera, and then follows its rule: on Wi-Fi (the default, the owner's
answer in tonality-nle's APP.md), on Wi-Fi with the phone on its charger, or on any network. Off Wi-Fi, a send the
person starts asks first. The queue keeps its place in Application Support, and the server says how much of each file it
has. Settings → Camera holds what a person sets (`CameraSettingsView.swift`); the lab's settings stay with the test app.
Held sideways, video mode's controls are a narrow column (164 points) against the edge of the hand's side (Settings →
Hand, as the editor's tools), its eight controls two by two as small chips (the name over the value), the line between
takes, then the way back and Monitor beside the record button on the edge; the sound's level stands at the end of the
screen opposite the controls (the owner, 2026-12-28; it was between the column and the picture): beside the Dynamic Island with
the phone's top at that end, near the phone's foot turned the other way; and the picture takes the whole height and the rest of the width (the owner, 2026-12-23: "make the side
controls of the video camera stick to the side of the screen using less space"; on an iPhone 17 Pro the picture went
from 452 × 323 to 511 × 366 points). Upright is as it was.
The simulator has no camera: there, video mode is a stand-in camera that plays a recorded take (docs/CRAWL.md). The app
target turns on Swift's member import visibility: Capture's style has the same names as the app's (`Style.swift`), and
only the files that import Capture see its.

**The camera's kernels** (`MetalKernels/Kernels.swift`) are compiled on the device from their Metal source, when first
used or ahead by `prepare`. A kernel that cannot be built there (its source does not compile, its function is missing,
the GPU refuses its pipeline) is an error, never a crash (2026-12-22, redoing PR #8): `prepare` throws it
(`KernelFailure`, which says the kernel and why), `dispatch` encodes nothing for it and keeps it (`firstFailure`), and
it is logged once (`os.Logger`, category `kernels`). Whoever commits a command buffer calls `check` first, so a
frame missing a pass is never committed as if whole: the recorder drops the frame (`noKernel`), says why once and
writes a `kernel` event; a take's develop stops with the error and the take says it failed, as for any other error; the
editor's RAW decode (`MosaicIngest`, which prepares its kernels before encoding) throws, and the photo is decoded by
Core Image instead. A failed kernel is not compiled again at each frame: asked for again, it throws the same failure.
A binding of a kind the runner does not know is refused when the kernel is built. A missing `kernels.json` stays a
programmer's error (the bundle is broken), as do uniforms, textures or buffers of the wrong type or count in the Swift
that dispatches.

Each kernel's GPU binary is kept between launches in a Metal binary archive (on a Mac only for now: in the iOS
simulator writing one aborts inside Metal, and it is untried on a phone; iOS keeps its own cache), one file a kernel, in the caches
(`Kernels.archiveRoot`: `tonalite-kernels/<program>/<key>/<kernel>-<hash>.metallib`). The key is a hash of the OS
version, the GPU's name and the app's version and build: another key's folder is removed when the kernels are first
made. The file's hash is of the kernel's source and the compile options, so a changed kernel is a binary not found,
never a stale one. A file missing (the caches emptied), damaged or of another GPU is compiled from the source again and
rewritten; a file is written under another name and renamed, so a launch never reads half of one. Metal's front end
still reads the source: the archive saves the back end's work. The `compile` events say which (`archived`).
Measured on the Intel Mac (AMD Radeon Pro 5500M, 57 kernels, 2026-12-22; `TONALITE_KERNEL_TIMES=1`, docs/TESTING.md):
nothing cached, 6.4–6.6 s (timed apart in another run, 5.5 s the front end and 3.3 s the back end of 8.8 s); with the system's own Metal
cache warm, 0.02 s; from the archive, 0.03 s. So the archive matters when the system's cache has not seen a kernel
(it is the system's, and may be emptied) and saves the back end's share then; the front end remains. Not measured
on a phone.

**The note on the first open** (the owner, 2026-12-23: "When the kernels compile on the phone, leave a small
message"). With the archive off on iOS, the editor's RAW decode compiles its kernels on the first RAW opened after an
install or an update of the app, when iOS's own cache is cold for this build, and that open is slow; every one after is
fast. So while that photo opens, under "Opening the photo", the editor says in small secondary text: "The first time
opening a photo is longer. It will be faster every time after." (`editor.firstOpenNote`; VoiceOver reads it). The
rule is Decode's `FirstOpenNote`: shown for a photo whose decode runs the kernels (a RAW by its content, or a server
photo developed from its mosaic; not a JPEG or HEIC, nor a server proxy), while this process has not made them yet
(`ImageDecoder.kernelsReady`), with a build not yet recorded; once a photo is shown with the kernels made, the build
(the stamp Settings shows: version, build number, commit) is kept in UserDefaults under `TonaliteFirstOpenSeen`, and
the note does not come back until the next build. A RAW that falls back to Core Image (a camera with no entry) shows
it and records nothing, as its decode compiled nothing. The camera's own kernels (photo and video modes) are another
instance and do not count.

## Milestones

1. **Foundation**: repository, rules, `ColorScience` with tests, CI on the Beelink (docs/CI.md).
2. **See a photo**: pick a photo from the library, decode it with `CIRAWFilter`, show it linear on the HDR screen.
3. **First edit**: exposure, white balance, tone and saturation in Metal; save to Photos; revert; reopen.
4. **Export**, through ImageIO.
5. **Masks**: Vision's subject and person masks, the photo's own mattes (sky, skin, hair: iPhone photos), brush and
   gradients, and local adjustments through them. Waits for the first run on the iPhone. The sky (decided
   2026-12-08): an iPhone photo's own matte, brought from a third of the photo's size to all of it by a colour guided
   filter with the photo as its guide, no steepening (the owner's choice by eye; built: "The sky's edge", below);
   other cameras' sky from the server's sky mask; a matte of professional quality (BiRefNet-HR) from a paired server.
   Built 2026-12-15: the layers, brush, gradients and a colour range, with the light and colour a layer adds
   (`Develop/Masks.swift`, `Masks.metal`, the Masks tool); Vision's subject and the photo's sky, skin and hair
   mattes as masks a layer can be on (`Decode/ModelMasks.swift`: Vision is called from the decoder, which holds the
   photo and the Core Image context, until the `Neural` module has more to hold); a layer's mask is in the picture
   before the lens correction and not yet moved through it.
6. **Detail and lens**: sharpening, noise reduction (built 2026-12-15: `Develop/Detail.swift`, `Detail.metal`), the
   lens corrections stored in the file (built 2026-12-15: `Develop/Lens.swift`, `Lens.metal`; a DNG's own opcodes,
   not the server's Sony, Fujifilm and lensfun tables); retouch spots (built 2026-12-15: `Develop/Retouch.swift`,
   `Retouch.metal`), first of all the passes.
7. **TestFlight**: signed builds from Xcode Cloud, on a tag alone (docs/TESTFLIGHT.md).

What the server has that the phone has not yet, on all three sides, and the order to build it: docs/PARITY.md.

## Your own server

*Decided 2026-12-07: optional, helper mode first, paired with device tokens. Built so far: pairing, on both sides
(2026-12-07); footage, a take's files into the server's videos folder (2026-12-13); a take developed on the server
and a clip rendered there through its edit, with the recipe's translation to the server's edit (2026-12-14,
`Server/EditTranslation.swift`); library mode's phone half, the server's photos browsed and edited from the phone
on their proxies (2026-12-14, the owner's ask; `ServerPhotos.swift`, `Decode/ProxyDecode.swift`). Next: the
server's routes for library mode, then masks from the server (claims, uploads, masks), then exports. The server's
side: tonality-editor's docs/DEVICES.md. Video work on the server, and the phone's heavy work with no route yet:
docs/SERVER-OFFLOAD.md; the whole of what is left: docs/PARITY.md.*

The app is complete on its own. A user who runs Tonalité (LeoSavard/tonality-editor) can pair it, and the app then
offers what only the server can do, as the web editor is already a client of that server.

**What goes to the server.** What the phone can't do, or does poorly. The model masks Vision lacks are first:
- the sky for any camera (the server's depth model and its skyline matting);
- hair-accurate edges;
- depth;
- skin, hair and clothes.

Then lens blur and haze by depth, full-resolution exports, batches ("this look on 200 frames, exported"), and
later merges (HDR, panorama, focus stack). The live preview, histogram, loupe, Vision masks and Match the camera
stay on the phone.

**Depth the phone records.** With Depth: LiDAR on, the camera records the scanner's maps beside each take
(`Capture/Depth.swift`: metres, with their times and the scanner's calibration), and Send carries them with the take
(`Server/Footage.swift`). The server reads them (tonality-editor's `tonality_video::depth`) and makes of a map the
nearness its depth module takes, so lens blur and haze by distance on a take can run there from the sensor's depth
rather than a model's, once the server's per-frame step exists (its docs/VIDEO.md).

**Helper mode, first.** The photo stays in the phone's library.
- **Uploads.** The app sends a photo's original once, named by the server's own key for a file (its SHA-1). If the
  server has the file already, the app proves it holds it too (a hash of the file and the server's random nonce),
  and nothing is uploaded. The server keeps uploads in its cache, never in its photo folders, and lets them
  expire.
- **Jobs.** The app asks for jobs on an upload: masks by name, or an export of an edit. Jobs report progress; the
  app fetches results when they are ready.
- **Results.** A mask comes back as a raster the app caches; the recipe stores only the mask's name, as both
  editors already do, so the edit stays small. An export comes back as a file, saved to the library as the
  rendered version.
- **The edit format.** The edit the server receives is Tonalité's own (`EditParams`), translated from the recipe.
  Process 2 is Tonalité's develop math, so what the phone has maps field for field. Fields the phone doesn't know
  are never dropped.
- **Values kept to their sliders' ranges** (2026-12-27; the server's S-75, the owner's 2.1 and 2.8 of 2026-12-22). The
  server keeps every edit it saves to its sliders' ranges and names what it kept (`clamped`). The phone's sliders end where
  the server's do, so only an edit from before, or a preset's file, can hold a value outside. A save so corrected becomes
  the edit here, said once, with no undo step (`EditorModel.took`); a preset's file and a grade are kept to the same ranges
  here (`Server/EditRanges.swift`, the server's table and its rule, held to `contract/server/edit-ranges.json`). An edit is
  never changed by being opened.
- **The process version written** (2026-12-22; the server's S-28 and S-30, "that should be a priority"). The phone
  writes `processVersion` 14 on every save (`ServerEdit.processVersion`): Blacks and Whites on the cameras' points
  (12), a ProRAW's own tone map on unless the edit says otherwise (13), Clarity calibrated to the common range (14,
  "Clarity, from process version 14" below). `cameraToneMap` is written where it is off, or the edit had it; an edit
  read at 12 without it reads Off, as the server resolves it, so it stays Off at 14. One exception, so the server never
  renders the phone's edit as something it isn't: an edit whose Clarity is the one from before 14 (the recipe's process
  2) and not 0 keeps the version it was read at, 13, or else 12. With Clarity at 0 the two Clarities are the same
  picture, and 14 is written. Read from the server, an edit before 14 with Clarity becomes a process 2 recipe, any
  other a process 3 one. The capabilities' `build.processVersion` says what a server writes (absent: 12;
  `Capabilities.writesOlderEdits`). The phone writes 14 to an older server too: such a server opens the edit
  read-only (its S-28), which keeps it as the phone made it rather than rendering it as something it isn't; updating
  the server is the remedy. Nothing tells the person yet.
- **Library mode** (*the phone's half built 2026-12-14*). With the server's `library` grant, Photos → From your
  server browses the server's roots and folders and its recent photos. A photo opened there is developed on the
  phone from the server's proxy — camera-native linear RGB, which `CameraColor` resolves to the working space as the
  server's packer does, so the phone's develop sees what the web's sees — and its history is the server's: read when
  opened, every checkpoint a versioned `PUT` (a stale base becomes a branch, never a lost edit), the history read
  back after each save so the server's folding and pruning show as they are. Nothing of it is kept on the phone but
  Recent's thumbnail. What a server photo lacks on the phone until the server offers it: Export (made on the server),
  the half-second draft, and History's labels and deletions sent up; the loupe and focus peaking read the server's
  mosaic or the photo's original since 2026-12-21 ("A server photo's picture": The loupe). Since 2026-12-21 a
  RAW is developed from the server's own mosaic where the server sends it ("A server photo's picture", below).

**Pairing and device tokens.** Tonalité has no sign-in of its own; today something in front of it (a login proxy,
Tailscale) decides who reaches it. A native app can't pass a browser login, and a phone shouldn't need Tailscale to
reach a server behind the user's own domain. So the server gets a `devices` module:
- **Making a code.** In the web editor, Settings → Connect a phone shows a QR code: the server's address and a
  one-time code (single use, ten minutes). Only someone who can already use the editor can make one.
- **The token.** The app trades the code for a device token: 256 random bits, shown to the device once and kept in
  its Keychain. The server keeps only the token's SHA-256, with the device's name and last use.
- **Revoking.** Settings lists the devices, and any one can be revoked.
- **Scope.** A token reaches only the device routes, all under one prefix (`/api/device/…`): capabilities,
  uploads, and jobs on its own uploads. It can't browse folders or open the library: library mode will be a scope
  the user grants a device separately.
- **Behind a domain.** The proxy keeps its login for everything else, and passes only requests to that prefix that
  carry a bearer token. Tonalité checks the token itself.
- **Hardening.** Failed attempts are rate-limited, uploads have a size limit, and HTTPS only. Uploaded files are
  parsed only once a device is known.
- **Without a domain**, the same token works over a tailnet.

**On the phone.**
- **Settings → Your server.** The server's address, this iPhone's name there, and the server's state (`Server`'s
  `capabilities`); check again, unpair (which removes it on the server too, `DELETE /api/device/self`). Wi-Fi only
  (on by default) and what it may send come with the first upload.
- **Pairing.** The editor's QR code holds a link, `tonalite://pair?server=…&code=…`: the iPhone's camera reads it and
  opens the app, which asks before it pairs ("Pair with photos.example.com?"), so a link alone never pairs. Or the
  address and code are typed in Settings → Your server. HTTPS only; plain HTTP to this machine in debug builds, for
  a development server. The token goes in the Keychain (`AfterFirstUnlockThisDeviceOnly`: never in a backup or iCloud
  Keychain); the address and the device's id in the app's settings. Code: `YourServer.swift`, `ServerSettings.swift`,
  and TonaliteKit's `Server`.
- **Offers follow the server.** The app offers a server feature only when the server's capabilities list its
  module ("Sky (from your server)").
- **Before anything goes, where it goes** (the owner, 2026-12-26: "Different servers will have different storage
  configurations, and the clients must respect them. I want this to be an information the phone app can obtain from the
  server once paired"; and 2026-12-28: shown "only when transferring files to the server to keep the page light […] the path
  for each type of file is shown before the confirmation step"; the server's S-72, its docs/DEVICES.md, "Where files go").
  Every send a person asks for (Takes, a take's page, a video's menu, a video still to send in Export on your server, a
  panorama) opens one sheet: what goes and how much, a word where the phone is not on Wi-Fi, and for each kind the server's
  own label and example, by the day of what goes, then Send or Cancel. The pages themselves, Settings among them, list no
  place. `GET /api/device/storage` is read as the sheet opens (its `ETag`; `304` while nothing changed). The app never
  renders the server's template, and files and names nothing by the answer: the server files. It is set on the web, in
  Settings → Storage. A server older than that has no place to show. What goes by itself (Settings → Camera) asks nothing.
  Code: `Server/WhereFilesGo.swift`, `YourServer.readWhereFilesGo`, `WhereFilesGoView.swift` (`ToSend`, `sendSheet`).
- **Background transfers.** Uploads and downloads use a background `URLSession`, so they go on while the app is
  suspended; a local notification says when a result is back. The server can't push: Apple's push service needs
  the app's own key.
- **Offline is the normal case.** Nothing waits on the server.

**Checks.** An evidence case holds the phone's develop of an edit to the server's develop of the same edit (Tonalité's
bounds: mean ΔE2000 ≤ 0.5, p99 ≤ 2). The models stay on the server and never ship in the app, so the app's rule on
weights is unchanged.

**Order.**
1. The server's `devices` module and the app's pairing.
2. Masks in helper mode.
3. Exports and batches.
4. Library mode.
5. Merges, once the server's editor has them.

## The develop step (processes 2 and 3)

Tonalité's own develop math (tonality-editor: crates/color, shaders/develop, DESIGN.md §7), ported to plain Swift
(`Develop.swift`, `Tone.swift`, `Colour.swift`) and mirrored per pixel in `Develop.metal`; the Mac's evidence holds
the two together for a RAW at SDR, a RAW on an HDR screen, a developed file and colour film, and for Highlights by
region on two images. The recipe stores Tonalité's slider units. In order, in linear Rec. 2020: white balance and
exposure; the light (Highlights, Shadows and Contrast on luminance in stops from grey, Highlights below zero by
region, below); for a RAW, the mixer's bands and Vibrance on the scene in J, M, h and gamut compression (ACES RGC);
the tone map (a RAW's base curve from Blacks and Whites, with a logistic toe and a shoulder; a developed file's
levels) and the user's curve, luminance scaled so hue is kept; the tone pad (X: per-channel blend with hue held; Y:
bright colours toward white); colour film, for a RAW (each channel through the base curve and the user's curve on its
own, after interlayer effects spread the channels apart in log exposure, mixed with the neutral rendering by its
amount: the server's `film_curve_in`); Saturation in OKLab; for a developed file the mixer in OKLab and Vibrance;
colour grading; black and white's print (below); out to Display P3, colour beyond it met at constant lightness and hue
(a RAW) or clipped.

**Black and white and grain** (the owner's direction, 2026-12-08: "start with Black and white, but the end goal is to
bring the entire Film module into the app"). Tonalité's own, translated (`Spectral`, `Developer`, `ProcessTones`,
`GrainNoise`), in the web's place in the order: after the light, the film's exposure replaces the colour — each
colour's spectrum, the Jakob–Hanika reflectance whose colour under D65 it is, lit by the scene's light (D65, CIE A, or
the white balance's temperature), through the filter and the film type's sensitivity, read from a 17³ table over the
colour cube that `Spectral.monoTable` makes on the CPU and the kernel reads from a buffer, blending its eight corners;
then the developer on that exposure: adjacency, away from the exposure around the pixel (Tonalité's density map: the
frame averaged down to at most 1,024 pixels, developed to the film's log exposure, blurred over the developer's reach;
made at each draw of an edit whose developer has it, and for the loupe from the whole photo, as the region map is),
development above the speed point and compensation above the knee; the colour look
and colour film give way; grain, in colour or not, on the exposure the tone map takes, from an integer hash placed on
the whole frame (the loupe's tile draws the frame's grain where it sits; the screen's picture, smaller, draws it
softer, as the web's preview does); and after the colour grading, a cyanotype's or tintype's own tones. The cube's
spectra (4,913 fits, about 3 s in a debug build) are fitted once, in the background at launch; the last table is kept,
since the develop step asks for it at every draw. Colour grading acts on black and white too (split toning), as on the
web. The evidence holds the kernel to the reference for a RAW (cyanotype, staining developer at N+1, grain) and a
developed file (blue-sensitive film under tungsten, tintype, grain), each a tile placed inside a 6,000-pixel frame,
and the density map with the compensating developer's adjacency on two images (its own map, and one averaged by four).

**Checked against the server's shaders (2026-12-08).** The same 763 linear Rec. 2020 colours (a grey ramp over 15
stops; 18 hues at three strengths over 9 stops, some beyond Display P3) developed by the server's WGSL (its develop
pass on the GPU, a camera whose RGB is Rec. 2020) and by `Develop.apply`, with 31 edits that move every control the
phone has: mean ΔE2000 0.01 and at most 0.07 for each, except Highlights below zero (0.13: the server's reads its
ramp from the pixel's surroundings, which the phone then didn't; ported since, below). Two differences were found and fixed here: tint ran the other way, three times as strong (a tint of
+40 turned the photo green where the server turns it magenta, ΔE 12), and a changed white kept its luminance where the
server keeps its green (ΔE 0.7 at 4000 K). Process 2 is the server's white balance (`WhiteBalance`: Krystek's locus,
tint / 3000 toward green; `rebalance` held on green); a process 1 recipe is read with its own white kept and becomes
process 2. The rest of process 1 is process 2's. Since 2026-12-26 (the owner's choice) the white balance of a photo
whose camera made the working image (the phone's own decode, a server's proxy) is the server's model itself
(`CameraColor.rebalance`: multipliers and matrix resolved at the chosen white, composed into the one uniform), and
`rebalance` stays for the files decoded without one (docs/PARITY.md, "Numerics"); the film negative's starting white
is picked by the same model (`DevelopParameters.white(neutralising:asShot:camera:)`), so the mean it makes grey comes out grey. Kept since 2026-12-22 and run on every machine: the `develop`
reference vectors hold `Develop.apply` to the server's pass over 528 colours and 62 edits, each read through the
phone's translation (docs/TESTING.md, "The whole develop"); their first run found a developed file's negative and a
layer's mixer rendered apart, fixed there.
The eyedropper (`Develop/WhitePick.swift`; the owner, 2026-12-26) is the web's: a tap on something grey, about nine points
of the screen of the photo as decoded averaged there, what the sensor clipped left out (`DecodedImage.clipped`), and the
temperature and tint that make it grey by the model that renders them; on a film negative, once inverted. Its button is on
the sheet's title line, and what to tap, or why a spot gave nothing, is said over the photo.

What is not Tonalité's: on an HDR screen (headroom H over SDR white) the shoulder reaches H, its white point moves up
log2(H) stops, the user's curve continues past 1 at slope 1, and a developed file keeps what it holds above white.
At H = 1 it is exactly Tonalité's rendering. This, and the export's HDR headroom (two stops), are **placeholders**
until the owner chooses by eye from an A/B on real photos. Not yet ported: the model masks (colour film stocks, halation and grain per dye layer are, below and in PORT.md). A changed curve is a new process number: saved edits keep rendering with the process they
name.

**Highlights by region** (the owner's decision, 2026-12-08: "apply the same process on the phone as the server";
tonality-editor DESIGN.md §7, "Light, by region"). Below zero, Highlights reads its ramp from the pixel's surroundings
rather than the pixel, in a line from not at all at 0 to wholly at −100, so a bright region comes down whole and keeps
its texture's contrast. The surroundings are the server's local-contrast map, clarity band (`LocalMap`, and
`LocalMap.metal` on the GPU): the decoded frame averaged down to at most 1,024 pixels on its long edge, a self-guided
filter of its log₂ luminance (radius 2.5 % of the long edge, ε 0.25), and a pixel's detail is its log luminance less
that base, bounded at 1.5 stops. The map depends on the photo, not the edit: each renderer makes it once, the first
time Highlights goes below zero; the loupe reads the screen's map, placed for its tile; export makes one from the
full-resolution decode, as the server's export does. As the server, every edit gets it, old ones included: no new
process number. One difference stays: the server's guide is the camera's RGB, the phone's Core Image's white-balanced
Rec. 2020; detail is a ratio within a region, so the two barely differ. Measured against the server's previews
(2026-12-08), in the regions Highlights acts on (L* > 70), mean ΔE2000 phone to server: the owner's ProRAW 0.87 at
Highlights 0, 0.91 at −70 and 0.96 at −100 (1.10 and 1.65 with each pixel toned on its own); a Canon EOS 5D Mark IV
RAW 1.24, 1.12 and 1.09 (1.49 and 2.27). What remains is the decode's difference, not this step's.

**Texture, Clarity and Dehaze** (2026-12-14; tonality-editor DESIGN.md §7, "Local contrast" and "Dehaze"). The same
map carries a second, finer band (radius 0.3 % of the long edge, ε 0.04): Texture is the detail finer than that base,
Clarity what lies between the fine base and the clarity band's, each raised or lowered as a gain on the colour, bounded
at 1.5 stops, on the scene's light before the light stage (`LocalMap.localContrast`). Dehaze is the dark channel prior
on the same averaged-down frame (`HazeMap`, `Haze.metal`): the airlight is the colour where the patch-minimum dark
channel is greatest, found by one threadgroup on the GPU; the coarse transmission 1 − 0.95·(normalised dark channel) is
refined by the guided filter against the frame's log luminance, and develop reads it at each pixel's own luminance,
bounded below by the pixel's own constraint (Meng et al., 2013) and by 0.1. The amount is a power on the transmission:
+100 removes what the prior found, −100 doubles it. The haze map depends on the white balance, so it is remade when
that changes and kept otherwise. The density map's own pass (a developer's adjacency) takes the exposure without these
three; the web's takes them through its develop shader. Both maps have plain-Swift references and Mac evidence cases.

**Clarity, from process version 14** (2026-12-22; the server's S-28, its DESIGN.md §7, "Local contrast"; the owner,
2026-12-21: small values gentle, the top of the slider the strong, gritty look). The recipe's process 3 is the
server's 14: a new recipe is at 3; one saved before (process 2, or none, process 1 becoming 2) keeps the Clarity it
was made with, pixel for pixel (`Develop.apply` takes the old formula unchanged for it). The map gains a third
self-guided filter of the same averaged-down frame, the wide band (radius 3 % of the long edge, ε 0.5; `LocalMap`'s
`wideA`, `wideB`; on the GPU an RG32Float texture beside the map, bound to develop at texture 8). The develop uniform's
`local` is the server's `Presence::uniform`: before 14 [Texture, Clarity, 1, Dehaze] as always; from 14 [Texture,
g(Clarity), 2, Dehaze], g(c) = 2.5·r above 0 and r below, r = c·(0.5 + 0.5·|c|) (`LocalMap.clarityGain`). Per pixel
(`LocalMap.localContrastStops`, the mirror of the server's `local_contrast_stops`; `localContrast` in Develop.metal):
raised, the band is the fine base less the wide one; lowered, less the edge-preserving one, as before; weighted to
the midtones by the level of the pixel's surroundings, exposed (after white balance, exposure and the primaries), in
stops from grey less the pixel's own detail against the wide base: in over the 2.5 stops above black, out over the
1.5 below white, black and white a RAW's points (`DevelopParameters.clarityRange`: the global edit's, as the server's
`tone`) and a developed file's −6 and 2.47. Δ is bounded as before: 1.5·tanh(Δ/1.5). A section taken from another
edit (History, a copied look) brings its Clarity's process with Light (`EditSection`). Held to the server's own code
at 69fab25 (dev/reference's `local-contrast`, docs/TESTING.md): per pixel exactly (0.0 stop over 5,040 values; the
server's S-28 vector within 4.6 × 10⁻⁷), the map's three bands within 2.2 × 10⁻⁵ stop of the server's GPU map, and
the GPU to the reference by the Mac's evidence (`develop.texture-clarity-14-*`, `develop.clarity-14-lowered-64x64`:
mean ΔE2000 under 0.0001). The wide band costs one more guided filter and a map-sized texture (about 6 MB at
1,024 × 768) per decoded photo, whatever the edit.

## The sky's edge

*The owner's choice (2026-12-08), from four renders of the sky's edge on their ProRAW: "the 2nd out of the 4", a colour
guided filter with no steepening. Built; no tool uses the matte yet (milestone 5).*

An iPhone photo carries Apple's sky matte at about a third of its size (`CIRAWFilter`'s `semanticSegmentationSkyMatte`
for a ProRAW, the file's auxiliary image for a HEIC or JPEG; `ImageDecoder.appleSkyMatte`). Stretched to the photo, its
edge is a soft ramp some 20 pixels wide (median 16 of its own pixels from 0.9 to 0.1 on the owner's photo), a halo along
the skyline. The edge step (`SkyMatte`, `SkyMatte.metal`) brings it to the photo's size along the photo's own edges: a
colour guided filter (He, Sun and Tang), the matte stretched bilinearly as its input and the photo as its guide, in the
fast form (He and Sun), which takes the filter's statistics on a grid of at most 2,048 pixels on the long edge and reads
the models back between its points at full size.

- The guide: the decoded linear Rec. 2020 one stop up, clipped to 1 and sRGB-encoded, channel by channel.
- The window's radius: 16 pixels at 3,456 on the long edge, in proportion at other sizes (9 grid points for a 48 MP
  ProRAW, 8,064 across, on a grid a quarter its width). ε 10⁻⁴. The result is clipped to 0 and 1.
- Apple's ProRAW matte comes in the sensor's orientation and is turned to the photo's (`oriented`); a HEIC's comes
  turned.

Measured on the owner's ProRAW at 3,456 pixels, the phone's GPU against the chosen render (the exact filter at full
size) on four crops of the skyline: mean 0.23 to 0.57 in 255ths, 99th percentile 1.7 to 2.7. The difference is the fast
form's grid; at that size the test Mac's Radeon takes 55 ms. What the filter leaves: near an edge each side keeps the
mean of Apple's soft values within a window's reach, so where Apple's ramp is about as wide as the window (as along most
of the owner's skyline) the matte is about 0.8 to 0.9 over the sky and 0.1 to 0.3 over the ground, out to about a radius
from the edge. The halo goes; a mask there acts a little under full strength over the sky, and a little over the ground.
The evidence: `masks.sky-edge-64x64` and `masks.sky-edge-4096x1` (the models read between grid points), and on the Mac a
2,100-pixel frame within 10⁻³ of the reference.

## Masks and the lens correction

A mask layer's gradient, its strokes and a model's mask are stored and made over the picture before the lens
correction, as Tonalité stores them; the develop reads the picture after it. Tonalité's editor paints each mask at the
proxy's size and then runs it through the lens pass's geometry (`shaders/client/lens_mask.wgsl`: the green channel, no
vignetting, bilinear). The phone makes each mask in the corrected frame instead (`MaskRaster.render(lens:)`,
`Masks.metal`): for a pixel of the frame, where the lens reads the picture (`LensModel.Params.sources`, green), and the
gradient, the strokes and the model's mask there. The result is the web's less one resampling, and no second set of
mask textures is kept: eight layers at 2048 px are already 50 MB, and the phone has been killed for memory before. A
colour range is the exception, as on the web: it is judged on the frame being developed and is not moved (strokes
painted on it are). The masks are made again when the correction changes, which costs what making them costs (about
11 ms for eight layers on the test Mac). A correction that only brightens (vignetting alone) leaves them as they are.
The evidence: `masks.lens-128x96`, which masks left where they were drawn fail by a wide margin.

## A mask layer's Detail

A layer's sharpness and noise reduction are added to the edit's amounts where its mask is, as Tonalité's engine adds
them (`shaders/detail/strength.wgsl`): the strengths at each pixel are drawn from the layers' masks for each tile, and
the luminance's threshold and the sharpening's blend read them (`DetailStrength`, `detail_strength`). Sharpening and
noise run before the lens correction and the masks are in the develop's frame, after it: they are read at the same
place in the frame, a few pixels off near the corners of a distorting lens, as on the web. One thing differs from the
develop's masks: a colour range judges the frame after Sharpening and noise, which these passes are about to make, so
with a colour range among the layers the masks are made once more for them, the range judging the photo before the
passes. Without one the develop's masks are used and nothing is made twice. The strengths cost one more texture of a
tile's size (two 32-bit channels, 9 MB at the largest margin), made only when a layer asks.

## Channels

*The owner, 2026-12-24, from a fault that had red and blue in each other's place; tonality-editor's DESIGN.md §7,
"Channels", which this follows (its S-63).* Each channel of the picture, red, green, blue and alpha, fed by a channel of
one's choice or by nothing (`EditRecipe.channels`, `Develop/Channels.swift`), over a background colour or over nothing.

- **On the finished picture** (`ChannelFinish`): after the LUT, at the end of `develop_image`; the server has a pass of its
  own for it. sRGB's channels, whatever the screen's.
- **On the photosites** (`ChannelSites`): after Dehaze. The phone's working image is Rec. 2020 already, made by its own
  ingest or by Core Image, so the camera's own red, green and blue are reached through its matrix: K takes white-balanced
  camera RGB to the working colour through the working image (`CameraColor.proxyMatrix`), and the swap S is K·S·K⁻¹. That
  needs the camera's colour (`DecodedImage.camera`): any DNG's own tags, a maker's file the phone unpacks, or the server's
  for its photos. Without it (a RAW only Core Image reads) the panel offers the finished picture alone, and an edit that
  asks for the photosites renders on the finished picture.
- **The background** starts black, and black and white hold no colour: a colour picked on the wheel while Luminance is at
  either end takes it to 50 (`Backdrop.picked(over:)`; the owner, 2026-12-25; the server's S-66).
- **Transparency**: the develop's alpha is the picture's opacity. The screen shows a board of two greys behind it
  (`Present.metal`), a TIFF keeps it, and what holds none is over black (`DevelopParameters(opaque:)`): a JPEG, a HEIC for
  Photos, a thumbnail, a film's frame.

`Develop.develop` gives the opacity beside the colour, `Develop.apply` the colour alone; both stop before the LUT, and
`DevelopParameters.finish` is what comes after it.

## Depth effects

Lens blur and haze by distance (2026-12-15; tonality-editor DESIGN.md §15, "Depth effects"). The same passes as the
web's, in the same place: after the lens correction and the defringe and before the develop, on linear light, so a
blurred highlight spreads as the light it is. The math is the web's (`Develop/Depth.swift`, `Depth.metal`): haze as
transmittance `exp(−τ·(1 − nearness))` with τ up to 3, removal floored at 0.2; the circle of confusion linear in the
difference in nearness from the focus, up to 2.5 % of the long edge; the 160-sample gather at a scale where the
largest disc is 16 texels at most; the map refined against the photo by joint bilateral upsampling. What differs:

- **The map is the photo's own, not a model's.** The web's depth model gives a 518² map of inverse depth for any
  photo. The phone takes a map from the caller (`DepthMap`: nearness 0…1, larger nearer, over the photo before the
  lens): a portrait's disparity or the LiDAR's depth, read by `ImageDecoder.photoDepth`. Disparity is inverse depth,
  so Focus distance and the blur's growth mean what they mean on the web; the scale's ends are the map's 1st and 99th
  percentiles. `DepthMap(width:height:disparity:)` also fills pixels without a reading from their neighbours (a
  LiDAR map has holes; left at 0 they would read as the farthest point, take the haze and smear in the blur). A photo
  without a map has no depth effects: the edit renders without them and `ServerEdit.missing(depth: false)` names
  them, so the incomplete-edit panel can hold the edit back as the web does without its `depth` module.
- **The refinement's taps are a texel of the map's own apart**, not of a 518-texel map: the long edge of the refined
  map over the map's long edge. A portrait's 768-texel map refined to 2,048 has its taps 2.7 pixels apart; a LiDAR
  map's 256 texels, 8 pixels.
- **The map goes through the lens correction where it is refined**, read where the lens reads the picture (the green
  channel's geometry, as the masks; "Masks and the lens correction"), not by a lens pass of its own before the
  refinement as the worker does: one resampling less and no intermediate texture. With nothing to repair and a
  correction that moves the picture, the map is remade at its own size in the corrected frame.
- **The map is kept as 16 bits a texel** (`r16Unorm` as given, `r16Float` refined), where the web's mask is 8 bits and
  its refined map four half-float channels: a LiDAR's metres have more than 256 steps, and a 2,048-pixel map is 6 MB
  rather than 25.
- **The airlight is in the phone's working space**: the mean of the decoded photo (linear Rec. 2020, balanced as
  shot) over the farthest 3 % of the map, where the web's is camera RGB before the white balance. The haze is added
  before the edit's own white balance in both. The screen reads it from its preview once a photo
  (`PhotoRenderer.depthAirlight`); an export given that value hazes toward the same light, as the web's exports use
  the proxy's.
- **A loupe's tile gathers its blur from the tile alone.** The web cuts a tile with the blur's reach around it
  (`DepthParams::reach`, up to 2.5 % of the long edge plus two low-resolution texels); the loupe's tile here is
  decoded with the lens correction's margin only, so within that reach of the loupe's border a blurred area can differ
  a little from the export (what is in focus does not). `DepthParams.reach` is there for the tile to be decoded wider.
- **The thumbnail and the split's other side** develop the photo as decoded, as they do without the lens correction:
  no depth effects there yet.

The evidence: `depth.refine-haze-blur-128x96` (the airlight read on the GPU, the map refined through the lens cases'
correction, haze added, a blur focused on the nearest), `depth.blur-tile-128x96` (a part of a larger frame, a blur
gathered at half size focused behind the subject, haze taken away down to its floor) and `depth.focus-tile-128x96`
(the same part focused on the subject, the blurred ground kept off it). Between them they fail when the Metal side is
changed in any of these ways, each tried: the lens ignored, the refinement's luminance term dropped, a farther
sample reaching with its own disc, the gather's weights, the low-resolution texel's place, the foreground's spread,
the haze's floor, the haze's depth. `DepthRenderTests` runs the renderer's chain (the whole photo, a loupe's tile)
and an export against the reference.

## Focus peaking

*Added 2026-12-16.* View's Focus peaking marks what is sharp, in yellow over the photo. It is Tonalité's
(tonality-editor, `crates/engine/src/focus.rs`, docs/history/ROADMAP.md "Focus peaking measures the wrong thing"): on
the luminance of the file at full resolution, the Laplacian of a box blur two pixels in radius over the standard
deviation of the unblurred luminance in a 4 × 4 window, then raw / (raw + 1); max-pooled to the size of the screen's
picture, so a single sharp pixel survives; a byte a pixel; in focus at 0.5 and above. `FocusMeasure` is the reference,
`Focus.metal` the same arithmetic.

- **Before the edit.** The measure reads the photo as decoded, without its own tone map and before any develop
  setting, so it is the photo's, not the edit's: made once, the first time peaking is turned on, off the main thread,
  and kept while the photo is open (`EditorModel`, "Focus peaking"). Off and on again measures nothing. The server
  makes it with the proxy and keeps it on disk; the phone makes it when asked, because it costs a full-resolution
  read of the file.
- **A tile at a time.** The server measures the whole decode in one piece. A 48-megapixel ProRAW whole in half floats
  is 390 MB before the measure's own work, and what a long task makes and doesn't let go has ended the app before
  (docs/VIDEO-EDITOR.md, "The crash of 2026-12-15"). So the mask is cut into blocks, each about 2,048 of the photo's pixels a side (`FocusKernel.Plan`); for each, the photo's pixels
  under it are decoded with the measure's reach around them (3 pixels: the blur's 2 and the Laplacian's 1; the
  window's 2 is inside that), measured, pooled into the block, and let go before the next (`FocusKernel.measure`,
  `ImageDecoder.focusMask`). At a time: one tile's picture (34 MB) and three work textures the same size in 32-bit
  floats (50 MB), whatever the photo's size, each tile in an autorelease pool of its own; the work textures are let go
  when the mask is done. The windows are cut at the
  photo's edges, never at a tile's, and a block's edges are the pooled pixels' own, so the mask is the one the whole
  picture would give (`FocusTests`: tile by tile against the whole, to the byte).
- **On the screen.** The present pass draws the peaking colour (the web's `PEAK_COLOUR`, decoded to the display's
  linear light) where the mask is at the threshold, after the clipping marks, so clipping wins, as on the web. The
  mask goes where the picture went: through the edit's lens correction (`LensKernel`'s remap at the mask's size,
  no vignetting; every channel by the green's geometry, as the mask layers go), then through the crop's map with the
  picture. The split's other side, which is the photo before the lens, reads the mask as measured. The loupe has
  none: it is the detail itself.
- **Subject.** With the subject's mask made (made when the photo opens; Masks → Server-assisted masks for your server's), Subject weighs the mask by it
  (`FocusMeasure.weighByMask`, the web's: the product in bytes, the subject's mask read at its nearest pixel), so
  peaking answers whether the subject is sharp.

The evidence: `focus.energy-128x96` (a scene with a soft ramp, a hard edge, fine texture and a blurred disc, measured
in twelve tiles against the reference over the whole scene) and `focus.pooled-50x37` (the same pooled where a mask
pixel covers about two and a half of the scene's).

On this Mac (an Intel MacBook Pro's Radeon Pro 5500M), a 48-megapixel ProRAW (8064 × 6048) to a 1536 × 2048 mask:
2.8 s in 12 tiles of 2,048 pixels, 3.2 s in 48 tiles of 1,024, 2.8 s in 4 tiles of 4,096; the same mask each way
(`FocusTests.focusRAW`, with `TONALITE_RAW_SAMPLE`).

Not verified on a phone yet: the time there, and the memory while it runs.

Seen on the simulator (2026-12-16), and open: on an 8-bit JPEG with a bright, smooth sky, the sky's steps from one
level to the next are marked as sharp (each is a hard edge on a flat surround, which is what the measure looks for); a
48-megapixel ProRAW's sky stays clean. The arithmetic is the web's, so the web's mask for the same JPEG is to be
looked at before anything is changed here. And a texture of exactly four pixels' period averages out under the blur
and scores nothing, on the web as here.

## The decode, as the server's

The phone decodes with Core Image (`CIRAWFilter`), the server with its own decoder (LibRaw's demosaic and the cameras'
matrices, or its own for linear DNGs), so the two can't be identical; but Core Image's own choices, each of which the
server doesn't make, are turned off or set to the server's (`ImageDecoder.load`, 2026-12-08):

- **Baseline exposure.** Tonalité's: a linear DNG's own `BaselineExposure` (an iPhone 17 Pro ProRAW says 0.83 EV),
  read as the server reads it (`LinearDNG`, the server's `linear_dng::is_supported`), and for every other RAW its
  stand-in, 1.15 EV. Core Image's own table gave the Canon EOS 5D Mark IV 0.6, the Sony α7 III 0.35, the Fujifilm
  X-T3 0.12: the phone rendered those 0.8 to 0.9 stop darker than the server.
- **Shadow bias** 0: Core Image's is 3 on those cameras, a lift that made their shadows another stop or more apart.
- **Lens correction** off: Core Image corrects some cameras' lenses by default (the X-T3's); the server corrects a lens
  only when the edit asks (not ported here yet).
- **Extended dynamic range** 0. On Apple's own files, Core Image's at 1 raises the tones above about 0.7 by up to 1.3
  stops and applies a ProRAW's tone map at four fifths of its gain; at 0 the map applies exactly as the DNG
  specification says (gains of 4 and 8 written into a copy of the file come out 4.000 and 8.000), which is how the
  server applies it. On other RAWs it changes nothing (a synthetic Bayer DNG decodes identically at 0 and 1, values
  above 1 kept).

Measured on the default edit, phone against server: the owner's ProRAW, tone map on, mean ΔE2000 2.62 before and 0.75
after (0.48 and 0.43 with the map off; median lightness equal); three CC0 RAWs from raw.pixls.us, exposure within 0.04
stop of the server's (0.8 to 0.9 before), ΔE over 10-pixel blocks 1.7 to 2.7 (7.2 to 14.0 before). What remains is the
decoders themselves (demosaic, the cameras' colour) and resampling at edges. Edits saved on the phone before this
render with the new decode: a camera RAW comes out about a stop brighter, a ProRAW's tone map at its full strength.

**A ProRAW, phone and server** (2026-12-21, the owner: "check if a local ProRAW matches the server too"). Seven of the
owner's iPhone 17 Pro ProRAWs (JPEG XL, `LinearizationTable`, BaselineExposure 0.19 to 5.56 EV), each decoded on the
phone as a local file is (Core Image, at the proxy's size) against the server's proxy of it (its own linear DNG decode,
`crates/raw/src/linear_dng.rs`, at process 12), both through the phone's develop (`ProRAWParityTests.measure`;
docs/TESTING.md). With the tone map Off, as the server renders: exposure within 0.007 stop, also above 1 (a moon, a
sky: within 0.01); mean ΔE2000 0.0 to 0.5 with a default edit and 0.0 to 0.8 with the photo's own, 99th centile 0.0
to 3.1 (detail at edges: Core Image's reduction against the server's box average, and two JPEG XL decoders). So the
baseline exposure, the `LinearizationTable`, the colour (`AnalogBalance` with the `ColorMatrix`es; these files carry no
forward matrix or tables, so no camera profile) and the white are the server's. With the tone map On, the phone's
default for a new photo, they differ by what the map does: +0.5 to +3.1 stops at the median, −0.8 to −2.8 above 1
(the moon of `IMG_3574.dng` 2.85 stops darker), mean ΔE2000 3 to 26. The deployed server has no tone map (its branch
`profile-gain-table-map`, process 13, is not merged): docs/PEER.md P-33.

Saving renders the full image in one piece for now (three half-float copies of it: about 1.2 GB for 48 MP). Tiled
rendering, as planned above, replaces this if the iPhone's memory limit is reached.

## The RAW decode, the server's

*Since 2026-12-20 (the owner: "it has to be possible to edit a picture on the phone and have it look the exact same as
if it was edited on the server"). It replaces the section above for the files it reads; the rest stay on Core Image.*

**What the server does, from a file to the linear picture.** LibRaw only unpacks: the visible mosaic (16-bit samples),
a black level for each colour, the white level, the filter array's pattern, the orientation, and the colour fields
(the as-shot multipliers, a DNG's matrices, or LibRaw's matrix for the camera model). The owner's shim
(`crates/libraw-sys/shim/shim.cpp`) composes a DNG's black levels as the specification states them (a level for each
colour; what varies within a colour, and each row's and column's delta, taken out of the samples) and reads its
DefaultCrop. Everything after is Tonalité's own (`crates/engine/src/ingest.rs`, `shaders/ingest/`, on the GPU): the
clip level measured from the mosaic's histogram, the crop to the RGGB phase, normalisation with a hot-pixel test,
the highlight reconstruction's pyramid, the RCD demosaic (X-Trans: a 3 × 3 bin), the crop, camera-native linear RGB
in half floats with the clipped fraction in alpha; a proxy is that picture halved by 2 × 2 boxes then resampled to
its long edge, and turned upright. The colour (`crates/color/src/camera.rs`) is AnalogBalance · CameraCalibration ·
ColorMatrix at each calibration illuminant for a DNG, LibRaw's matrix at 6504 K otherwise; no baseline exposure of
the file's (the stand-in, 1.15 EV). Linear DNGs (ProRAW's JPEG XL, Tonalité's merges) never reach LibRaw: the
server reads them itself (`crates/raw/src/linear_dng.rs`).

**As the preview showed it** (2026-12-25). The owner: "The pictures still come out much darker than the preview. That does
not really follow the spirit of the project that's 'what you see is what you get'". The iPhone's sensor gives a frame a
part of its exposure and leaves the rest to a gain, which photo mode's preview applies and its DNG states
(`BaselineExposure`); the stand-in took no notice of it. One of theirs, taken in little light, stated 3.39 stops and opened 2.24 too
dark. So a mosaic DNG of Tonalité's own camera, known by its `Software`, opens at the gain it states (`DNGFile.ownExposure`,
in both decodes, and in the merges of its frames: a bracket, a burst and three cameras open as bright as their reference
does). In that photo what the preview showed at 55 of 255 opens at 54, where it had 11. Every other camera's RAW keeps the
stand-in, as on the server, which does the same for these files since the same day (docs/PEER.md, P-74). A panorama opens as bright as the middle
one of its frames (docs/PANORAMA.md, "The merge", step 5; P-75).
A photo of ours edited before opens brighter than it did, by what its file states over 1.15.

**What the phone does.** The same, with the unpack its own:

| Step | Where | Held to |
|---|---|---|
| The unpack: a DNG's mosaic, levels, pattern, crop, orientation, colour | `RawDecode/Unpack` (`TIFFReader`, `LosslessJPEG`, `DNG`): written from TIFF 6.0, ITU-T T.81 and the DNG specification alone (docs/CLEAN-ROOM.md) | Files made in the tests; LibRaw's dumps of the same files (`raw-unpack oracle`) |
| The unpack of a file that is not a DNG (a Nikon D5's uncompressed NEF, so far) | `RawDecode/Unpack` (`NEF`, a `RawUnpacker`; `CameraEntry`, `CameraLibrary`; `RawFile` chooses the unpacker): the file's own samples, black level and white balance, a white level of the sample's bits all set as the server has a NEF's; the camera's entry's matrix | The same; the same shot's DNG (`NEFFileTests`) |
| The ingest, in plain Swift (the reference; Linux) | `RawDecode` (`Levels`, `Ingest`, `IngestPasses`, `Picture`): the server's passes translated | The server's own GPU ingest, by vectors (`dev/reference-vectors ingest`) |
| The ingest on the GPU | `RawIngest/MosaicIngest`: the server's own kernels (`MetalKernels`, naga's translation of its WGSL) | The plain Swift ingest (evidence cases `ingest.*`), and the server's vectors |
| Into the editor | `Decode/MosaicDecode`: the picture reduced as the server reduces a proxy, upright, then where a server proxy joins (`ProxyDecode`: as-shot white, camera matrix, 1.15 EV); opaque, its alpha (the clip coverage) kept beside it as a bit a pixel (`ClipMask`) for the merges, which read it as `decodeRows`' alpha (docs/MERGES.md, "Clipped samples") | `MosaicDecodeTests`; `MergesTests`' `whatTheIngestRebuiltIsNoMeasurementInAMerge` |

A RAW this reads says "RAW" in the status line; one left to Core Image says "RAW, Apple’s decode"
(`DecodedImage.rawDecode`). Today it reads a DNG whose raw image is a Bayer mosaic, uncompressed or in lossless JPEG
(a camera's own DNG, Adobe's conversions, the phone's own photo). The unpack also reads a Nikon D5's and a Nikon D3's uncompressed
NEF ("A file that is not a DNG", below), and the editor takes it: `MosaicDecode` asks `RawFile`, so any file one of
its unpackers recognises and the cameras' entries complete is the server's decode (since 2026-12-20). Not yet: the camera's
compressed NEFs and other makers' containers (docs/specs/), X-Trans (the server's `xtrans_bin` is not among the phone's kernels), linear DNGs on this path
(ProRAW stays on Core Image), lossy and JPEG XL mosaics, a DNG's opcode lists.

**What is the server's to the bit, and what is not.** The kernels are the server's, so on the same GPU the picture is
too: on the Mac that makes the vectors, the Metal ingest of a 20.8 MP file equals the server's ingest (through wgpu)
in every value. Between GPUs two things may differ, each by one step of a half float (1/1024 of a value at most):
how a float becomes the half its texture stores (that Mac's AMD GPU cuts toward zero, others round), and a tie in
one of the demosaic's direction tests, where the last bit decides (a handful of pixels in twenty million between a
CPU and a GPU). The proxy's reduction runs on the CPU for now (`LinearPicture.reduced`: the server's reduction
kernels are not among the phone's; asked in docs/PEER.md); its last bilinear pass is the server's explicit
arithmetic (`resample.wgsl`, its S-71), not a sampler's fixed-point weights, since 2026-12-26: on the kept vectors the
Bayer proxy's 4,320 values to the bit (4,316 with the weights emulated in 1/256 before).

**Memory.** The ingest of a mosaic takes about 25 bytes a sensel at its peak (the mosaic, its normalised copy, the
pyramid, then RCD's tiles: 0.5 GB for 20.8 MP), in two command buffers so the pyramid is let go before RCD's textures
are made; the full-size passes of the server (`Schedule.passes`) take 60. The picture at full size is kept for the
loupe (8 bytes a pixel, one file at a time; `ImageDecoder.forgetRawPicture`, called when a photo closes). Until the
ingest runs in bands, a mosaic whose decode would take more than a quarter of the device's memory (42 bytes a
sensel, the picture read back counted: 48 MP on a phone of less than 8 GB) is left to Core Image and labelled so
(`MosaicDecode.fits`).

**A file that is not a DNG** (the owner's decision of 2026-12-20). A DNG states its levels and its colour; a maker's
own file states some and leaves the rest to whoever reads it. The server takes the rest from LibRaw's tables. The
phone carries entries of its own, made by `raw-unpack camera-table` from Adobe's DNGs of the cameras' files
(Lightroom's or DNG Converter's: the owner's rule) and from nothing else. Made "generic and modular" the same day,
at the owner's ask:

- **One file a camera**: `RawDecode/Resources/Cameras/<Make>/<Model>.json`, `"schema": 1` (`CameraEntry`). Adding a
  camera is adding a file: the loader reads the folder, and there is no list to edit. Today: Nikon D5 (the owner's
  three Lightroom DNGs and the converter's of one of the shots), Canon EOS 5D Mark IV, Sony ILCE-7M3 and Fujifilm
  X-T3 (the converter's DNGs of the server's test files), and since 2026-12-21 Nikon D3 and Sony ILCE-7RM4 (the
  converter's DNGs of the owner's `LSP_4925.NEF` and `CRF00150.ARW`). Used: the D5's and the D3's, by the NEF
  unpacker, for every uncompressed NEF of the two bodies. The ILCE-7RM4's is used by the ARW unpacker, which the
  phone still refuses for want of the file's white balance (docs/specs/ARW.md); the other three have no unpacker of
  their format.
- **The visible image of a file that is not a DNG** (2026-12-21): such a file states its raw image, not which part
  of it is developed, and the server's LibRaw develops a narrower one for some bodies (4284 of a D3's 4288 columns,
  9568 of an ILCE-7RM4's 9600). The entry keeps that as a *frame*: the raw image's size, the visible image within
  it, and the file and the reading it was taken from (the server's `server.libraw.json`). It is the one value of an
  entry that is not a DNG's tag. A raw file whose size no frame of its camera was read at is refused, so a camera
  learned on the device from a DNG alone does not open its NEFs until the app carries its frame.
- **What an entry holds**, every field optional and each a DNG tag as the specification defines it: the
  calibrations as a list (the illuminant's Exif LightSource code, ColorMatrix, ForwardMatrix, CameraCalibration: two,
  or three since DNG 1.6); the levels with any repeat (2 × 2, 6 × 6) and a white level for each sample of a sensel
  (the Canon has two); the filter array, for checking a file against its entry; the typical active area and crop;
  AnalogBalance and BaselineExposure, kept and unused; and its sources (the DNG's name, Software, DateTime, DNG
  version, calibration signature, the sensitivity and size of the photo). Not in it: the profile's tables
  (ProfileHueSatMap, ProfileLookTable, ProfileToneCurve), which are Adobe's and which the owner left out.
- **Names**: a file is matched by its maker in one spelling ("NIKON CORPORATION" is "Nikon": `Cameras/makes.json`)
  and its model without the maker's name in front ("NIKON D5" is "D5"), without case; an entry keeps the Make and
  Model its sources state as aliases. No match: Apple's decode.
- **What is the camera's must agree; what varies is kept apart.** Two DNGs of one camera that differ in a matrix or
  the filter array are refused by the tool. Levels, geometry and baseline exposure may differ between photos (a white
  level with the sensitivity, a crop with the mode): each value is kept with the sensitivity and image size it was
  seen at, never averaged, and the tool says which vary. A value seen in every source is used for any file of the
  camera; one of several only for a file of the sensitivity and size it was seen at, and otherwise the entry
  declines.
- **Three layers, in this order** (`CameraLibrary.resolve`, which says where each value came from; `raw-unpack`
  prints it): what the file itself states; entries learned on the device from any Adobe DNG the user opens
  (`CameraLibrary.learn`, the same files in a folder of Application Support, so the cameras grow without an update);
  the entries the app carries. The editor offers each DNG it opens to the learned layer, once a run
  (`Decode`'s `RawCameras`, called by `MosaicDecode` before it unpacks; the app sets the folder,
  `Application Support/Cameras`, as it starts): an Adobe DNG becomes or joins its camera's entry, and the next NEF of
  that camera resolves. Any other DNG teaches nothing.
- **Unpackers are plug-ins**: a format is a type that conforms to `RawUnpacker` (it recognises its files and returns
  the samples with the facts the file states, `RawFacts`) and a line in `RawFile.unpackers`. A new format is a new
  unpacker's file; a new camera is a new JSON file; neither touches the other.

- **What the file has wins**: a NEF's own black level and as-shot white balance (its MakerNote: docs/specs/NEF.md)
  before an entry's; the entry gives what the file lacks: the matrix, for a NEF, whose white level is the sample's
  bits all set, as the server's LibRaw has it (16383 for the D5, not the DNG's 15520; docs/specs/NEF.md). An entry's typical
  geometry is never applied over a file's.
- **The colour is the server's for such a file**: the entry's matrix under D65 alone, at 6504 K, no interpolation
  toward the other illuminant and no baseline exposure of the DNG's (the stand-in, 1.15 EV). For the D5 that matrix
  is LibRaw's own for the camera, to the four decimals LibRaw prints. The entry's other tags are kept and unused.
  A consequence, measured (docs/TESTING.md, "The oracle's answers"): under tungsten a NEF and the same shot's DNG are
  a mean ΔE2000 of 0.2 to 0.4 apart, on the server as on the phone, since a DNG gets both its matrices.
- **A camera with no entry stays on Apple's decode**, as does a file that departs from what was verified (another
  compression or bit depth, black levels that differ between sensels). Another camera: one of its files converted
  by Lightroom or Adobe DNG Converter, and the tool run on that DNG (every source of a camera together).
- **No crop** for a NEF: the server's picture of one is the whole raw image (docs/specs/NEF.md, question 4).

### A server photo's picture

*Since 2026-12-21 (the server's S-23, answering the phone's P-28; the phone's P-29).* A RAW opened from the server
(library mode) is developed on the phone from **the server's own mosaic**, at full resolution, where the server sends
it; from its proxy otherwise, as before.

- **What comes.** `GET …/assets/{key}/mosaic` describes what the server's LibRaw unpacked and every number the server's
  ingest takes (`Server/ServerMosaic.swift`, `ServerMosaic`): the samples' size and ETag, and `ingest`: a black level
  a colour, the white level, the 6 × 6 pattern and its period, the crop, the orientation, the as-shot multipliers, the
  clip level the server measured, and the camera's colour (`CameraColor`, in place of LibRaw's `rgb_cam`).
  `…/mosaic/data` sends the samples (`u16le`, a zlib stream; URLSession undoes the server's `Content-Encoding:
  deflate`, and `Zlib.inflate` reads the stream itself otherwise, a megabyte at a time). Only LibRaw's outputs, as
  numbers; nothing of its source (docs/CLEAN-ROOM.md).
- **What the phone does with it.** Exactly what it does with a file it unpacks itself, with the server's numbers in
  place of its own: `ServerMosaic.mosaic` makes the `RawMosaic`, and `ImageDecoder.decode(mosaicKey:…)`
  (`MosaicDecode`) runs the GPU ingest with the server's white balance and **the server's clip level** (not measured
  again), then the reduction for the screen, the orientation, and the server's colour. Nothing is looked up in the
  cameras' table and nothing is recomputed: the server's values win. So the picture is the server's for any camera
  LibRaw reads, not only those the phone unpacks (a compressed NEF, a CR2, an ARW…), within what the kernels cover
  (a Bayer mosaic: X-Trans waits for `xtrans_bin`).
- **When.** The capability `library: { originals: true, mosaic: true }` (`Capabilities.sendsMosaics`) and a RAW's
  meta. `422` (LibRaw can't unpack it: a JPEG XL or linear DNG, sRAW, a developed picture), a mosaic too large for
  this device (`MosaicDecode.fits`), or any failure: the proxy, as before (`EditorModel.openServer`). The status line
  says "RAW" for both.
- **Kept.** The samples are kept on the phone by photo with their ETag (`MosaicCache`, `Caches/server-mosaics`):
  inflated, so an opening maps them straight into the mosaic with no inflate and no second buffer just before the
  ingest's textures are made (and URLSession has inflated them on the way already); at 41.6 MB for a D5 against
  26.7 MB deflated, the cache keeps to 512 MB (a dozen such photos), the photos read least lately going first. The
  same ETag opens without asking; another is asked with `If-None-Match` (a `304` keeps them).
- **Memory.** As for a file (above): the samples (2 bytes a sensel), their copy on the phase, then the ingest's 25
  bytes a sensel; nothing is allocated per frame, and the picture is reduced for the screen as a file's is.
- **The loupe** (2026-12-21, the owner: "Can you work on the loupe next?"). Its tiles, the focus measure's and the
  noise measured for the loupe come from the open photo's `PhotoSource` (Decode, `MosaicDecode.swift`), not from a
  file alone:
  - *A photo developed from the server's mosaic:* the same mosaic, through the same ingest, under the same key
    (`.mosaic`: the photo's key and the samples' ETag; the samples read from `MosaicCache`). So the loupe shows the
    picture the screen shows at full resolution, the server's way, exactly as a NEF the phone unpacks itself: the
    first tile runs the ingest at full size and keeps the picture (8 bytes a pixel, the one copy:
    `CIImage(bitmapData:)` reads it in place and a tile is a crop of it), the next tiles and the focus measure crop
    that picture; it is let go when the photo closes (`forgetRawPicture`). Not Core Image's decode of `…/original`:
    that would be a second picture of the photo, different from the server's ingest, and a second download. Checked:
    the tile of `_D5N8587.NEF` from its mosaic is the tile of the same NEF opened on the phone, to the bit
    (`MosaicDecodeTests`, and in the app `ServerPhotoCrawl/testTheLoupeOnAServerNefIsTheFilesLoupe`).
  - *A photo with no mosaic* (`422`: a ProRAW, a linear DNG, a JPEG or HEIC; or one too large for this device): its
    original (`…/original`), brought when the loupe or focus peaking is first turned on and only where the server
    says `library.originals` (`Capabilities.sendsOriginals`), then read as the same file opened on the phone is
    (`.file`): the loupe on it is that file's loupe on the phone, to the bit (`testTheLoupeOnAServerJpegIsTheFilesLoupe`).
    The screen's picture stays the server's proxy, so for a ProRAW or a linear DNG the loupe is the phone's decode
    (Core Image's, set as near the server's as it allows: "The decode, as the server's") where the screen is the
    server's. Compared on 2026-12-21 (the owner: the loupe on `IMG_3574.dng`, a ProRAW moon, 2–3 stops darker than
    the picture): the decode itself is the server's (below, "A ProRAW, phone and server"), but the loupe decoded with
    the file's own tone map as the edit's switch said, and a server edit has no switch (process 12: the server
    applies none; `ServerEdit` doesn't read or write one), so it read On, the phone's default: the moon 2.85 stops
    darker. The loupe's tiles and its noise measure are now decoded as the screen's picture was (`decodedToneMap`):
    a server photo's without the tone map, a file's as its switch says (it is decoded again when the switch turns).
    Tested on seven of the owner's ProRAWs against their proxies (`ProRAWParityTests.loupe`: mean ΔE2000 0.05–0.87
    where it was 1.0–42 with the tone map) and in the app (`testTheLoupeOnAServerProRAWIsTheFilesWithoutItsToneMap`:
    the server ProRAW's tile is the file's with its tone map Off, to the bit). Kept by photo with its ETag in
    `Caches/server-originals` (`OriginalCache`, 1 GB, the least lately read going first), asked again with
    `If-None-Match` at each opening (a `304` keeps it). A refusal turns the loupe off and says so; the button stays
    off for that photo.
  - *Memory.* No second full-size copy: the mosaic's picture is the one the loupe needs anyway (a local NEF keeps the
    same), and Core Image decodes only a tile of an original. A drag sends no tile until the finger stops 250 ms
    (`refreshLoupe`: the task waits, then decodes); each tile is one texture at most 2048 px square, the last one let
    go when the next arrives. Judged on the phone, as the owner's crashes taught (`steadying-crash`).
  - *Still from no file:* the model masks (a server photo's are the server's), the depth map, Match the camera, the
    camera's rendering beside the edit and Upright's focal length read the photo's own file (`sourceURL`) and stay
    off or the server's for a server photo; the brought original could serve them later.
- **Checked.** `ServerMosaicCrossCheckTests`: for a photo the phone can also unpack (a D5's NEF), its unpack of
  `…/original` equals the server's samples to the sample, and its levels, pattern, orientation, crop, white balance,
  matrix and measured clip level equal `ingest`'s; run against a stand-in and, read only, against the owner's server
  (2026-12-21: `_D5N5327.NEF`, the same in all).

## The camera profile

A RAW's file may carry a camera profile (a DCP, as the DNG specification defines it: forward matrices, a HueSatMap at
each of two calibrations, a LookTable). The web's White balance section chooses between it and the camera's matrix
(`cameraProfile: "file"` in the edit); the server renders it (its DESIGN.md §7, "Camera profiles"). The phone renders
it the same way, for a photo on the server (2026-12-19):

- **Where the profile comes from.** The server sends it (`GET …/assets/{key}/camera-profile`, named by `…/render`;
  `ServerClient.cameraProfile`), in `tonality_color::dcp::Profile`'s own form, which `CameraProfile` decodes. `404`
  says the file carries none: the server then renders with the camera's matrix, and so does the phone.
- **What is rendered** (`Develop/CameraProfile.swift`, translated from the server's `dcp.rs`, `pack.rs` and
  `client/profile.wgsl`). The forward matrix at the white balance's temperature (two calibrations mixed by inverse
  temperature, held at each end) takes the camera matrix's place: to XYZ under D50, adapted to D65, into Rec. 2020,
  scaled so white stays white. Then a pass over the develop's input, in linear ProPhoto RGB: the HueSatMap at that
  temperature, then the LookTable read at the person's exposure over the file's `BaselineExposure`; then the develop,
  unchanged. A colour with a negative channel in ProPhoto passes the tables untouched, as on the server. The
  profile's tone curve is not read, on either side: Tonalité's own curve stays in charge.
- **The phone's working image is not camera RGB.** The server's pass reads camera-native RGB; the phone's working
  image is the server's proxy already through the as-shot white and the camera's matrix (`CameraColor.proxyMatrix`).
  So `CameraProfileSource.rendering` undoes that first: its matrices take the working image back to camera RGB,
  balance it at the edit's white with the camera's own multipliers, and go on as the server does. The result is the
  server's to rounding (docs/TESTING.md, "Against the server's own code").
- **On the GPU** the pass is the first thing `develop_image` does (`profilePass` in Develop.metal), the tables one
  buffer of floats; held to the Swift reference by evidence (`develop.raw-camera-profile…`).
- **Until the profile is read** an edit that asks for it is held back, as anything else the phone lacks: at the
  opening "The file's camera profile: reading it from your server…", and after a failure why, with Try again. Edit
  without it takes the choice out, as a new version. Chosen (or undone to) while the photo is showing, the picture as
  it was stays until the profile lands, with no panel: the web draws nothing new while an edit's needs aren't in hand
  and shows its incomplete edit only for what is known missing (`editor.svelte.ts`'s `blocked`, `missingNeeds`).
- **The choice** (2026-12-20; `CameraProfileRow.swift`): White balance's Profile, under its sliders, as the web's
  radio (`WhiteBalanceSection.svelte`): Camera matrix, or "<name> (from the file)", shown where the meta names the
  file's profile (`color.profile.name`, `ServerPhotoMeta.Info.fileProfile`) and the photo isn't a developed file. The
  file's profile writes `cameraProfile: "file"`; the camera matrix leaves the field out, as the web does. The chosen
  chip tapped again goes back to the camera matrix. A DNG opened on the phone that carries a profile (ImageIO's
  `ProfileName`) has the row name it and say it renders for a photo on your server only.

Where the phone differs from the server, each a small difference of the phone's own structure:

- **The maps read the image without the tables.** The server's pass is a pass of its own, so what follows reads its
  output; the phone's is inside the develop kernel. Texture, Clarity, Highlights by region and Dehaze are read against
  the decoded pixel (the maps are made from the decoded image, so the two agree with each other); a developer's
  adjacency and halation (the density map), a colour range's judgement and the haze map go through the profile's
  forward matrix but not its tables. A layer's own Detail under a colour range judges under the camera's matrix.
- **A film negative** is inverted after the pass, as on the server, but in the working image's Rec. 2020 rather than
  in camera RGB, as the phone inverts every negative.
- **Only a photo on the server.** A file opened on the phone is decoded by Core Image, which gives neither the
  camera's own RGB nor the profile; an edit that asks for the file's profile there renders with Core Image's colour.
  A server photo's export is the server's, so the phone's exporter doesn't take the profile.
- **Two calibrations at one temperature** (a malformed profile): the phone takes the first; the server's weight
  divides by zero.
- **A hue that rounds to a whole turn** is taken as zero in both of the phone's implementations; the server's code
  takes it as the sixth sector with no fraction, which turns a saturated red magenta at a pixel (docs/PEER.md, P-20).

## Colour film stocks

A colour reversal stock (`film.stock` in the edit: a slide film, rendered spectrally from its file) replaces the
neutral rendering of a RAW in colour on the server (its DESIGN.md §7, "Colour film"; `crates/color/src/slide.rs`,
`shaders/develop/slide.wgsl`). The phone renders it the same way, for a photo on the server (2026-12-19):

- **What the phone is sent, and why only that.** A stock's chain runs from the scene's spectra through the sheet's
  sensitivities to log H, the characteristic curves, the dyes, and the slide on a light table. Two steps of it are
  measured through standards that are licensed and that neither repository carries (ISO 5-3's Status A densitometer
  for the dyes, ISO 7589's sensitometric daylight for where each layer sits on its curve): the server reads its
  operator's copies. What comes out of them is two tables the server hands any client: the stock's model
  (`GET …/stocks/{id}`, its `slide`: the sensitivities, the speed, three offsets, the table's size; Develop's
  `SlideModel`) and its profile (`…/stocks/{id}/profile`: the slide's colour over the three layers' log H, 65³ entries
  of four floats, 4.4 MB; `SlideProfile`). Neither standard can be recovered from them. The phone carries no standard
  and needs none: it renders from these, so only the per-pixel step is reimplemented here.
- **What is rendered** (`Develop/Slide.swift`). Per edit, the layers' exposures over the colour cube (17³): each
  colour's spectrum (the Jakob–Hanika fit black and white already uses) lit by the edit's light (`film.light`:
  daylight, tungsten or the white balance's), at the exposure a meter gives the stock's speed (ISO 2720), through the
  three sensitivities. Per pixel, on the light as it stands after the grain (the server's `scene`): the exposures read
  at the colour's chromaticity times its largest channel, each layer's log H, the profile read there in log₂. The
  slide is then graded as a developed file is (Blacks, Whites, the curves; the knee held at white) and mixed with the
  neutral rendering by the film's amount, where the server's develop mixes it (after film rendering's place, before
  Saturation). Film rendering's curves, interlayer spread and halation give way to it; grain per dye layer stays.
  Black and white and a developed file take its place, as on the server.
- **On the GPU** the stage is in `develop_image` (`slideColour` in Develop.metal), the two tables buffers 9 and 10;
  held to the Swift reference by evidence (`develop.raw-slide`, `…-hdr-slide-tungsten`, `…-slide-white-balance`).
- **Until the stock is read** an edit that names it is held back, as the camera profile is: at the opening "The film
  stock “id”: reading it from your server…", and after a failure why, with Try again; Edit without it takes the stock
  out (the film stays, its per-channel curves). Chosen while the photo is showing, the picture as it was stays until
  the stock lands, with no panel, as the web does. A server that answers no `slide` (it lacks the standards) renders
  the film's per-channel curves, and so does the phone.
- **The choice** (2026-12-20; `ColourStockSection.swift`, `ColourStocks.swift`, the web's `FilmRendering.svelte` and
  `stocks.ts`): in Colour film look, the Colour stock chips: None and the paired server's colour stocks
  (`GET …/library/stocks`, its black-and-white ones left out); the chosen stock's maker and datasheet; Export the file
  (`…/stocks/{id}/file`, to the share sheet); How to make one; Amount; with a stock, The scene's light (`film.light`,
  daylight left out of the edit), else Interlayer and Halation. The chosen stock or light tapped again goes back to
  no stock or Daylight; the stocks have no None chip (the owner, 2026-12-21; the web has one). Warnings as the web's: a stock named while no server is paired, one the
  server can't profile, one not on the server. Import a stock file… and Remove from this install are the browser's
  alone: the server has no device route for them yet (docs/PEER.md, P-25).
- **Any RAW, any export.** The stock's two tables are the same for every photo, so a RAW opened on the phone renders
  through a stock as a server photo does, so long as a server is paired to send them; they are kept by server and id
  (the two last used). Save to Photos, Export and batch export take the stock (`Exporter`'s `slide:`). A stock that
  can't be had is left out of an export and the film's per-channel curves render, as the server's own export leaves
  out a stock its worker never got; on the screen the edit is held back instead.

Where the phone differs from the server: nowhere in the step itself, to 0.00003 ΔE2000 against the shader written out on the CPU and 0.065 against the server's own pass on a GPU, which is its half-precision output's rounding (docs/TESTING.md). It has been
held only to stocks of formulas profiled through the server's stand-in standards (`slide::stand_in_standards`): the
owner's server had no colour stock on 2026-12-19, nor on 2026-12-20. The profile is kept with its ETag and asked again
with `If-None-Match` (`ProfileCache`; the server's S-21).

## B&W and film, and Masks' Add (the owner, 2026-12-21)

- **Medium** (named so by the owner, 2026-12-21; black and white's film classes are its **Emulsion** section) (`MonoPanel.filmTypeMenu`, `EditorModel.filmType`, `setFilmType`): one menu, opened with a tap and closed
  with a second or a choice (as the LUT's), where the web has three look chips (Colour, Colour film, Black & white) and
  the Film negative chip above them. Options: No film (the owner's words for Colour), Colour film, Black & white, Film
  negative; the chosen one on its label, its controls below; chosen again it goes back to No film. A developed file
  isn't offered Film negative or Colour film (shown, disabled, only where its edit already has it). Each option is one
  change, one undo step: leaving Film negative takes the negative off and sets the white balance back to as shot, as
  the Film negative chip did.
- **A negative keeps its look.** The recipe, as the web's `EditParams`, holds `negative` apart from `monochrome` and
  `film`: a scanned negative can be inverted to colour, rendered as colour film, or as black and white. So under Film
  negative come the negative's own controls (Pick the film base, Film contrast) and "Rendered as": Colour film or
  Black & white chips, neither chosen for colour (a second tap goes back to it), the chosen look's controls below them.
  An edit with a negative and a look opens on Film negative with its look chosen there.
- **Add in groups** (`MasksPanel.AddMenu`): Tools (Brush, Colour range), Gradients (Linear, Radial), People (Subject,
  Skin, Face skin, Body skin, Hair, Clothes) and Features (Depth, Sky), each group shown only where it has something to
  add (the models' masks found). A tap opens a group, a second closes it, one open at a time; adding a mask closes it,
  the new layer selected with its controls below. The layers stay above, the models' credits below. Each choice keeps
  its VoiceOver name ("Add linear gradient") and identifier (`mask.add.linear`); the groups are `mask.group.<id>`.
- **Import a stock file…** (black and white's Stock; `StockSection`, `ServerStockImport`): a menu of Local files (Files,
  as before) and, where a server is paired, From the server: the server's stocks (`GET /api/device/library/stocks`)
  less those this iPhone keeps, each with its kind; one chosen is downloaded (`…/stocks/{id}/file`) into the phone's
  shelf as a file from Files would be, and a black-and-white one is chosen. A colour stock's file is kept too and its
  profile read once into `ProfileCache`, but a colour stock still renders only while the server answers: its model
  (`slide`) is asked of the server at each opening, and keeping it for offline use would mean a kept copy in
  `ColourStocks.stock` (not done). The web imports from local files alone: From the server is a device's.

## One player for a take and a timeline (the owner, 2026-12-21)

The owner's three decisions of 2026-12-21, from a screenshot of a clip's page (DSC_0914.MOV), relayed to the web's clip
page in docs/PEER.md P-34:

- **One player.** A clip's page (`ClipEditor.swift`) plays the clip in the timeline's own viewer (`TimelineViewer`,
  VideoEditor.swift): AVKit's controls are gone from over the picture (AirPlay, volume, ±10 s, Play, its scrubber,
  ⋯), a tap on the picture plays or pauses. Under it, the timeline's strip (`TimelineTracks`) of this clip alone, one
  clip tall with its sound under it, and its playhead: a drag across it seeks, a pinch scales the time, a scrub held
  still zooms in fine, as on a timeline. It is a timeline: `ClipModel` holds a `VideoModel` with `take` set, a
  project of the clip alone, whole, at its own speed, in the clip's own shape (upright, its long side 3840 as a new
  timeline's, shown at half that), never kept in the library; on its strip nothing is chosen, trimmed or moved
  (the blocks' gestures and VoiceOver's actions off). The clip's edit (grade, level, steadying) shows it again
  through `VideoModel.show`, as a timeline's change does. The sections below are the page's as before.
- **The grade in both viewers.** Both already played each storyline clip through `StorylineComposition` with its
  clip's edit; a lane video's grade was drawn too but its LUT's and black-and-white stock's files weren't handed to the
  grader (`provideGradeFiles` read the storyline only), so a lane clip graded with a LUT played without it. Now every
  video's are. Memory: nothing new is made per frame. The page's player is one `AVPlayer` with one composition at half
  size, as the page's `VideoPlayer` had; the grader keeps its textures from frame to frame (docs/VIDEO-EDITOR.md, "The
  grader's textures"), and a clip's page and a timeline share it.
- **Every clip's sound drawn.** A storyline clip's waveform under its picture where the rows leave room (at most one
  row of sounds apart), else along its foot; a video on a lane, heard from it, along its foot, the picture shortened by
  the band, as the web's abfb684 (`laneWave`, `LANE_PICTURE`); a sound apart fills its block. Nothing for a picture, a
  title, a clip whose sound was separated, or a film without sound (its peaks read and none found). A block whose sound
  is drawn says so to VoiceOver ("Its sound drawn"), which the crawl reads. The web leaves a storyline clip's out when
  two rows of sounds apart take the room under it: asked to draw it along the foot too (P-34).

## A piece's own level and the level meter (the owner, 2026-12-21; the server's S-27)

- **The level.** Each storyline clip, sound apart and lane video may carry its own level and mute (`gain_db`,
  `muted`; Cut's `Gain.swift`, the web's `gain.ts`): heard on top of its clip's own (the clip page's `volumeDB`,
  wherever the clip is used), silent where either is muted, the sum not clamped. A split copies it to both halves, a
  sound separated starts with its clip's, a clip brought back takes its one sound's, a move between a lane and the
  storyline keeps it. The timeline's Level slider, upright between the level meter and the tracks while a piece with sound is
  chosen (the owner, 2026-12-29, as the web's; its place is kept, so the tracks don't move), sets the chosen pieces' (Off one step under
  −40 dB; several chosen move by as much as the first, each kept in range), noting the clip's own ("File −6 dB"); one
  step of Undo once let go. **Heard while dragged** (the owner, 2026-12-22, S-30: "should be heard whilst sliding", as
  the web's live timeline is): the composition knows each sound stretch's piece (`StorylineComposition.Level.piece`),
  and each step of the drag sets the playing item's `audioMix` again from those stretches with the chosen pieces at
  their new gains (`audioMix(heard:)`; the same ramps `make` would make, fades kept, Off silent). The composition, the
  playhead and the playing are left alone: a few volume ramps a track are made, nothing of the picture. Let go, the
  level is kept and, being heard already, the composition is not made again (it is at the next other change, Undo or
  a version opened). The meter reads the pieces at the dragged level (`VideoModel.heardProject`).
- **The meter.** Beside the timeline, as tall as it, on the side away from the hand: left for the right hand (the
  owner, 2026-12-23: "left of the timeline, not the video player"; beside the picture until then). The web reads the mix its page plays; AVPlayer
  mixes inside itself and offers nothing to read, so the phone adds up, at the playhead, each piece heard there: its
  clip's peaks (left and right, a fiftieth of a second, read once at 8 kHz for the waveform; `Waveforms.swift`, read by `Export/SoundPeaks.swift`) times
  the gain it is heard at through its fades (Cut's `Meter.swift`). For one piece that is its peak; for two at once,
  the most their mix can reach. Bars, hold and fall, the −6 dBFS warning and the clip mark follow `meter.ts`. Read
  thirty times a second from the playhead, nothing kept per frame but the two bars.

## The web's refinements of 2026-12-17…21, taken up (2026-12-22, P-35)

The loupe decodes one tile at a time; Remove from Recent and presets applied on choosing in the selection bar; a
timeline's export cancellable (the half-made film thrown away); long clip and folder names cut in the middle; a
timeline not there says so with a way back; previous and next photo for a photo opened from Recent; a group reopens
on its last tool while the app runs; Copy look in one tap and Paste beside Undo; a timeline's Undo after it is opened
again goes back along its versions, each step kept as a change of its own; "N faces found." in Masks.

## Credits (2026-12-22; the server's S-29)

Before the App Store, every third-party work the app ships is credited in the app, with its licence's text where the
licence asks for it to go with the binary. As the web's /credits: Settings → Credits, and at start on the first start
and once again after an update that changes the list (`CreditsView.swift`, `CreditsAtStart`).

- **The list** is `App/Tonalite/Resources/credits.json`, in the server's shape (`hash`, `app`, `groups`, `projects`;
  no `rust` or `npm`: the app has no package dependencies), so one view shows the app's and a server's. A project adds
  `text`, its licence's text: vkdt's BSD-2-Clause, colour-science's BSD-3-Clause (as NOTICE has them) and Inter's OFL
  (its `OFL.txt`). Apache-2.0 alone (Tonalité's editor and NLE, ACES) shows the bundled `LICENSE.txt`; NOTICE is
  bundled as `NOTICE.txt` and shown under Tonalité. Published methods and specifications (DNG, OKLab, Jakob and
  Hanika) are listed as the server lists them, with no text; tools the app is only built with
  (naga, Temml) are not listed (the owner, 2027-01-02), nor is Adobe, whose converter wrote the DNGs the cameras' numbers are read from.
- **It can't drift** (TonaliteKit's `CreditsTests`): no Swift package but TonaliteKit; every SPDX licence other than
  Apache-2.0 in a shipped source (App/Tonalite, the package's library targets) is a credited project's; every font
  has its OFL.txt and a Fonts entry; no model, LUT or ICC profile is shipped without teaching the test; a source naming
  vkdt, colour-science, ACES, Inter, OKLab, Jakob, tonality-editor or tonality-nle has that project listed;
  each `text` is NOTICE's (or the font's own); `NOTICE.txt` and `LICENSE.txt` are NOTICE and LICENSE. The `hash` is
  the web's formula (the first 16 hex digits of the SHA-256 of `JSON.stringify` of the projects' `[id, name,
  licence]` and the libraries' `[name, licence]`), so it changes when who or what is credited changes, not with a
  version. `TONALITE_CREDITS_WRITE=1` writes the new hash and copies NOTICE and LICENSE after a change that is meant.
- **The cameras' entries** (`RawDecode/Resources/Cameras`) need no third-party credit: their numbers are read from
  Adobe's DNGs of the owner's and the server's test files, tag by tag as the DNG specification defines them, and no
  other program's table is a source ("A file that is not a DNG"); the frames' visible image is what Tonalité's own
  server read. The DNG specification is credited, and NOTICE says where the numbers come from.
- **At start**: the hash last shown is kept in UserDefaults (`credits.seen`, the web's `tonality.credits.seen`); the
  sheet shows over what the app opens on when it differs (`TonaliteApp`), dismissed by Continue or a swipe, and then not again until it changes. Tests:
  the crawl's bundle adds `-TonaliteCreditsAtStart NO` to every launch (`CrawlStart`, its principal class), as the
  web's are never shown under automation; `YES` shows them (`CreditsCrawl`).
- **Your server**: where a server is paired and answers `GET /api/device/credits`, its list follows under "Your
  server", with its every-library lists (Rust crates, npm) and its notices (`/api/credits/notice`,
  `/third-party-notices`, `/licence`, which answer without a session), fetched when opened. Absent or failing: not
  shown. Read through `ServerClient.credits`; `ContractTests` reads `contract/server/credits.json`.

## Report a problem (the owner, 2026-12-28)

The owner, away from the Mac with a front camera that would not start: "a remote reporting feature … a file … that
contains the logs you would be pulling. I can then send that file from wherever I am … sent as diagnostics for beta
testers, not just me." The app sends nothing itself: it keeps a diary, and makes one text file on demand, which the
person sends as they like.

- **The diary** (`Library/Diary.swift`, plain Swift): a text file in Application Support/Diagnostics, one line a
  thing said, each written before the call returns so that a crash keeps what came before it. At a megabyte it starts
  again, the file before kept: two megabytes at most. Anything may write to it (`Diagnostics.note`, from any queue);
  the cameras' own words already do (`Takes.say`: the shots, the look on the camera's screen and what it costs, the
  develops, the merges), and the app's starts, its going to the background and coming back; the sends to the server
  (how many, how large, how long, what stopped them), the server's jobs, whether the server answers, the drive (there
  or gone, chosen, files moved to it) and an export that fails. Never an address, a token, a name of a person or a
  place, nor a name a person may have given: a photo's, a preset's, a timeline's, a drive's. So a failure is said by its
  kind and number (`DiaryWords.why`), not by the screen's sentence, which may quote a file or an address.
- **What stopped the app** (`App/Tonalite/Diagnostics.swift`): an exception nobody catches writes its name, its reason
  and its stack into the diary (the camera's framework throws them for a setting a camera lacks); a trap writes its
  signal and its stack with what a signal's handler may use, then goes on as it would have, so iOS still makes its own
  report; and iOS's account of a crash or a hang (MetricKit, given at the next start) is kept as it comes, the last
  five. A start after the app did not close by itself says so. The handlers are functions of no actor and are taken away as they are
  called: until 2026-12-30 they were the main actor's, and a crash of any other thread trapped again in its own handler, for
  ever, the app standing still with one core busy (the owner's report of that day, as the front camera was opened).
- **Whether the workers answer** (`App/Tonalite/Pulse.swift`): while the app is on the screen Dispatch's shared workers and Swift's are asked
  for a sign of life every ten seconds; when one gives none for eight, the diary says STUCK and where every thread stands,
  as places in the images they are in. Dispatch gives an app some sixty such threads: when all of them wait, what is asked next
  never runs, and nothing crashes. Swift's workers are as many as the phone has cores (six), each priority watched apart: workers held
  at one priority are lost to it and to those under it, not to those above.
- **What must not hold one of Swift's workers** (found 2026-12-30, on a Mac of sixteen cores: fifteen readings at once ended, sixteen
  never did): a call of AVFoundation that waits, such as `AVAssetReaderOutput.copyNextSampleBuffer`. What it waits for is brought by one of
  Swift's workers, so as many such calls as there are cores, each from `Task.detached`, stand still for good, and with them
  everything asked of those workers afterwards. A clip's sound is read on a queue of its own (`Export/SoundPeaks.swift`; a timeline
  of six clips was enough on the phone); the cameras are called from threads of their own (`Capture/CameraCalls.swift`: open, take,
  close, and what a finger sets, four at once at most), so that a camera is closed whatever else the app is doing; the takes'
  posters, the develops and the exports already had their queues. A wait for a file's tracks is `await`, never a semaphore.
- **What the camera's framework raises** (`Capture/Raised.swift`): a commit of a session's changes or a start of a session after
  the camera is open (a lens swapped in for a photo, the flash's format, the LiDAR camera for the depth, the picture's layer, Camera
  Control's sliders, the depth pass) goes through it: an error on the screen or a line in the diary (`RAISED`), not the end of the app.
- **Whether a camera is still open**: the diary's lines for the app coming and going say how many cameras are not let go of. On
  Home there is none. One left while it opened used to finish opening with no screen left to close it, and ran on with the phone's green
  light lit (the owner, 2026-12-30: "it stays on anytime I've used the camera"); now the screen that goes gives it up
  (`StillCamera.giveUp`), and one that comes too late is closed. The video camera says when its session has stopped.
- **The report** (Settings → Report a problem): the build, the phone's model and iOS, its room, heat and memory; the
  diary's last 400 kB; iOS's last three crash accounts; the camera's last four runs (`log.txt`, the start and the end
  of `events.jsonl`) and what the phone's cameras offer (`cameras.json`). Written as
  Documents/Diagnostics/Tonalite-report-<date>.txt (Files: On My iPhone, Tonalité, Diagnostics; the last three kept)
  and handed to the share sheet. The paired server's address and token and the phone's name are taken out of whatever
  names them. No photo, video, sound or place is ever in it.
- A stack in the diary is in the build's own symbols and offsets; an iOS account's is in addresses, read with the
  build's dSYM (Xcode Cloud keeps a release's).

`DiaryTests` (the file, its turning over, the report's text); `ReportCrawl` stops the app on purpose both ways and
reads the next report. No web counterpart: the server has its logs.

## Open questions for the owner

- The app's public name and bundle identifier (placeholder: `com.leosavard.tonalite`).
- Virtual copies and Photos (2026-12-15): Photos holds one edit per photo, so a copy can't be saved into the
  original beside the photo's own edit. Built: the photo's own edit goes into the original; a copy leaves through
  Export, as a photo of its own. Another way: Save from a copy duplicates the original in Photos and puts the copy's
  edit into the duplicate, so it stays revertible.
- Depth for a photo without its own map (2026-12-15): the phone uses a portrait's or photo mode's LiDAR map; for any
  other photo the server's model makes one. Depth Anything V2 Small's weights are Apache-2.0 (its larger models' are
  not) and could run on the phone through Core ML, at the cost of some 50 MB in the app.
- Soft proofing on the phone (2026-12-15): the web's proof (a printer profile, the intent into it, black point
  compensation, paper and ink, the gamut warning) is LittleCMS on the server. Apple's frameworks can't do it from
  Swift: a `CGContext` in the printer's space ignores the rendering intent, and the per-step intents are a variadic C
  call Swift doesn't import. Ways: LittleCMS itself (MIT) as a C target in TonaliteKit, the same CMM as the server,
  so the same proof and gamut check; or the server makes the table (a device route for `/api/proofs/{id}/table`),
  which needs a paired server; or the phone's own proof with ColorSync's default intent only and a gamut warning by
  round trip, which wouldn't be the web's.
- The photo develop's kernels: hand-written, or generated from Tonalité's WGSL, once the test of their reliability
  and speed on the iPhone is done (ONE-APP.md, "Generated against hand-written").
