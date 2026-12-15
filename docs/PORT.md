# The port

*Decided 2026-12-07 by the owner: "I want a translation to iOS rather than a different project to maintain." The
iPhone app is Tonalité's web editor (LeoSavard/tonality-editor, `web/`), on a phone, translated file by file into
SwiftUI.*

## The rule

- **The same screens, the same logic.** A screen, sheet or panel here does what the web editor's does on a phone, with
  the same words, the same order, the same defaults and the same rules (when a status reads "Unsaved", which tools the
  eye brings back, what Export remembers). The web's phone surface (`web/src/lib/surfaces/phone/`) is the reference,
  and its docs (docs/DESIGN.md, docs/STYLE.md, docs/UX-PLAN.md there) are this app's too.
- **Translated, not rewritten.** Each Swift file names the web file it translates in its header. When the web changes,
  the Swift file changes the same way; when a fix is found here, it goes back to the web file too.
- **The platform only where the web has a stand-in for it.** Photos instead of folders and Immich; PhotoKit's edit
  instead of the sidecar; the share sheet instead of a download; the Keychain instead of a cookie. Native controls
  only where the web imitates one (the system's sheets, menus, haptics).
- **Shared data is copied, not retyped.** The glossary comes from the web's own `ENTRIES` and MathML through
  `dev/sync-from-web`; anything else both read (the tool catalogue, notices, defaults) goes the same way when it
  grows.
- **The engine** (`Packages/TonaliteKit`) ports the server's math (Rust, `crates/`) to Metal and Swift, as before.

## The map

| Web (`web/src/`) | iOS (`App/Tonalite/`) | State |
|---|---|---|
| `routes/+page.svelte` (Home: Recent, folders) | `PhotosPage.swift`, `RecentStore.swift` | Home → Photos (the phone's Home has two zones since 2026-12-13, `HomeView.swift`). Recent as a grid with each edit's thumbnail; open From Photos or From Files, two buttons (the owner, 2026-12-08). Missing: selecting several, batch copy and export. Folders are the Photos library and the Files app. |
| `lib/ui/FolderBrowser.svelte`, `lib/folders.ts`, Home's recent list | `ServerPhotos.swift` (`ServerBrowser`), TonaliteKit `Server/Library.swift` | Library mode (2026-12-14): From your server, when the server grants it (`library` in the device's grants) — its roots, folders and recent photos under `/api/device/library/`; a tap opens the photo by its key. Recent as tiles with the server's thumbnails (2026-12-15); a folder's files as rows with size, date and the web's "edited" chip. No thumbnails in the folder list until the server offers one by path (asked 2026-12-15); the web shows names too. |
| `lib/proxy.ts`, `lib/engine/pack.ts` (`wb_mul`, `cam_to_work`), `crates/color/src/camera.rs` (`resolve`) | `Decode/ProxyDecode.swift`, `ColorScience/CameraColor.swift` | A server proxy (camera-native linear RGB, half floats, the clipped fraction as alpha) made the phone's working image: the as-shot white resolved as the server's `resolve` does, camera to Rec. 2020, the baseline exposure for a RAW. One matrix, through Core Image. |
| `lib/history.ts` (`GET`/`PUT …/edit`, `GET …/history`) | `Server/Library.swift`, `EditorModel.openServer`, `saveToServer`, `History(server:)` | A server photo's history is the server's: read when opened, each checkpoint a `PUT` with `base`, `checkpoint` and `session`, the history read back after each save; a merge noticed, a conflict shown per setting (`ConflictSheet`: before, theirs, yours; Keep these sends the resolution with `resolves`, Later keeps the fork). Missing: labels, deletions and checkouts sent up (they stay on the phone until the photo is closed); the half-second draft; the loupe (no file here); Export (the server's). |
| Opening a file from a folder or from Immich | `SharedInbox.swift`, `EditorModel.receive`, `Decode/ReceivedFiles.swift` | The platform's stand-in: the share sheet. Another app (Immich's share menu, Files, Mail) shares a photo; Tonalité reads it by its content, keeps it by its hash, lists it in Recent, and Export makes the photo of it (DESIGN.md, "Photos from other apps"). |
| `routes/settings/+page.svelte`, `lib/settings.ts` | `SettingsView.swift`, `AppSettings.swift` | Output space, clipping warnings, hand (left-handed on the left, right-handed on the right; on its side the tools follow the hand, the owner's note, 2026-12-08, made on the web too), then Your server. Missing: models, Immich (not on a phone). |
| `lib/modules/devices/Devices.svelte` (the server's Settings → Devices) | `ServerSettings.swift`, `YourServer.swift`, TonaliteKit `Server` | The phone's half: the QR code's `tonalite://pair` link, or the address and code typed; the token in the Keychain; the server's state; unpair. |
| `routes/help/glossary/` and `lib/glossary/` | `GlossaryView.swift`, `Resources/glossary.json` | All 40 entries with their formulas, from `dev/sync-from-web`. |
| `lib/ui/kit/Info.svelte` | `InfoButton` (`SettingsView.swift`) | In Settings, View and Match the camera. Missing: on each tool's sliders. |
| `lib/ui/kit/Chip.svelte` | `.chip()` (`Style.swift`) | Done. |
| `lib/ui/kit/Button.svelte`, `IconButton.svelte` | `.controlButton()` (`Style.swift`) | Done: quiet, panel (secondary), primary, over the photo. |
| `lib/surfaces/phone/TopBar.svelte` | `ContentView.swift` (`topBar`) | Back, name and status line, undo, redo, export. |
| `lib/editor/StatusLine.svelte`, `save-status.ts` | `ContentView.swift`, `EditorModel.status` | "Unsaved", "Saving…", "Saved". |
| `lib/surfaces/phone/OnPhoto.svelte` | `ContentView.swift` (`onPhoto`) | The column (photo alone, histogram, loupe, View) and the histogram beside it. |
| `lib/surfaces/phone/ToolSheet.svelte` | `ToolSheet` (`ContentView.swift`) | Tabs, the hand's scrolling strip, the resizable sheet. The keyboard comes up over the strip and moves nothing but the row being typed in, lifted just above it with the sheet's top cut off (the owner, 2026-12-10): the browser's own keyboard handling has no stand-in on iOS. |
| `lib/surfaces/phone/ToolStrip.svelte` | `ToolStrip` (`ContentView.swift`) | Rendering, Light, Colour, Effects, History. The other groups come with their tools. Upright, a row that fits sits against the hand's edge (the owner's note, 2026-12-09; the app's own: the web's nine groups never fit a phone, so its row always scrolls). |
| `EditorSurface.svelte` (`setClean`) | `ContentView.setClean` | The tools come back as they were. |
| `lib/editor/ViewControls.svelte` | `ViewSheet.swift` | Split against the version compared (as shot or any version, chosen in View or History), the camera's rendering beside the edit for a RAW, Match the camera, output space. Missing: focus peaking, soft proof, AF point. |
| `lib/editor/viewport.ts`, the photo's gestures in `editor.svelte.ts`, the zoom readout in `PhotoView.svelte` | TonaliteKit `Render/Viewport.swift`, `PhotoGestures.swift` | Pinch (fit to 16×), a finger pans while zoomed, double tap 100 % and back, the "N %" readout. Like the web, zoom enlarges the editing preview; the loupe shows full resolution. Press and hold shows the version compared (as shot unless another is chosen). Missing: the wheel (no wheel on a phone). |
| `lib/ui/ExportSheet.svelte`, `lib/modules/immich/ExportDestination.svelte` | `ExportSheet.swift`, `ShareSheet.swift`, `Export/Exporter.swift` | JPEG and 16-bit TIFF, sizes, colour spaces; Save to Photos (a photo of its own) or Share (the share sheet opens when the file is ready): one step, as the web's export hands the file over the moment it's made. The phone's own: Export in the sheet's top bar and the sheet at full height (the owner's report, 2026-12-08: at half height the button sat against the home indicator, and what followed it was out of sight); save the edit into the original in Photos, revert. The web's sheet on a phone has its button at the bottom too: a question for the owner. |
| `lib/ui/Histogram.svelte` | `HistogramView.swift` | Done, with the clipping marks. |
| `lib/ui/Loupe.svelte` | `LoupeView.swift` | At the top left; a tap on the photo moves it, and a drag at fit (the owner asked for a loupe that moves). |
| `lib/ui/HistoryPanel.svelte`, `tools/history/` | `HistoryPanel.swift` | The tree, drawn as the web draws it (newest at the top, a branch in its own lane), Back to original, open, name, compare, use a section of a version, delete later versions; press and hold a version to see it on the photo (made on the web too, 2026-12-08). |
| `lib/ui/Slider.svelte` | `ToneSlider.swift`, `Touches.swift` | Done. A sideways drag moves it and a vertical one scrolls the sheet (the web's `touch-action: pan-y`); fine mode ends at a touch anywhere else, as the web's does. |
| `lib/ui/CurveEditor.svelte` | `CurveEditor` (`ToolPanels.swift`) | Done (the web has one curve, no channel curves). |
| `lib/ui/TonePad.svelte` | `TonePad` (`ToolPanels.swift`) | Done, with X and Y to type on the keyboard `type="number"` gives on an iPhone (numbers and punctuation). Fine (a fifth of the pad, a line per step) is the phone's for now (the owner, 2026-12-08): not on the web yet. |
| `lib/ui/ColorWheel.svelte` | `ColorWheel` (`ToolPanels.swift`) | Done. |
| `lib/ui/ColorMixer.svelte` | `MixerPanel` (`ToolPanels.swift`) | Done: Saturation and Vibrance, the eight bands (hue, saturation, luminance). Missing: the mixer on the scene's light (`Mixer::scene`), which the translation names. |
| `lib/ui/sections/LightSection.svelte` | `.light` and `CameraToneMapRow` (`ToolPanels.swift`) | Done: the ProRAW tone map switch where the photo carries one, then the six sliders. |
| `lib/editor/catalog.ts` | `Tool.swift` | The groups and tools the engine can do yet. |
| `lib/editor/match-camera.ts` | `Match` (TonaliteKit) | Done. |
| `lib/state/edit-session.svelte.ts` | `EditorModel.swift`, `History` (TonaliteKit) | Draft, checkpoint and save timing; the history tree. |
| `lib/editor/Notices.svelte` | `EditorModel.notice` | One notice at a time. |
| `lib/ui/sections/MonoSection.svelte` (Look, black and white, grain), `lib/modules/film/StockControls.svelte` (developer, development, print), `lib/modules/film/FilmRendering.svelte` | `MonoPanel` (`ToolPanels.swift`); `Monochrome`, `Grain`, `Film` (`EditRecipe.swift`); `Spectral`, `SpectralData`, `Developer`, `DensityMap`, `ProcessTones`, `GrainNoise` and `Develop.film` (TonaliteKit, from `crates/color/src/spectral.rs`, `spectral_data.rs`, `developer.rs`, `maps.rs`, `process.rs`, `params.rs` and `shaders/develop/mono.wgsl`, `developer.wgsl`, `grain.wgsl`, `process.wgsl`, `film.wgsl`, `shaders/client/map_down.wgsl`, `density_blur.wgsl`); `DensityMapKernel` (Render) | The tool is "B&W and film", as the web's phone names it with the film module. Looks: Colour, Colour film (Amount, Interlayer effects) and Black & white: the four film types, five filters, three lights, five developers, Development N−2…N+2, the silver gelatin, cyanotype and tintype prints; Grain (Amount, Size) in colour or not. Missing from the film module: stocks (a film's datasheet as a file, imported and rendered spectrally: `crates/color/src/stock.rs`, `slide.rs`; black-and-white stocks first, from `StockControls.svelte`), halation, grain per dye layer, negatives. |
| `lib/ui/sections/CropSection.svelte`, `tools/crop/Panel.svelte` | `CropPanel.swift` | Done (2026-12-14): the proportions pill (Free, Original, 1:1, 4:5, 3:2, 16:9), swap, the turns, Mirror, Upright (Level, Vertical, Full; the line finder is `Develop/Upright.swift`, from `crates/color/src/upright.rs`, reading `PhotoRenderer.luminance`), Reset, Straighten, Vertical, Horizontal, Aspect. |
| `lib/ui/CropOverlay.svelte` | `CropOverlay.swift` | Done: the frame, the thirds, eight grips and the move, a drag stopped at the last crop inside the straightened picture. The fit reads the picture's outline (`Geometry.quad`), not `Geometry.frame`, whose auto-crop search costs 0.25 ms optimized and far more in a debug build: a corner drag asks up to twenty times a touch (the owner, 2026-12-15: corners stuttered). |
| `crates/color/src/geometry.rs` (the map, the auto crop, the fit); `shaders/server/warp.wgsl`; `lib/gpu/view.ts` (the map on screen); `editor.svelte.ts` "geometry" | `Geometry` (`Develop/Geometry.swift`); `Warp.metal`, `WarpKernel` (Render); `Present.metal` (the map on screen); `EditorModel.swift` "Crop and straighten" | Done: the same projective map on the screen, in the export and in Recent's thumbnail. The histogram still counts the whole picture, where the web's counts the output. A change to the geometry alone presents the developed picture again without developing it (`PhotoRenderer.developedFor`, 2026-12-15: the crop's guide moved in steps while straightening, each step a develop of the whole 48 MP photo). |
| `lib/ui/sections/PresenceSection.svelte`, `tools/presence/Panel.svelte` | `.presence` (`Tool.swift`: three sliders) | Done (2026-12-14): Texture, Clarity, Dehaze; all three at 0 leave no `presence` in the recipe. |
| `shaders/develop/local.wgsl`, `shaders/client/guided_*.wgsl`, `local_pack.wgsl` | `LocalMap` (`Develop/LocalMap.swift`), `LocalMap.metal`, `LocalMapKernel` (Render), `Develop.metal` | Done: both bands of the local-contrast map, Texture and Clarity as a gain from the source's own detail, on the scene's light before the light stage, as the web. Not in the density map's own pass (a developer's adjacency reads the exposure without Texture, Clarity or Dehaze). |
| `crates/engine/src/haze.rs`, `shaders/client/haze_*.wgsl`, `shaders/develop/haze.wgsl` | `HazeMap` (`Develop/Haze.swift`), `Haze.metal`, `HazeMapKernel` (Render), `Develop.metal` | Done: the dark channel prior, the airlight found on the GPU, the transmission refined by the guided filter and read at each pixel's own luminance; the map is remade when the white balance changes. |
| `lib/ui/sections/DetailSection.svelte`, `tools/detail/Panel.svelte` | `.detail` (`Tool.swift`: four sliders, in the Detail group) | Done (2026-12-15): Sharpening, Sharpening radius (0.5…2 px), Noise reduction, Colour noise reduction; nothing asked for leaves no `detail` in the recipe (the radius and iterations ride along). The web's note under the sliders: sharpening shows in the loupe and the export. |
| `crates/engine/src/detail.rs`, `crates/color/src/noise.rs`, `shaders/detail/*.wgsl`, `lib/engine/denoise.ts` | `Detail`, `DetailFilter`, `NoiseModel`, `NoiseEstimate`, `DetailNoise` (`Develop/Detail.swift`, `EditRecipe.swift`); `Detail.metal`, `DetailKernel` (Render); `PhotoRenderer.detailSource`, `Exporter.developed` | Done: the à-trous shrinkage in the stabilized opponent space (the photo's own noise model when it can be measured on its centre, else the fixed transform), Richardson–Lucy on the luminance, on the linear picture before the develop, in 768-px tiles with the engine's margin. As the web: the screen's picture is denoised only, with the noise of its proxy; the loupe's tile and the export get both, with the noise of the photo at full size (the loupe's measured once per photo, off the main thread). The loupe's tile is filtered on its own, its edges clamped: within 64 px of the loupe's border it can differ a little from the export. The strength is the same everywhere (the web's masks on `detail` come with masks). |
| `lib/ui/sections/LensSection.svelte`, `tools/lens/Panel.svelte` | `LensPanel` (`ToolPanels.swift`), `.lens` (`Tool.swift`), `EditorModel.lensProfile`, `setLens` | Done (2026-12-15): Lens correction On and Off with the file's profile named, a slider for each curve the profile has (Distortion, Chromatic aberration, Vignetting, 0…200 %), Defringe (Purple, Green, and their hue bands while on). The web's note when the lens is made to be corrected in software; a note when the file has no profile. |
| `crates/color/src/lens.rs`, `crates/raw/src/lens.rs` (its DNG part), `shaders/lens/remap.wgsl`, `shaders/client/lens.wgsl`, `shaders/client/defringe.wgsl` | `Lens`, `Defringe`, `LensCurve`, `LensProfile`, `LensModel`, `DNGOpcodes`, `DefringeFilter` (`Develop/Lens.swift`, `EditRecipe.swift`); `Lens.metal`, `LensKernel` (Render); `ImageDecoder.lensProfile`, `decodeRegion(reading:)` (Decode); `PhotoRenderer.lensSource`, `Exporter.developed` | Done: the radial model (64 knots over 1.5 half-diagonals, strengths as the server applies them, vignetting as a power), the fill zoom by bisection, the bicubic remap floored at 0 with the vignetting gain at the radius read from, the defringe in OKLab hue bands beside log-luminance edges; after Sharpening and noise and before the develop, as the engine orders them. Profiles from a DNG's WarpRectilinear (OpcodeList3) and FixVignetteRadial (either list), the optical centre turned with the file's orientation. The loupe decodes its tile with the margin the remap reads (`LensModel.sourceBounds`), so its pixels are the export's; a change to the correction decodes it again. Not on the phone: Sony's and Fujifilm's tables, lensfun. |
| `lib/ui/sections/RetouchSection.svelte`, `editor/PhotoView.svelte` (the spot marks), `editor/retouch.ts` | `RetouchPanel` (`ToolPanels.swift`), `RetouchOverlay.swift`, `.retouch` (`Tool.swift`), `EditorModel` ("Retouch"), `PhotoGestures` (a tap adds a spot) | Done (2026-12-15): Heal, Clone and Red eye chips (tap again to disarm), the section's words in full, Size (0.2…10 % of the long edge, evenly in ratio), Feather and Opacity setting the selected spot or the next, the spots' list with × to remove; over the photo a solid circle on each spot and a dashed one on its source, both dragged by a handle; the source chosen as the web chooses it (`RetouchFilter.chooseSource`, on the picture's luminance at 512). |
| `crates/engine/src/retouch.rs`, `shaders/client/retouch.wgsl`, `crates/color/src/params.rs` (`Spot`) | `Spot`, `SpotKind`, `PixelSpot`, `RetouchFilter` (`Develop/Retouch.swift`, `EditRecipe.swift`); `Retouch.metal`, `RetouchKernel` (Render); `PhotoRenderer.retouchSource`, `Exporter.developed` | Done: each spot over its own box into a scratch the box's size, copied back, in order, first of all the passes (then Sharpening and noise, the lens, the defringe, the develop); heal's Poisson membrane from 64 edge samples in log light, clone, red eye. The loupe's tile gets the spots that touch it, placed in the frame; heal's rim samples at the tile's edge read the edge. Red eye's test runs on the balanced decode with multipliers 1 (the server's camera light under the as-shot multipliers is the same ratio). |
| `tools/lut`, `depth`, `masks` | — | Not started: each with its engine step (docs/DESIGN.md, "Milestones"). |
| `lib/modules/masks` (model masks) | — | From the user's server first (docs/DESIGN.md, "Your own server"). |
| `lib/modules/immich`, `intake`, `copies`, `luts`, `proof`; `film` beyond colour film's curves | — | Later; Immich and intake are the server's. |

## The phone's own

| Swift | What | Notes |
|---|---|---|
| `Camera.swift` | The camera button on Recent, Photo and Video modes, Capture's `CameraHost` (where takes go, the session's log) | From Tonalité NLE's OpenGateLab (`OpenGateLabApp.swift`, `Lab.swift`). No web counterpart. |
| `PhotoCamera.swift` | Photo mode: the sensor's mosaic of one moment as a DNG, the LiDAR's depth inside, optionally three cameras at once; the last shot opens in the editor | No web counterpart (docs/PHOTO-MODE.md). Capture's `StillCamera`, Still's `ShotWriter`. Missing: sending shots to the server (where photos go is the owner's call). |
| `PhotoExposure.swift` | Photo mode's Shutter and ISO, long exposures | No web counterpart (docs/PHOTO-MODE.md). |
| `PhotoPanorama.swift` | The guided panorama: one lens, the phone's motion, the map of frames and targets, Hold and Auto; Merge (Stitch) | No web counterpart (docs/PANORAMA.md). Still's `PanoramaGuide`, `Panorama`; Stitch's `Merge`. |
| `MergePhotos.swift` | Merge photos taken before: photos from Photos or Files placed by their pictures and merged into one DNG (PhotoMerge) | No web counterpart (docs/PANORAMA.md, "From photos taken before"). |
| `TakesView.swift` | Takes: develop on the phone, send to your server, where each take and each of its files is; a take's page with Develop this take, Share and Save to Photos for what was developed, Send, Free up space (only once the server has checked the take) and Delete | From OpenGateLab's Takes, with Server's `FootageQueue`. The server's side is tonality-editor's `crates/api/src/footage.rs`. A send the person starts goes on in the background as a continued processing task; one the app starts by itself (the rules below) runs while the app is open. Missing: a background `URLSession`, for sends iOS lets run for hours. |
| `ServerJobs.swift` | A take developed on your server, a clip rendered there through its edit: the job polled, the film brought back by a background download, a notification when it is back | No web counterpart (docs/SERVER-OFFLOAD.md, "In the app"): the web editor is the server's own client. TonaliteKit's `Server/Video.swift` (the routes, `Capabilities.video`) and `Server/EditTranslation.swift` (the recipe as the server's `EditParams`, and back). |
| `HomeView.swift` | Home: two zones, Photos and Videos, each opening its page; Glossary, Settings, the camera button | The web editor's Home is the Photos page. The owner's layout (2026-12-13, "Two zones, then a page"). `HomeNavigation` keeps where Home got to while a photo is open. |
| `VideosPage.swift` | Home → Videos: Takes, New timeline, the timelines and the clips, latest first; the camera in video mode | No web page of its own: the web NLE's project menu and footage list, as a phone's page (docs/VIDEO-EDITOR.md). |
| `VideoLibrary.swift` | The timelines, the clips (takes' films, videos brought in from Photos or Files), the clips' edits | The web NLE keeps projects and footage on the server; these are the phone's. |
| `VideoEditor.swift` | A timeline | Translated from Tonalité NLE's web editor (tonality-nle `crates/nle/web/index.html`, `app.js`; projects as `crates/nle/src/project.rs`): the viewer, Set in and Set out, Earlier, Remove, Later, the storyline with Play and Export, Exports. The phone's own: Add video (your clips, Photos, Files), Rename, Delete this timeline, Edit the clip (docs/VIDEO-EDITOR.md). Missing: the web's "The picture alone". |
| `ClipEditor.swift` | A clip's own edit: Grade, Sound (level, mute), Steadying | No web counterpart (docs/VIDEO-EDITOR.md, "A clip's own edit"). Cut's `ClipEdit`, Export's `SteadyAnalysis`; a take of the camera steadied by its phone's motion (Cut's `MotionSteadying`, "Steadying by the phone's motion"): the server can read the same `motion.csv`, `frames.csv` and `stats.json`. |
| `CameraSettingsView.swift` | Settings → Camera | From OpenGateLab's `Settings.swift`, the part a person sets; and sending by itself, off until turned on, on Wi-Fi by default (the owner's answer in tonality-nle's APP.md), or on Wi-Fi with the charger, or on any network. |

## To bring to the web editor and the server (2026-12-13)

What the phone gained on 13 December that the web editor or the server has no counterpart of yet, and where each is
written down:

- **Home in two zones** (`HomeView.swift`, `PhotosPage.swift`, `VideosPage.swift`): Photos (the web's Home: Open,
  Recent, Merge photos) and Videos (Takes, New timeline, the timelines, the clips, Add videos from Takes, Photos or
  Files); Glossary and Settings in Home's top bar; the camera button on Home and on each page. The map above.
- **A clip's own edit** (docs/VIDEO-EDITOR.md, "A clip's own edit"): grade, sound level and mute, steadying, applied
  wherever the clip is used. Kept as Cut's `ClipEdit` by clip key in `Documents/Clips/edits.json`: `grade` (a
  recipe), `grade_from`, `volume_db`, `muted`, `steady` (`times`, `dx`, `dy`, `zoom`, and for a steadying by motion
  `homographies` and `size`). The web NLE's project keeps a grade per storyline item; the phone moved it to the clip.
- **Steadying by the phone's motion** (docs/VIDEO-EDITOR.md, "Steadying by the phone's motion"): a take's
  `motion.csv`, `frames.csv` and `stats.json` (which the server already receives with a take) give each frame's turn;
  `Cut/MotionSteadying.swift` is plain Swift, the server's Rust can follow it step for step. The camera ← phone axes
  and the measured 0 ms offset are recorded there.
- **Merges as bright as the editor shows their frames** (docs/PANORAMA.md, "The merge"): a merge's BaselineExposure
  is the editor's stand-in reference (1.15) plus its headroom.
- **Merge photos' options** (docs/PANORAMA.md, "From photos taken before"): Ignore each photo's rotation, Smooth tones,
  Cut around moving things; and the placing fix for photos read large ("Placing photos read large"; only above twice `matchEdge`, for the phone's memory).
- **Seams** (docs/PANORAMA.md, "Seams: cut around what moved"): graph cuts on a grid, with each photo's detail so that
  a shaken photo gives way to a sharp one.
- **The linear DNG writer** (`Still/LinearDNG.swift`) can carry a photo's own EXIF (sub-seconds, the 35 mm focal
  length, a `UniqueCameraModel` other than "Tonalité merge") for the test sets; EXIF's tags in ascending order
  (`ExifVersion` before `DateTimeOriginal`), as TIFF asks. Merges are written as before.
- **Test sets** (docs/PANORAMA.md, "Test sets"): `TestSets/pano-trees`, 39 photos as the merge reads them, for the
  server's merge to be checked against the same photos.

The server took up the video side on 14 December (tonality-editor's docs/VIDEO.md): module `video` renders a clip
through its own edit, and the phone can send it that work. What the app needs for it, and the phone's heavy work
with no server route yet: docs/SERVER-OFFLOAD.md.

## Tools

- `web/scripts/crawl.mjs`: `App/TonaliteCrawl` and `dev/crawl` (docs/CRAWL.md), an XCUITest bundle.

## Not ported

- The desktop surface (`lib/surfaces/desktop/`), the keyboard shortcuts sheet and page zoom: a phone has none.
- Sign-in and setup (`routes/signin`, `routes/setup`): the server's. Pairing with a server replaces them.
- The folder browser (`lib/ui/FolderBrowser.svelte`) for the phone's own photos: the Photos library and the Files app are a phone's folders. For the server's photos it is ported (library mode, `ServerPhotos.swift`, 2026-12-14).
