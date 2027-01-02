# Photo mode

The owner's request (2026-12-13): "Start working on photo mode, same idea, full sensor mosaic, embedded depth map from
the LiDAR. Optional 3-camera shot at the same moment in time to work on a high resolution center image with a lot of
context from the wide angle." And: "Use the photo app files to test the shader comparison since they will be high
resolution, full sensor images." (docs/ONE-APP.md, step 5b.)

## What a shot is

A folder under the app's Documents, `Shots/shot-<yyyyMMdd-HHmmss>/`, which the Files app shows (On My iPhone,
Tonalité):

- `<yyyyMMdd-HHmmss>-main.dng`: the main camera's frame, the sensor's whole mosaic as the camera gave it, and the
  LiDAR's depth map inside it.
- `<yyyyMMdd-HHmmss>-ultraWide.dng`, `…-telephoto.dng`: with Three cameras, the other cameras' frames, of the same
  moment where the phone runs them together, else each just after (below, "On the iPhone 17 Pro"). The telephoto's
  is the detailed centre, the ultra wide's the context around it.
- `shot.json` (`Still/Shot.swift`): when, how the frames were matched in time (`single`, `synchronised` when every
  frame is within a millisecond of the main camera's, else `nearest`), and for each camera its frame's size and time,
  exposure, ISO, lens position, focal length, its intrinsic matrix for the frame, and where it sits against the main
  camera (`fromMain`, `AVCaptureDevice.extrinsicMatrix`: rotation, then translation in millimetres); the depth's size,
  time, its camera's intrinsics and their reference size; and notes: what the phone could not do, and why, and its
  thermal state.
- `<yyyyMMdd-HHmmss>-lidar.f16`, with depth: the LiDAR's own reading, 320 × 240 half floats (150 KB), metres, 0 where
  nothing came back ("The depth's edges").

A bracket or a burst is a folder of its own kind, `bracket-…` or `burst-…`, with a DNG for each frame: "Brackets and
bursts".

## The DNG

Written by `Still/MosaicDNG.swift` and `Still/TIFF.swift`, plain Swift, tested on Linux. Its layout follows
Tonalité's own linear DNG writer (tonality-editor's `crates/raw/src/dng_write.rs`) and the DNG 1.7 specification:

- IFD 0 is a small RGB preview (8-bit sRGB, 512 pixels on its long side), the colour tags for the whole file
  (`ColorMatrix1` = the inverse of the frame's own camera → XYZ (D65) matrix, `ProResRAW_ColorMatrix`;
  `CalibrationIlluminant1` D65; `AsShotNeutral` 1, 1, 1, as the frames come white-balanced; `BaselineExposure` =
  log₂ of the frame's gain, what the camera would multiply by for a normal exposure) and the orientation the phone
  was held in.
- Sub-IFD 1: the mosaic, 16-bit, uncompressed, CFA BGGR (`ShotWriter.pattern`), `BlackLevel` and `WhiteLevel` as the
  frame says. No lens shading correction: 'btp2' is the sensor before it, and the ultra wide's corners are far darker
  than its centre (a vignette opcode, measured per lens, is for later).
- Sub-IFD 2 (the main camera's only; of a bracket or a burst, the first frame's): the depth map, 16-bit, `NewSubfileType` 8, `PhotometricInterpretation` Depth,
  linear from `DepthNear` (0) to `DepthFar` (65535), metres, measured along the optical axis. As DNG asks, it sees
  what the mosaic sees, pixel for pixel once scaled, and has no holes (`Still/DepthRegister.swift`): the LiDAR's
  320 × 240 map, 4:3, is resampled through both cameras' intrinsics onto the mosaic's 4224 × 3024 view (335 × 240:
  the mosaic sees a little more on each side than the depth camera), and what was not measured, there and at those
  edges, is estimated from the measurements around it. A single photo's (and the main frame's of three cameras) then has
  its edges put to the picture's, at 1056 × 756 ("The depth's edges"). `shot.json` keeps the depth as measured: its size and
  intrinsics, and in `depth.reading` the file beside it with the LiDAR's own reading.

Core Image's `CIRAWFilter` reads it (the tests decode a neutral grey and check it stays neutral), so it opens in the
editor as any RAW does.

### The specifications

Both writers (this one and the merge's `Still/LinearDNG.swift`) follow the published specifications, and
`Tests/StillTests/ConformanceTests.swift` reads every directory back against them:

- **DNG 1.7.1** (Adobe; the PDF the owner gave, 2026-12-13): `DNGVersion` 1.7.1.0; `DNGBackwardVersion` the least
  Appendix A allows: 1.2.0.0 for the camera's (`PreviewColorSpace`, sRGB on each RGB preview, needs 1.2, and depth
  maps "should not increase" it), 1.4.0.0 for a merge's (floating-point samples and Deflate); `UniqueCameraModel`, `ColorMatrix1` and `Orientation` in IFD 0; the CFA image's `CFARepeatPatternDim`,
  `CFAPattern`, `BlackLevel` and `WhiteLevel`; the depth map's tags in IFD 0, the map as above.
- **TIFF 6.0**: directories with their tags in ascending order, every directory and every value of more than four
  bytes on a word boundary, ASCII 7-bit and ended by a NUL, and every image's `XResolution`, `YResolution` and
  `ResolutionUnit` (72 per inch: the file has no print size). Text outside ASCII is spelled in ASCII, not dropped:
  "Tonalité" is written "Tonalite", "°" " deg", "→" "->".
- **TIFF/EP** (ISO 12234-2): the CFA image's `CFARepeatPatternDim` and `CFAPattern`, `Make` and `Model` in IFD 0.
- **EXIF 2.32** (CIPA DC-008): an Exif IFD, pointed at from IFD 0 (`ExifIFDPointer`; DNG prefers it to TIFF/EP's
  tags in IFD 0), with `ExifVersion` "0232", the exposure time, ISO, the focal length and its 35 mm equivalent, and
  when the shot was taken; a merge's, when its first frame or photo was taken.

A merge of photos taken before names the camera they all came from (`Make`, `Model`), or none when they differ.

## The camera

`Capture/StillCamera.swift`. Each camera runs its largest 'btp2' format, the same frames a take records, at the
highest rate up to 30 they all hold; where the phone says three cameras cost too much (`hardwareCost`,
`systemPressureCost`), a lower rate, then smaller formats for the ultra wide and telephoto, then for the main camera
too, each try's formats and cost in the note. Where no 'btp2' format may run beside another camera at all:

1. **Through the triple camera**, if it gives 'btp2': one session, the shutter switching lens by zoom (telephoto,
   main, ultra wide), no fallback to another lens. The iPhone 17 Pro's triple camera has no 'btp2' format.
2. **One after another, swapped in**: the main camera runs alone, and the shutter swaps each lens's input into the
   running session in turn, **telephoto, main, ultra wide**, each lens's format set when the camera opened, all at
   the exposure time, ISO and white the main camera had when the shutter was pressed (within what each holds). Then
   the main camera back on its own exposure and white, and the depth. The full mosaic of every lens, not of one
   moment. The
shutter keeps the first frame each camera gives after it is pressed. With one camera, the exposure may stretch to
1/15 s in the dark (the preview slows to 15 frames a second) rather than the ISO climbing; several cameras keep one
fixed rate.

The depth, the first way the phone allows:

1. **Through the LiDAR camera**: where the LiDAR camera gives 'btp2' frames itself, it is the main camera, and frames
   and depth come from one camera at once.
2. **Beside**: the LiDAR camera runs beside the cameras in the same session.
3. **Just after**: the LiDAR camera alone, the cameras' session stopped for it, a second or so after the frames
   (the scanner's fourth map is kept: the first are thin). For a still scene, the same depth.

The notes in `shot.json` say what was asked, what ran and why.

### The cameras back after the depth

The owner, 2026-12-23 (iPhone 17 Pro, three cameras and Depth): "the preview completely stopped moving every time I
tried a depth photo […] pressing the shutter again does not seem to work". The depth was saved; the cameras' session,
started again after the LiDAR's with nothing to check it, had not come back. Now (`Still/SessionRestart.swift`, tested
on a stand-in camera; `StillCamera.depthAloneAndBack`):

- First (2026-12-24, `StillCamera.depthSwappedIn`), the session is not stopped at all: the LiDAR camera is swapped into
  it in the camera's place, as the lenses are one after another, and swapped back after its fourth map. With the stop
  and start below, five shots of five on the owner's phone said "the cameras did not come back: start 1: not running in
  1.5 s; start 2: not running in 1.5 s", while each lens swapped in was there in under half a second. The notes say
  `after the depth: the camera swapped back, frames again … ms after it left`. Not yet seen on a phone. What follows is
  for when the swap is refused or gives no frame.
- The LiDAR's session is stopped and its camera taken out of it before the cameras' session starts again.
- The cameras' session is started and must run and hand over a frame within 1.5 s; if not, it is stopped, left 0.3 s,
  and started once more. The shot's notes say how it went: `after the depth: the cameras back in 240 ms`, or
  `start 1: running, but no frame in 1.5 s; then back in 2100 ms, at start 2`, or `the cameras did not come back: …`.
  The app's log has the same line (`photo: after the depth: …`).
- The session is watched (`AVCaptureSessionRuntimeError`, interruptions): after an error or an interruption's end
  it is brought back the same way; what happened goes in the log and the next shot's notes.
- Before every shutter (photo, three cameras, bracket, burst, long exposure, a panorama's direction) a session that
  has given no frame for a second (or three frames' time) is brought back first, noted `before the shot: …`.
- When it cannot be, the screen says so under the picture ("The camera did not come back after the depth. Tap Start
  the camera again, or leave photo mode and come back to it.") with **Start the camera again** (`photo.restart`),
  which opens the camera afresh. The shot already taken is kept.

### On the iPhone 17 Pro (2026-12-13, `App/TonaliteCrawl/PhotoOnPhone.swift`)

The UI test shoots three times on the phone (main and depth; three cameras and depth; three cameras alone) and prints
what each shot's notes say. What it found:

- **Main camera**: 4224 × 3024 'btp2' at 30 a second (the binned open gate: no 48 MP 'btp2' format), the frame 10–33 ms
  after the shutter. In a dim room, 1/15 s at ISO 1600–2500 with the 1/15 s floor; 1/30 s at ISO 3200 without.
- **Depth**: just after (way 3), 320 × 240, about 0.6 s after the main camera's frame. (With the telephoto too since
  2026-12-24: "Depth with the telephoto" below.) The LiDAR camera gives no
  'btp2' frames and runs beside none of the cameras in 'btp2'.
- **Three cameras**: no 'btp2' format of any lens may run beside another camera (`isMultiCamSupported`: main 0 of 3,
  ultra wide 0 of 2, telephoto 0 of 2), at any rate. The triple camera's photo output does give each lens's photo of
  one moment (`isVirtualDeviceConstituentPhotoDeliverySupported`), but processed only: no Bayer RAW, no ProRAW for
  them, and the triple camera has no 'btp2' format, so no switching by zoom either. So one after another, swapped
  in: the telephoto's frame 0.47 s after the shutter, the main camera's 1.24 s, the ultra wide's 1.75 s, all three
  within 1.2–1.3 s, each 4224 × 3024; a swap is 350–500 ms of it, the session reconnecting. (First tried: each lens
  in a session of its own, started after the main camera's frame: 0.85 s and 1.55 s after it, 2.9 s with the depth.)
- **One white for the three**: frames come white-balanced, and a lens just started has not found its white yet (its
  first frames, read either way, gave the wall a colour the main camera's did not). So each lens holds the main
  camera's white point at the shutter (`temperatureAndTintValues`, then that lens's own gains): 4931 K, tint 11 on
  the test wall. Just after the depth's stop and start of the session the main camera's gains are 0 (no white yet):
  the shutter waits up to half a second, else each lens finds its own, with a note.
- **The ultra wide's and telephoto's pattern**: their frames say `ProResRAW_BayerPattern` 0, the main camera's 3. With
  the white held, a white wall's red and blue over green: main (BGGR) 1.15 and 0.88, ultra wide read as RGGB 1.13 and
  0.88, telephoto 1.04 and 0.89; read as BGGR they would be swapped. So 0 is RGGB, in the order of the names.

**Changing lens or mode** (the owner, 2026-12-31: "Can the transition between camera lenses be even faster with a shorter time before
releasing a camera thread?"). A lens has a session of its own. On the owner's phone that day, from the tap to the new picture in
colour, 0.5 to 0.75 s: iOS's stop of the old session 0.09 to 0.19 s, its start of the new one 0.16 to 0.26, 0.12 to 0.19 for the
preview's layer, 0.03 to 0.23 to the first frame on the screen. A lens swapped into the running session is no quicker (above). So:

- **The preview's layer is made before the session starts** (`StillCamera.opened`): added to one that runs, it had the session set up
  again. Measured on the owner's phone (its own test, 2027-01-01, docs/PHONE-TEST.md): 0.35 to 0.40 s from the tap to the new picture,
  0.53 at most in 96 changes; iOS's own stop (0.09 to 0.15) and start (0.17 to 0.18) are most of it. The owner: "Almost" quick enough.
- **The picture in colour is made while the camera opens** (`PhotoModel.start`), not after, and its layer has its size from the start:
  it drew nothing of the camera's first tenth of a second.
- **In the dark it was 2.2 s**: a picture nearly all black waited for thirty frames of it before it was shown, at fifteen a second. Four
  (`StillMonitor`).
- **The last picture stays, softened, until the next is on the screen** (`PhotoModel.before`), where there was black, then the
  sensor's flat grey; a second at most. "Starting the camera…" is said from 0.8 s.
- **Single, HDR, Burst and Low light with the same lens are the same camera, and it goes on** (`StillCamera.adopt`): each change of
  mode closed it and opened it again. It is still opened again where the depth is lit for one and not the other (low light takes
  none), for Three cameras and a panorama, and where Fast flash holds the camera ready.
- **A camera lets go of an exposure held by hand before it takes another format** (`FormatTaken.swift`). The video camera held ISO 12096 in
  the dark; the photo camera opened after it, whose format ends at 5184, had it set again by iOS with the frame times, which raised,
  and the app stopped (2027-01-01, in the phone's own test).
- **Each camera opened chooses its exposure, white and focus itself** (`byItself`), then has what the photo screen holds by hand. A lens
  keeps what was last held on it: the video camera's 2800 K and its focus were the photo camera's after it.
- **The video camera holds its place until its session has stopped** (`CameraHandover`), as the photo camera did: opened from it, the
  photo camera started into a session still stopping.

The simulator has no camera: its shutter writes a made-up chart (`Still/TestChart.swift`: colour patches and a grey
ramp, mosaicked as the phone's sensor is, the ultra wide's twice as wide and the telephoto's three times closer, a depth
slope), so that dev/crawl takes a shot and opens it in the editor. Its bracket and its burst are the chart's too
(`TestChart.series`, below).

## The picture in colour

`Capture/StillMonitor.swift` (the owner, 2026-12-24: "I would like the photo camera to show the colours too rather than
the flat image"). In 'btp2' the camera's own preview is flat and grey; each frame is developed ("The look" below; until
2026-12-28, drawn as the video camera's screen draws it) on a layer over that preview, which stays under it, shows until
the first of ours has been on the screen, and says where a point of the frame is. What the phone taught, the same day:

- The layer is made on the main thread. Made on another it was drawn thirty times in two seconds and shown never: black
  over a working camera.
- The telephoto's and the ultra wide's frames start with red, the main camera's with blue (`Btp2Frame.readAsBGGR`).
- `-photo.colour NO` leaves the camera's own preview alone.

## The look

The owner, 2026-12-27: "give the photo camera a preview of what a developed frame would look like, either by applying a
saved preset from the library to the viewport, or simply using the ProRAW tone map that's on by default in the editor".

- **What is shown is what opens.** `Render/LiveDevelop.swift`: each frame's sensels averaged by colour to 1056 × 756
  (`Shaders/Live.metal`), through the camera's matrix at the photo's baseline exposure to the working image the editor makes
  of the same frame's DNG, then through the editor's own develop kernel, maps and parameters, at the screen's own headroom.
  Nothing is imitated, so nothing can drift. Held to the editor's picture of the same frame by `LiveDevelopTests`; tried on
  twelve of the owner's photos of 2026-12-25, one place on one morning, the two are 0.2 to 0.5 ΔE2000 apart on average for a
  new photo and at most 1.3 with any of five edits, where the picture before this was 1.8 to 5.4 from it.
- **Developed**, the default, is a new photo as the editor opens it. The ProRAW tone map is not in it: these photos are the
  sensor's mosaic in a DNG of ours, which carries none (only a lit photo may be ProRAW).
- **A preset** is one saved in the editor's History (`PresetStore`), from the glyph beside ISO (`photo.look`); with the phone
  held sideways, a chip with its name. The photo opens with it: `App/Tonalite/PhotoLook.swift` keeps the preset's own file in
  the shot's folder (`look.json`), so the photo keeps its look whatever becomes of the preset, and what is merged there later
  has it too. The first time the photo is opened, that is the second version of its History, "Look: …", one Undo from the
  photo as it was taken (`PhotoEdit.start(look:)`). The file taken is the same with or without.
- **Not on the screen**, though the photo opens with it: what belongs to one photo or is only seen at full size
  (`EditRecipe.live`): crop, masks, retouching, the lens, depth, sharpening and noise reduction. A long exposure shows its own
  sum as it grows, plain. While fast flash holds the camera in iOS's photo format the picture is iOS's own.
- **The histogram and the waveform** read the sensor, whatever the look.
- **What it costs** is in each shot's notes (`shot.json`: "the look on the screen: … ms on the GPU a frame, … of … frames let
  go", since the look was chosen). On an Intel Mac's Radeon Pro 5500M: 2.4 ms a frame for a new photo, 8.7 with Clarity and Dehaze. **Not
  yet measured on a phone.** The edit is made into the kernel's parameters once a change, not once a frame, and the maps'
  textures are kept from one frame to the next (`MapScratch`).

## Histogram and waveform

A chip in the exposure row (the owner, 2026-12-24: "so I can tune the exposure manually if needed […] Don't load the
monitoring tool by default"). Neither shows when the camera opens, and nothing is read for them until one is chosen; the
lit one tapped again puts it out. `Still/SensorScope.swift` reads one block of the mosaic in 256 ten times a second: the
scale is stops under the sensor's clip, as the video camera's waveform's, with middle grey marked, so what it says does not
depend on the look. The waveform's left is the picture's as the phone is held.

## The library

`App/Tonalite/ShotLibrary.swift` and its page, `ShotLibraryView.swift`, on the Photos page under Recent: everything in the Shots
folder, newest first under its month, each with what it is, where it is and whether it waits to be merged.

**Finding one** (the owner, 2027-01-02: "It works fine for a small number of images, but it's getting difficult to find a specific image.
Since all the images already hold tags, we could sort and search the library using them"). What each shot's own record says is kept in
an index on the phone (`Library/ShotIndex.swift`, plain Swift with tests): its kind, lenses, day, ISO and time, depth, projection, size,
place. The search takes words, each the beginning of one of those ("burst jan", "4x iso 800", "yesterday"), a number being a whole one.
Filter unfolds rows under it: the order (newest, oldest, largest, by kind), and the kinds, lenses and places there are, those not merged
and those with depth. A shot's folder is read again only where its date or its number of files has changed.

**Several at once**: Select, then a bar at the foot says how many of those chosen each thing is for: Merge, Send, Move to the drive, Bring
to this iPhone, Delete. All takes what the search and the filters leave.

**Where each one is** (the same day: "We should also show a "external drive" icon for files stored on the external device and a phone icon for
the ones stored in the phone's folder. Images that are on the external drive should still be shown in the library, with the drive icon
turning yellow when the disk is absent and red if the disk is present but the file is not on it"). iOS tells no app that a drive has come or
gone: the page looks every four seconds. One out of reach opens as the phone keeps it, and one gone from its drive can be let go of.
For that each shot has a **large picture on the phone** ("The library preview would have to always be held in the phone's local folder
[…] only a few thousand pixels"): 2048 pixels, as its edit renders it, made by the export's own develop, one after another while nothing
else goes on, and before a shot leaves for the drive.

**A move is whole or nothing** (`Storage.move`): each shot is copied under a name the library does not read, put on the drive itself and
not in its memory, its sizes and dates checked, then named; only then is the other taken away, in one step too. Pulled out at any moment, the
drive or the phone has each shot whole, and what was left halfway is cleared when the drive is back. A merge is written the same way
(`LinearDNGWriter`): stopped halfway, half a picture stood under the merge's name and the library took it for one. A frame on a drive is
read whole and not mapped (`FileBytes`): mapped, a drive pulled out stops the app. Settings → Test this phone tries all of it
(docs/PHONE-TEST.md).

**The merges' dark screen** is a tap away while they run (`MergingScreen.swift`; the owner, the same day: "let's say at the top right of
the app, make the icon a phone display with a black screen and a progress bar"), on Home and on Photos. They go on if it is left.

**Merge while the camera is open** (Settings, both cameras' pages; the owner, 2027-01-02:
"I'm noticing a few slowdowns due to background processing, so I would like to be able to turn off merges whilst the camera is
running") is on until turned off: off, what is taken waits, and merges once the camera is closed or the app left. The queue has one
task of the system's for all it has to do, asked for while the app is still there: each merge had its own, and the second could not be
asked for once the app was gone. Home says how many wait, and the library merges all of them at once. A bracket or a burst merges by itself behind the camera (`MergeQueue.swift`),
one at a time; while the camera takes something the merge stops at its next step (`MergeGate`), and goes on a second after.
Off the screen it works in a task iOS lends it, whose progress moves every second: told of each step alone, a minute apart, iOS took it
back 1 to 38 s after the app was left, four times of four (the owner's phone, 2027-01-02; not seen yet whether that was why). When iOS takes that back (the phone hot, Stop pressed on the system's own screen), the
merge gives it up at once, stands still at its next step, and goes on from there when the app is on the screen again
(`Stitch/MergeLeave.swift`; the owner, 2026-12-31: "fix the merges"); one lent no task does the same. Until then it went on without
leave, which iOS may answer by ending the app. It has a thread of its own, none of Swift's workers.
The camera on the screen when a merge ends is told, whichever camera took the shot (`PhotoSession.merged`): one opened meanwhile
used to offer the shot for a second merge.

**The tiles' pictures** are small files of their own (`ShotPreviews.swift`; the owner, 2026-12-31: "Shouldn't previews be generated
upon the first image merge (when it's a new image) and at the time of closing the editor (for the edited images) and then
saved as a small image?"): made as a shot is taken and as it is merged, and again as the editor lets go of it, so that the library
shows a photo as it is edited. One from before has its own made the first time it is shown, from Recent's where it has one. They
are read two at a time, the last asked first, and one scrolled past before its turn is not read (`Library/PictureLine.swift`).
Until then each tile opened the shot's DNG for the small picture inside it (6 to 9 ms each on a Mac), all at once on Swift's
workers, and showed no edit.

A panorama is sent from its tile (`PanoramaSender.swift`); one the server has made a picture of has a mark until it is opened.

**Send** (the owner, 2026-12-30: "can you add the "send to server" feature that the server's phone build has? All the routes are
there"): with a server paired and its library open to the phone, each shot's tile sends its picture, the merge or the one frame, to be a photo
among the server's own. First the sheet every send has (docs/DESIGN.md, "Where files go"): what, how much, and where the server files it.
It goes by Send footage's device routes, as a panorama does (`ServerClient.sendShot`, `PanoramaSender`): in pieces that go on where they
stopped, on when the app leaves the screen, Pause stopping it; the server files it by its day and replaces nothing. The tile
then says "On your server", until the shot is merged into another picture. A shot not merged yet is merged first; its frames are not
sent. **The edit does not go with it**: the server names the key of a film it files and not of a photo, which the edit's route wants
(asked, docs/PEER.md, P-97).

## Exposure by hand

`App/Tonalite/PhotoExposure.swift`, `StillCamera.expose` and `handExposure`. Two chips, Shutter and ISO, each opening
its row of values (Final Cut Camera's two-tap menus); the chosen value tapped again is the camera's own again. The
picture shows the exposure as it is set. A shutter alone keeps the light the camera's own exposure aimed at, by the
ISO; an ISO alone by the shutter. "Aimed at": in the dark the camera's own exposure runs out of shutter and ISO and
falls short, by `exposureTargetOffset` stops; the hand's exposure makes that up.

**A slow shutter is set up on quick frames** (`ExposureByHand.preview`; the owner, 2027-01-02: "The preview in single with a long shutter
speed is very difficult to use, it should be possible to set up the shot smoothly, and if someone wanted to, they could switch to a
preview of the slow shutter below 1/15s"). With a shutter over 1/15 s by hand, a single photo's picture has frames of 1/30 or 1/15 s at
the ISO that makes them as bright, and past the highest ISO they are shown brighter (`StillCamera.lift`, five stops at most: as noisy
as that). The shot sets its own exposure as it is taken, takes the first frame that shows it, and the picture has its quick frames
again. The timer over the picture, there with such a shutter alone, shows it at the shutter's own speed. Not for a series, whose first frames
are the picture's, nor a panorama.

**A low light photo's picture is as bright as the photo will be** (`ExposureByHand.lowLightLift`; the owner, 2027-01-02: "Exposure
compensation does not apply to the preview, but it does work to change exposure"): in the dark the camera is at the end of its time
and its ISO, and a compensation changed nothing it showed. What it falls short by is now made up on the screen, two stops at most,
which is what frames of a quarter of a second reach.

**The shutter says it is at work** where the middle of the picture had a wheel (the owner, the same day): the button presses in, a light
goes round it, for as long as a photo and its depth take.

## The flash

A glyph on the picture (the owner, 2026-12-25: "the skin preserving multi tone flash in photo mode"): off, on when it is dark
, on. iOS fires the flash, and mixes its warm and cool lights for the scene, only for a photo of its own
`AVCapturePhotoOutput`; the 'btp2' frames photo mode takes otherwise have none, and the torch an app may light has one colour.
Beside those frames iOS gives no RAW photo at all (the owner's phone, 2026-12-25), so for a lit photo the photo output takes
their place in the running session, the camera in iOS's photo format, and the frames come back after it, as the LiDAR
camera is swapped in for the depth (`StillCamera.flashSwappedIn`, `FlashPhoto.swift`). The photo is the sensor's Bayer RAW, or
ProRAW where iOS offers no other, in iOS's own DNG, its `Software` made ours so that it opens at the gain it states. For a
single photo of one lens, without depth: the flash puts Depth out, and Depth the flash. Auto fires where the camera wants more
light than 1/15 s at ISO 1000: iOS's own judgement (`isFlashScene`) is the photo output's, which is not there to ask. The
shot's notes say what iOS offered, whether it fired, and how long the frames were away; a photo that could not be taken says why
on the screen. It works on the owner's phone (2026-12-25).

**Its focus** (the owner, 2026-12-26: "prioritize a manual tap on the screen and fall back to automatic"). The photo
format takes the camera's focus away, so it is set again in it, in this order: the lens where the slider holds it; else
the place last tapped (`StillCamera.tapped`), the exposure weighed there too; else the camera's own choice. The last two
are found by iOS during the flash's first lights, which is when there is light to focus by. The shot's notes say which
("the flash's focus: …"). After the photo the tapped place is the camera's focus again (it was lost before).

**The preview light** (the same day: "it's difficult to have a preview of the shot with a flash"). A bulb under the
flash's glyph while the flash is Auto or On (`photo.flash.light`, `StillCamera.setLight`): the phone's light held on at
30 %, a switch, out each time the camera opens and with the flash. The picture then shows where the flash will fall,
what will shine back and where its shadows go, and there is light to tap a subject by and for the camera to focus on
it before the shutter. It is not the flash: one colour, and far weaker, so the picture's brightness with it says
nothing of the photo's. It goes out for the photo and comes back after. With it on, Auto fires (the room measures
bright by it).

**Its time** (the same day: "capturing a picture with the flash on is very slow"). Every lit shot's notes time each
step ("the flash's steps: …") and say the camera's exposure and white before, as the photo is asked for and after.
Measured on the owner's phone, 2026-12-25 to 27, in the dark: the session's change to iOS's photo format 0.3 s; iOS's
own lights before the exposure 2.0 to 2.7 s for a camera just arrived in the format; the frames back 0.4 to 0.6 s after
the photo. From the shutter to the flash 2.5 to 2.8 s. Tried, and what came of it:

- The wait for the camera to meter in the photo format, once until 1.2 s from the shutter, now 0.3 s at most
  (`-photo.flash.settle <seconds>`): nothing gained in all, iOS's lights are as much longer.
- The focus held before the shutter (a tap's, found by the preview light): nothing gained; kept, it is the tap's focus.
- Frames held to 1/30 s in the photo format (`-photo.flash.cap YES`): the files' white wandered (AsShotNeutral is
  0.544, 1, 0.427 in every photo without it), with or without a wait for the white, and the time was no shorter the
  second day. Off.

**Fast flash** (the photo camera's settings, `photo.fastFlash`; the owner, 2026-12-27: "a separate option called fast flash,
toggled in the settings and not set by default for new users, keep our stack whole for now"). With it, while the flash
is On, the camera stays in iOS's photo format with the photo output in the frames' place (`StillCamera.settleArmed`),
so the change of format and the camera's settling in it are done before the shutter, and the shutter only asks for
the photo (`takeArmed`). Meanwhile no 'btp2' frame comes: the screen shows iOS's own preview (our colour layer is taken
off, `PhotoModel.inPhotoFormat`), the scope stands still, and a shutter or ISO held by hand waits until the frames are
back. A tap focuses and exposes as ever, the slider holds the lens, the preview light lights. Anything that needs the
frames (the flash put out, another mode, a series) has them back first (`ensureLive`, `disarm`). Off, nothing of this
runs.

On Auto it does the same once the room is dark enough for the flash (the owner, 2026-12-27: "have auto mode switch to
the iOS preview if the auto mode detects a flash is needed"): the room is judged twice a second (`judgeAuto`,
`roomWants`: the camera's exposure and the stops it falls short of its aim, which it has in either format), dark after
a second above one and a half times the mark Auto fires from, bright again after two seconds under 0.6 of it; with the
preview light on it stays dark. A photo taken while the camera is ready fires.

What it gains, on the owner's phone (2026-12-27, 24 photos with it): iOS's lights before the exposure go by how the
camera is exposing when the photo is asked for, not by how long it has been in the format. A scene it cannot see (1/15 s
at the format's top ISO, 12096): 2.1 to 2.6 s, 13 of 13. A scene lit by the preview light (ISO 1700 to 2000): 0.95 to
1.3 s, 8 of 9. Without fast flash the same day: 3.0 to 3.1 s from the shutter, and the light alone, without the camera
held in the format, 2.5 to 2.8 s. So the two go together (the owner, the same day: fast flash "decides whether the bulb
turns on automatically or not"): while the camera is held ready, the preview light is lit by itself
(`PhotoModel.readied`), and put out when the frames come back. A tap on the bulb puts it out and it stays out until a
tap lights it, the flash is put out or the camera opens again; the photo is then the slower one. A light the phone
refuses (too warm) is not an error here. On Auto the light makes the room measure brighter: bright again is then judged
from 0.15 of the mark, and never once the light alone was taken for a bright room (dark again within 6 s of its going
out: `lightFooled`).

**The photo camera's settings** (the owner, the same day): a gear on the picture, beside the notes' glyph
(`photo.settings`), opens `PhotoSettingsView` in a sheet; Settings has it too, under the video camera's. It holds what
only the photo camera has and the screen does not set: fast flash, with what was measured in its words so that a person
can choose; and Camera Control, which is both cameras' and on both pages. The video camera's page
(`CameraSettingsView`) has nothing of the photo camera's.

The video camera has the light instead (`CameraControl.setLight`): from 1 to 100 %, out each time the camera opens, and what the
phone gives when it is too warm for what was asked. iOS offers an app no beam width and no colour for it.

## Long exposures

A shutter longer than one frame may be (`StillCamera.longestFrame`: 1 s on the iPhone 17 Pro's 'btp2' formats) is a
long exposure, marked ⧗ in the row: frames as long as they may be, at the ISO that gives the whole exposure its light
(or the hand's), added sensel by sensel (`Still/Stack.swift`) until their times make the shutter. The focus and white
are held meanwhile. The picture shows the sum growing brighter, a few times a second, with the seconds and frames so
far; the shutter button, a stop square in a ring of the share done, stops it short, keeping what was added. The sum lies
as the live picture under it does, not to the horizon: with iOS's rotation locked and the phone held sideways the two differ,
and until 2026-12-30 the sum then lay across the picture. The lenses at the picture's foot are away while a shot says there how
far it is.

The DNG is one mosaic: the frames' mean in 16 bits (black and white 16 times the sensor's; the four bits more are
what averaging adds), and `BaselineExposure` the frame's gain plus log₂ of the frames, the sum's brightness.
Highlights clip where each frame clipped, so a long exposure keeps them as one frame does. `shot.json` has the frames
and each one's time (`frames`, `frameSeconds`; `exposureSeconds` their sum). Still is built with `-O` even in Debug:
the sum runs over 12.8 million sensels a frame.

On the iPhone 17 Pro (2026-12-13): 1/250 at ISO 400 exactly as asked; 2 s as two frames of 1 s; 8 s stopped at four
frames written as a 4 s exposure. The first frame comes about 2 s after the shutter: the camera leaves out three
while it changes to 1 s frames (the notes count them). No alignment yet: a tripod, or the phone set down.

**What spoiled some of them** (2026-12-29, thirteen of the owner's, 2 to 8 s at ISO 400). A tap on the picture put the camera back
on its own exposure, under the hand's numbers still on the screen. Of the five presses that followed a tap, two added a frame of a
third or half a second at ISO 5000 as one of 1 s at ISO 400, and in three iOS's camera service hung and was started again ten
seconds later (error −11819): one frame of 4, one of 8, and one photo lost. The other nine were as asked. Now
(`Still/ExposureByHand.swift`):

- A tap leaves an exposure set by hand alone. With the shutter or the ISO alone by hand, the camera meters the place tapped at its
  own pace, and the hand's is set again, the other keeping that light. It focuses as before. This is so for every photo, not a long
  exposure's alone.
- A frame is added only if its own metadata shows the exposure asked for, and is from after the press. When none does, the exposure
  is asked for again, twice at most.
- When no frame comes for three frames' time and 2 s, the camera has stopped: what was added is kept and the screen says how many
  of the frames it has; with none, it says to try again.

Not tried on the phone yet.

## Brackets and bursts

The owner (2026-12-17): "Multiple exposures could be nice", and, of what a phone's pictures lack: "On a phone, focus
depth is almost never an issue, it's more the highly compressed, grainy texture or sharp bokeh that I would like to
fix." So two series of the main camera's frames, each merged on the phone as soon as it is taken: a **bracket**, for
the light one frame cannot hold, and a **burst**, for the grain. No focus bracket. The bokeh is not this.

**Built on the Mac and the simulator (2026-12-17), the phone out of reach: nothing here has run on a phone.** What
that leaves open is at the end ("Not tried on the phone").

### The screen

**With the video camera's** (the owner, 2026-12-25). Both screens go to the display's edges. The way back is in one place, beside
the Dynamic Island (`Capture/CameraEdges.swift`); each has the other's button at the end of the shutter's row, whose controls share
the shutter's middle. Video's level of sound stands in the middle of the grey over the picture, "Standby" and the take's time at the
foot of the picture, the monitoring view behind a glyph beside the light's. The way back answers in the screen's corner and down to
the picture, and a swipe from the left edge does the same (`BackSwipe`), but while something is being taken. **Mode** is Single, HDR or Burst, one always lit, and is
not there with Three cameras. What is set by hand (the shutter, the ISO, the histogram, video's compensation, waveform and monitoring
view) and the last shot are kept while the app runs (`PhotoSession`, `CameraMemory`). **Back from the editor**, for a photo opened
from the camera, is the camera (`HomeNavigation.backToCamera`). The info glyph says what is on, its name and then what it does; what
iOS says as the camera opens is in the app's log and in `shot.json`. `CameraScreensCrawl` holds it to this; `-TonaliteVideoScreen` shows
the video camera's real screen in the simulator, with no camera behind it.

**Monitoring**, in video (the owner, 2026-12-26: "the ui swaps sides in monitoring, and the view also becomes smaller. I would like
the ui to stay put, but hide the menu options and replace them with a waveform, the audio meter stays where it was as well"). The
settings' grid keeps its place in the layout, unseen, and a waveform and what the camera reads (the rate, the shutter, the ISO, the
white) are drawn in its very frame: the picture, the level, the record button and the rest cannot move. It has a waveform whatever
Tools says, and a tap on it opens Tools. Until then it was a layout of its own, the picture smaller and the buttons across from it.

**Control Centre over the camera** (`Capture/Settling.swift`; the owner, 2026-12-27: "there's a flash of exposure being read by the
waveform and an increase in sound displayed by the meter, but it seems to be an internal reading"). iOS takes the camera and the
microphone as Control Centre comes down, and gives them back 0.2 to 0.4 s later, as it goes: the camera at its own exposure (ISO
2414 to 5180 at 1/60 s on the owner's phone, where 640 at 1/120 s was held), the microphone from nothing. In video, what was held is
set again on the first frame back, and the frames until the camera says they have it (0.6 s at most) are neither shown nor
recorded; the level shows nothing for a second, nor the peak its start left. In photo mode a shutter, an ISO, a focus or a
compensation set by hand is set again too: they were lost, and the next photo was the camera's own exposure under the hand's
numbers. The session's diary says when each was `restored`, and from which frame it was `settledFrom`.

**A tap's exposure with the shutter or the ISO by hand**, in video (`Still/SpotMeter.swift`, `CameraControl`; the owner, 2027-01-02: "With or
without focus lock, the camera exposes for the most coverage of the frame"). iOS reads the place tapped only while it chooses the whole
exposure; with a shutter of 180° held, its meter stays the whole picture's. So the place is read from the sensor's frames, one in
four: how many stops its green is over the whole frame's moves what iOS's meter says, and the ISO glides there as before. The middle,
by a double tap, is the whole picture. The compensation moves an exposure held by a long press too, at once (it waited for the
hold to be let go of). And a **lock of the focus does not outlast the camera's screen**, while a shutter, an ISO or a white left by hand
is said as the camera opens ("As you left it: …"); a tap that finds the focus locked says so.

**The focus slider** (`Capture/FocusSlider.swift`): a tap that focuses brings it at the thumb's edge (Settings, Hand), far at the
top, near at the foot with the nearest the lens goes. **Auto** stands at its far end and **Lock** at its near one, one of them lit
(the owner, 2026-12-28: "a lock button in place of the auto button […] The auto button would move to the other end of the slider. I
don't want to lock focus and exposure at the same time"). On Auto it leaves after 4 s. Lock holds the lens where the camera found the
focus, once it has stopped (`Capture/FocusLock.swift`); a finger on the slider locks it too, where it leaves it. Locked, it stays on
the picture, and a tap there sets where the camera exposes and leaves the focus: in photo as in video, where it was so already (in
photo such a tap gave the focus back to the camera until then). Auto, or Lock again, gives it back, on the place last tapped. In
photo the camera opens on Auto; in video a locked focus is kept with the other controls. A long press on the picture in video
exposes there and holds the exposure alone, which the chip at the foot says ("AE held"; "AF held" for a locked focus, "AE, AF held" for
both, each held by itself); it focuses there as a tap does. Another tap, or two for the centre, lets the exposure go; the focus put
back on Auto leaves it held.

**Held sideways** (the owner, 2026-12-25: a picture no larger than a stamp; then "not making great use of the extra space to the
right"), the picture lies as the sensor does and takes the height, the controls in a column at the hand's edge: the modes and the
scope, Shutter, ISO and Mode, then the lenses one over the other beside the shutter, where the thumb is, with the last shot and
video under it. iOS keeps as much clear at the edge without the island as at the one with it; at the right both cameras take that
strip back (`CameraEdges.used`). `testPhotoModeSideways` holds it to this, turned both ways.

**The exposure slider** (`Capture/ExposureSlider.swift`; the owner, 2026-12-31: "There also needs to be a quick way to set exposure
compensation without using the Camera Control interface"), in photo and in video: at the edge across from the focus slider, and
like it. A tap on the picture brings both; in photo its own glyph over the picture (±, or the stops once there are any) brings it
alone, and puts it away. Brighter up, three stops each way by thirds, a tick felt at each (not while a take records, whose sound
would have it); its top says the stops and gives the exposure back. It leaves four seconds after the last touch; what was set stays,
and is Camera Control's too. Not there where nothing of the exposure is the camera's: a shutter or an ISO by hand in photo, both in
video. The video camera's Exposure tile is as it was.

**The virtual horizon** (`Capture/HorizonView.swift`, the numbers in `Still/Horizon.swift`; the owner, 2026-12-31: "I like the Nikon D5's
virtual horizon that shows a plane ahead of the camera if it pitches forward and back, and that is held in a compass that shows angle
on the roll axis"), over the picture's middle in photo (a glyph beside the compensation's) and in video (Tools, Level); one
switch for both, kept. A compass with a mark each ten degrees, on which the horizon's two ends show the roll; in it the level
ground ahead, which rises as the camera points down (35° take it to the compass's edge); the camera's own wings stand still in
the middle. What is level is green, within 0.7°; the words under it say the rest ("Roll 6° · Down 9°"). The roll is from the
nearest way of holding the phone square, so a screen locked upright is level held sideways too. Within 20° of straight down or
up (`Horizon.steep`; 25° until the owner tried it, the same day: "20° rather than 25°, possibly less, but time will tell") there is
no horizon to show: a square with the paper's plane, as over a print (docs/PRINT.md, "The plane"), flat when the phone is, and
bluer the further it leans, to four tenths: what is under it is what is being framed ("a bit more see-through"). From the phone's motion at 60 a second, read only while it shows. Not in a panorama, whose own guide has the middle, and
not in the photo: only over it. The simulator's stands as it is told (`-horizon.roll 7 -horizon.pitch m9`, m for minus). `HorizonCrawl`
walks both.

**Camera Control**, the button on the phone's side (`Capture/HardwareButton.swift`; the owner, 2026-12-25), in photo and in video: a
light press shows Exposure (the compensation, three stops either way) or Focus (as the focus slider), a slide on it moves the one
shown, and a press is the shutter, as the volume buttons are (in video not while the sound is heard in headphones, whose volume
they are). In photo mode the compensation shows on its glyph over the picture, whoever set it (the exposure slider, above). Settings, Camera
has it off. The simulator has no such button: **not tried on the phone yet**.

**What a setting does** (`Capture/SettingNotes.swift`; the owner, 2026-12-26) is no longer a paragraph at a menu's foot, in photo or
in video: chosen, it is said over the picture once the menu is closed, once since the app opened, and goes by itself (4 to 12 s, by
its length). A menu keeps only what the camera reads now (180° at 30 fps is 1/60 s). The info glyph still says all that is on.

The exposure row has a third chip, at its far end, which says what the shutter takes: **Single**, unlit, until one of
its two values is lit. It opens them as Shutter and ISO open theirs: **HDR** and **Burst**, with a line saying what
each is. The lit one tapped again is a single photo as before. Lit, the chip reads HDR or Burst.

- A series is the main camera's alone: while one is lit, Three cameras is there, unlit, and tapped is a single photo
  again with it (it was away until 2026-12-24, and the owner could not find it). A series has the main camera by
  itself, so that its frames are the full size and rate whichever way this phone gives depth: where a single photo has it
  otherwise (Three cameras, the depth beside), lighting HDR or Burst opens the camera again, and so does putting it out; else
  it goes on as it is ("Changing lens or mode", above).
- Depth goes with a series (the owner, 2026-12-24; it put the series out before), and stays as it was when one is lit:
  "The depth of a series" below.
- Not with a panorama: the chip is away then, and back as it was after.
- Not with a long exposure (a shutter marked ⧗), which is neither. The shutters longer than a frame are offered to a
  single photo with one lens alone: with HDR, Burst, a panorama or Three cameras they are not in the row (the owner,
  2026-12-26: "it brings me back to the single shot mode. I would prefer that the options that are unavailable are just
  not shown"; one chosen put the chip back to Single until then). Any of those lit over a long shutter puts the shutter
  back to auto. An exposure by hand of one frame is kept: the bracket is taken about it, the burst at it.
- Two chips, HDR and Burst, were tried first: beside Shutter and ISO they need 401 points of the 370 an iPhone 17 Pro
  has, and on a row of their own, with a line under the picture saying what the lit one is, the picture lost a ninth
  of its width and the crawl's audit found text clipped.

While the frames are taken the picture says how many so far ("2 of 3 frames"), then how many are written ("8 of 8
frames, 3 saved"). The merge starts by itself, its words under the picture as a panorama's ("Reading the photos",
"Aligning", "Merging", "Writing"), and the shutter waits for it. The thumbnail then opens the
merge. Should the merge fail, the frames stay, with **Merge the bracket** (or **the burst**) to try again.

### The shot

A folder `Shots/bracket-<yyyyMMdd-HHmmss>/` or `Shots/burst-…/`:

- `<yyyyMMdd-HHmmss>-main-1.dng`, `-2`, …: each frame in the order taken, the sensor's whole mosaic as any shot's; the
  first has the depth map inside it, if Depth was lit, as a single photo does. 26 MB each from the iPhone 17 Pro's main camera: 130 to 260 MB a bracket, 207 MB a burst.
- `shot.json`: `series` (`bracket` or `burst`) and `frames`, each frame's file, time (the camera's clock, seconds),
  exposure time and ISO as its own metadata says, and `step`, the stops of time and ISO asked for (0 for a bracket's
  own; none for a burst's own). `cameras` has the one
  frame the shot is until it is merged: the first. The notes say how each frame came: what it got, how long after it
  was asked, how many frames were let go meanwhile, what the camera's limits allowed. `depth` as any shot's.
- `motion.csv`, since 2026-12-30: how the phone moved, as beside a video take (Capture's `MotionLog`: attitude, rotation rate, gravity
  and acceleration on the frames' clock, about a hundred rows a second), from a second and a half before the press until the
  frames are written; the notes say how many rows. A long exposure's folder has one too, from the press. The low light
  merge reads it ("Low light" below).
- `merged_<the folder's name>.dng`: the merge. A linear DNG (Rec. 2020, half floats) as every merge here is, not a mosaic: the frames
  stay beside it.

### A series with another lens

`StillCamera.series` and the merge take the ultra wide or the telephoto in the main camera's place (`Options.lens`), its
files under its own name, with depth for the telephoto ("Depth with the telephoto"). Their sensors begin on red where the main camera's begins on blue: a
made-up burst and bracket of each come out equally near the scene (`aSeriesOfTheOtherLensesIsAsNearTheScene`). The
telephoto's longer focal length allows a shorter shutter against a hand's shake, so its bursts are more often eight
frames of the shot's own exposure. No real series of either lens has been looked at yet.

### The depth of a series

The LiDAR's map is always taken after the last frame here (way 3 above), whatever this phone could do for a single
photo. Before the frames would be no faster, for the swap to the LiDAR camera and back is the same (the owner asked,
2026-12-24), and it would put the frames that much after the press. It is taken while the last frames are written, so
part of its time is hidden; the first frame's DNG waits for it (`ShotWriter.Series`, `depthToCome`), and is written
without one, with a note, should none come. The camera's exposure, white and focus are set again once it is back.

The merge carries a map (`Still/DepthDNG.swift`), upright and of what the picture sees, so the editor's depth works on it
as on a single photo. It is not the LiDAR's own but made of it and of the hand's shake through the frames, finer and
farther (docs/MERGES.md, "The depth of a series").

### Depth with the telephoto

The owner, 2026-12-24: "I seem to remember that the lidar can be paired with any of the three lenses, so in theory it
should be possible to capture depth for any of them?" iOS pairs it with the main lens alone, but the map is taken by itself
after the frame anyway, and iOS says where each lens sits against the main one (`fromMain`): the map's points are moved in
space onto the other lens's view (`Still/DepthRegister.swift`).

- **Telephoto**: the LiDAR sees all of its picture, with some 75 × 55 of its samples. Depth is lit with it as with the main
  lens, for a single photo and for a series.
- **Ultra wide**: the LiDAR sees the middle quarter of its picture; the rest would be guessed. No LiDAR depth: Depth goes out
  with it, and lit again brings the main lens back.

**The phone's turn between the frame and the map** is undone, for every shot with depth taken after the frame: half a degree
in the 0.6 s is two of the LiDAR's samples. Core Motion says it (`StillCamera.turned`), `shot.json` keeps it
(`depth.turned`), and the notes say it ("the phone turned 0.41° before the map, turned back"). How far the phone moved
meanwhile is not known: a few millimetres, which matter only for what is very near. What moved by itself has the depth
of where it was then.

**Checked on the owner's first eight** (2026-12-25: six of the telephoto's with depth, two of three cameras). The map's
steps lie 8 to 32 of the photo's pixels from the picture's edges, and one of the LiDAR's samples is 55 wide there. Read the
other way round, `extrinsicMatrix` would put them 260 to 390 off; not used at all, 130 to 200; the phone's turn left in, up to
187. So the matrix is read the right way, and the turn is undone the right way.

### The depth's edges

One of the LiDAR's samples is 13 of the main lens's pixels wide and 55 of the telephoto's, so the map's steps were stairs
beside the picture's edges, plain to see in the telephoto's. As a photo is written its map is now joined with the photo
(`PhotoDepth.refined`, which the app hands to `StillCamera`; docs/MERGES.md, "The depth of a series", steps 4 and after: what
a series gets, without its shake): surfaces keep the LiDAR's distances, and break where the picture has an edge. On five of
the owner's photos the stairs are gone and the steps lie on the picture's edges. 0.6 to 0.8 s on twelve cores of the Linux
machine; the notes say how long it took on the phone. Without the intrinsics that place the map, it stays the LiDAR's. A
series' first frame keeps the LiDAR's too: its merge makes a better one of all the frames.

**Where nothing came back** (the sky, what is too far, what shines) the map is still a guess from what was measured
around it: a soft ramp, too near for a far background. The DNG's map can't say so, as DNG allows no holes, so the phone now
keeps the LiDAR's own reading beside the photo (`depth.reading`). Taking every such place for far was tried on maps where
they were guessed: it puts a background behind with a clean step, but would do the same to something near that shines. To be
settled on photos that have the reading.

### What is taken, and why

`Still/Bracketing.swift` (plain Swift: the camera and the simulator's stand-in both take theirs from it), and
`StillCamera.series`.

**What the sensor gets is not what the time and ISO say** (the owner's first two brackets and burst, 2026-12-24). The
camera gives each frame a part of its ISO and leaves the rest to the DNG's BaselineExposure, another part from one
exposure to the next. By itself it had left nearly two stops: the brightest thousandth of a bright scene stood at 0.22 of the
sensor's white, and nothing was lost there. So of a bracket asked at −2 and +2 stops, the darker frame was 0.63 and 1.45
stops darker and held nothing the first had lost, and a burst's eight frames each used a fifth of the sensor's range. Since then
a series is exposed by **what its first frame's sensels show** (`Bracketing.Seen`: the brightest thousandth, and the
share from 0.8 of white, where this sensor stops being linear) and what each frame after it did (`Bracketing.Plan`).

**A bracket: three frames at the shot's own exposure, then a darker one or two only if something is too bright, then
two brighter.**

- **The first frame** is the camera's own exposure (or the hand's), taken at the press with nothing to wait for, as a
  photo is: the moment chosen. It is what the others are exposed from, and what the shot is until it is merged. **The two after it**
  cost 67 ms and no change of exposure; the merge's reference is the sharpest of the three, and frames like the
  reference say the most about its edges (docs/MERGES.md, "From the sensels": with two brighter frames after them,
  1.5 dB nearer the scene than one of each).
- **A darker frame** two stops under, by what the sensor got: an exposure set gives half a stop more than was asked, until
  one has shown what it gives. Should it still lose something, another, two stops under that, asked by what the first
  showed. None where nothing is lost: it would hold only noise.
- **Two brighter** by two and a half stops: six times the light in the shadows. By the shutter alone, no longer than two
  pixels of a held phone's shake (1/30 s) nor than a frame may be. Where that is less than a stop (a dim room, where the
  camera is there already) there are eight frames of the shot's own instead: a higher ISO is the same light.
- Of a long exposure by hand, as many frames as 0.4 s holds, two at least.
- **Under: the ISO lowered first, then the shutter shortened.** A lower ISO lets the same light in and clips two
  stops later, so the highlights are held with nothing lost in the shadows; a shorter shutter holds them by letting
  less in. In daylight, already at the lowest ISO, it is the shutter.
- Each change is the camera's custom exposure (`setExposureModeCustom`), and **a frame is taken only once its own
  metadata shows the exposure asked for** (the frame's EXIF time within a sixth of a stop, its ISO within a quarter:
  `Bracketing.shows`; "Low light", "On the phone", for why). A frame that states no exposure is taken from the moment the camera says the change is in
  place (the call's completion time); should no frame show the exposure within 1.5 s, the first after that moment
  is taken, and the notes say what it shows. The merge measures every step on the pictures in any case.
- The focus and the white balance are locked at the press, and the exposure too until the first change. After the
  last frame all three are as they were: the camera's own again, or the hand's.
- One frame is written while the camera changes to the next exposure, the rest after the last is taken.

**A burst: eight frames in a row, the last five brighter where there is room.**

- Eight frames have one frame's noise over √8 where each has its own: a stop and a half less. From a phone at rest they do
  not: the camera has averaged them over time already, and the merge takes off less (docs/MERGES.md, "From the sensels"). Sixteen would gain half a stop more for
  twice the time, the files and the merge.
- Where the brightest thousandth leaves room under 0.65 of the sensor's white, and a pixel of a held phone's shake (1/60 s)
  allows a longer shutter, five of the eight get up to that much more light, a stop at least, by the shutter alone: a third
  less noise in the dark places. What that makes too bright, the first three hold. Not with an exposure set by hand,
  which the whole burst then has; and not where there is no room: eight alike.
- At 30 frames a second, 0.27 s from the first to the last; 0.53 s in the dark, at 15. A change of exposure adds a tenth or so. The first is
  the frame after the press.
- The focus and the white are locked at the press, the exposure until it is changed (a hand's stays as set), and are as
  they were after the eighth frame. At most the eight as the camera gave them are held, 153 MB.

### The merge

`PhotoMerge.series(folder)` reads `shot.json`'s frames and merges them with the HDR merge (docs/MERGES.md), each
frame demosaicked as the editor does it: the reference is the sharpest of the first three frames, every other frame is
aligned and compared to it, and a sample too far from the reference's for their noise is left out (something moved).
Then the picture is corrected twice by the frames' own sensels (docs/MERGES.md, "From the sensels").

On the Mac (an Intel MacBook Pro, a debug build), on made-up frames, before the merge from the sensels:

| | |
|---|---|
| A burst's noise, plain Swift (`BurstTests`) | 0.352 of one frame's on a tripod, 0.264 held by hand (1/√8 is 0.354; a frame resampled onto the reference averages its own noise a little) |
| A burst of eight RAWs through the editor's decode (`aBurstOfRAWsMergesBesideThemWithItsGrainDown`) | 0.30 of one frame's grain; as bright within 0.13 %; a thing that crossed one frame left out (0.997 of the scene there) |
| The main camera's burst, 8 × 4224 × 3024 (`aSeriesOfTheChartAtACamerasSize`) | Merged whole, 4224 × 3024, in 18 s; the process held 504 MB at most |
| The main camera's bracket, 3 × 4224 × 3024 | Merged whole in 36 s, in the two passes of before 2026-12-24: the first 31 s, the second, over the same frames, 2 s. The difference is the three frames' noise being measured, slow in a debug build (docs/MERGES.md, "Limits"). 467 MB at most |
| A frame written (`ShotWriter.Series.add`) | 0.3 s; 6 to 9 s before the sensels' bytes were written in place (the Mac busy with a build each time) |

The memory is the merge's own 36 bytes for each pixel of the result (460 MB for 12.8 million), whatever the number
of frames, since one frame is read at a time, and Core Image's for the frame being decoded. The default budget
allows 20 million pixels, so the main camera's frames are merged at their full size. The merge starts after the
last frame is written, when the camera holds none.

### The simulator

No camera: the shutter writes the chart's bracket or burst (`TestChart.series`), exposed by `Bracketing` within a
made-up camera's limits (the under frame at ISO 25, the two over at 1/15 s, clipped at the sensor's white), a burst's
frames each a pixel or two off the first with a sensor's noise of their own. They merge as the camera's would.
dev/crawl takes one of each and opens each merge in the editor, then tries a series beside a long exposure;
`TONALITE_CRAWL_ONLY=SeriesCrawl dev/crawl` walks those steps alone.

The chart is a poor subject for the merge's alignment: flat patches, few corners. Its frames are placed within a
pixel or two only (20 to 55 matches a frame, some found only on pictures two or four times smaller; the merge's
notes say), so along the patches' hard edges the other frames' samples are left out as ghosts (1.2 % of a
bracket's, 2.5 % of a burst's) and the edge is fewer frames': in the editor, a pixel's raggedness there, which a
single shot of the chart does not have. It is docs/MERGES.md's "Hard edges" limit at its worst; what a real scene
shows of it is for the phone.

### Not tried on the phone

- **Whether a 'btp2' frame's metadata states its exposure**, and how many frames the camera lets go at each change:
  the bracket's notes in `shot.json` say both for every shot. If the frames state none, they are taken on the
  camera's word (above), and that is to be checked against the pictures: the merge's notes give each step as
  measured beside the step by EXIF.
- **How long a series takes now**: 0.35 s for the bracket of before, three frames and two changes of 0.13 s each; and whether
  the picture shows the exposures changing meanwhile.
- **Frames exposed by the plan**: what an exposure set gives was seen on two brackets only; the notes say what each got.
- **The depth after a series** (2026-12-24): that the camera comes back from it with its exposure, white and focus, how
  much longer the series is for it, and how far the hand moves before it.
- **What the LiDAR's map says past its range**, of a far wall and of the sky: the merge takes a reading past five metres for "at
  least so far" (docs/MERGES.md, "The depth of a series"), and has seen none.
- **The memory on the phone**, where Core Image decodes on the GPU: 504 MB is the Mac's.
- **The time**: a frame written, and the merge.
- **Core Image's own noise reduction** on these DNGs. On the made-up ones a decoded frame's grain is the sensor's
  (1.03 of it): nothing was taken off. On the phone's own frames it may differ, and a frame smoothed before the
  merge leaves the merge less to do.
- **A real scene**: a hand's shake at 1/15 s, a subject that moves through a burst, the dark.

## Low light

The owner (2026-12-29): a mode for little light. The fourth value of Mode, beside Single, HDR and Burst. The target is
the owner's own picture: 4 s by the telephoto at ISO 400, the phone on a rest. What a merge gathers goes by a frame's
time times the root of how many frames (docs/MERGES.md, "Against the owner's long exposures"): four frames of 1 s
are 2; sixteen of 1/4 s are 1; eight of 1/15 s, a burst's, 0.19. So a frame is as long as the hand allows, and the
merge is the one for little light (docs/MERGES.md, "Low light").

**On the owner's phone since 2026-12-30**: seventeen shots that day, by hand and on a rest, in several degrees of dark. What they
showed, and what was changed for it, is at the end ("On the phone"); the numbers below are as changed.

### What is taken

Decided in `Still/LowLightPlan.swift`, plain Swift with tests; `StillCamera.series(.lowLight)` carries it out.

- **The hand** is read from the gyroscope over the second that ends a quarter of a second before the press
  (`LowLightPlan.hand`; a finger lands on the screen 0.2 s before the button answers, and jolts a phone on a rest from then
  until 0.3 s after): how fast the phone turned, and how far a frame of 1, 1/2, 1/4, 1/8 and 1/15 s would have moved the
  picture (`Shake.blur`: the turn times the lens's focal length in sensels, times the share of it that moves the picture,
  0.85). The middle one of each, so that the end of an aim does not pass for the hand.
- **At rest** (it turned under 0.007 radians a second, and a frame of 1 s stays within 1.5 sensels): the shortest of 1/4,
  1/2 and 1 s whose ISO is 800 or under, 4 s of them. The owner's traces: set down, 0.001 to 0.002; held as still as a hand
  can, 0.011 to 0.027. A first frame the finger jolted is let go and another taken for it.
- **By hand**: the lens's own time at most (the telephoto 1/8 s; other lenses by the root of how much shorter they
  are: the main, the ultra wide and the front 1/4 s), and the longest time whose picture moved no more than
  4 sensels while the hand was read; down to 1/15 s. With no gyroscope, the lens's own time.
- **The white** is held for every frame, so one the camera is still looking for is waited for, a second at most
  (`WhiteTrace`), and the notes say what it was and how it had moved.
- **The light**: as bright as the camera's own exposure, so night stays night: the frame's time times its ISO is the
  camera's own. Where that asks for less than the lowest ISO (a room that is only dim) the time comes down
  instead; where it asks for more than the highest, that ISO, and the notes say by how much it is darker.
- **By hand's settings**: a shutter set by hand is the frame's time, an ISO set by hand the ISO; with an ISO alone
  the time is no longer than the camera's own light gives. Shutters longer than a frame are not offered here.
- **How many**: 4 s of frames at most and sixteen at most: 4 of 1 s, 8 of 1/2 s, 16 of 1/4 s or shorter. (Sixteen of 1/4 s
  gather the light of eight of 1/2 s, and each is moved half as far.)
- **It stops** (`LowLightPlan.stop`) at that many frames; when the frame after the last would end later than 4.5 s after the
  first began (one being exposed then is waited for); when enough steady frames are in (`Shake.enough`: with today's numbers that is the
  frames' limit, since no time by hand reaches the owner's 2 within 4 s); when the shutter is tapped, with what
  there is; and when the camera gives no frame at all for three frames' time and 2 s (`ExposureByHand.patience`),
  with what there is and the long exposure's words on the screen.
- **Only frames of the exposure asked for** are taken (`Bracketing.shows`, each frame's own metadata; a frame that
  states none, from when the camera says it is in place). When none comes, the exposure is asked again; after two, the shot begins anew by
  itself, once, with the exposure measured again and asked for three times; then the screen says so, and the diary why.
- **The frame time is changed as a shutter chosen by hand is, and no other way** (`StillCamera.expose`: the longest frame time
  raised, then the exposure; put back after): each long shutter the owner chose so was taken. A long exposure's press also
  raises the shortest, at once with the exposure; pressed while the camera exposed by itself, that is where iOS's
  camera service hung ("What spoiled some of them").
- No depth is taken, and no flash is offered: neither is on the screen.

**Memory while it shoots.** A frame is written as it comes (`ShotWriter.Series`), so the camera holds the one being
written and those that came meanwhile: 19 MB each as the sensor packs them (4224 × 3024 at 12 bits), and one
unpacked for its DNG (25 MB). A frame of 1/4 s leaves a quarter of a second to write the one before: two or three
frames, 60 to 85 MB. All sixteen (310 MB) only if the files stood still. On paper: to be measured on the phone.

### The shot

A folder `Shots/low-light-<yyyyMMdd-HHmmss>/`, as a burst's: each frame a DNG, `motion.csv`, `shot.json` with
`series` `low-light`, and the merge beside them. `cameras` has the steadiest frame, the shot until it is merged.
The notes let a shot be read off:

- `white: red 1.52, green 1.00, blue 1.93 (4900 K), moved by 1 % at most over the 3.0 s before`
- `low light: the hand turned 0.0131 rad/s over the 1.00 s before the finger; a frame would move the picture,
  sensels: 1 s 3.8, 1/2 s 2.0, 1/4 s 1.3, 1/8 s 0.7, 1/15 s 0.4 (focal length 2762 sensels, 0.85 of the turn taken to
  move the picture)`
- `low light: frames of 1/4 s at ISO 200, 16 at most, 16 steady ones enough; by hand: 1/4 s moves the picture 1.3
  sensels (4.0 allowed, 1/4 s at most for this lens)`
- `low light: each frame's shake, sensels: 2.1, 0.8, … (a frame's time taken as the end of its exposure)`
- `low light: stopped at 16 frames, the frames' limit; the first began 0.61 s after the shutter, 4.71 s in all`,
  and how many frames of another exposure were let go.

Three things were guesses until the owner shot, each in one place, and are measured now ("On the phone"): which moment of
its exposure a frame's time is (`Shake.frameTimeIs`), what the stabiliser leaves (`Shake.stabiliserLeaves`), and the rate
under which a phone is at rest (`LowLightPlan.restRate`). `LowLightPlan.handAllows` and `restISO` are judged by eye.

### The screen

Mode's menu has Low light after Burst; chosen, the chip says so and a note says "A few seconds of photos merged into
one. Hold the phone still." The flash is away, as with any series. At the press the screen says "Hold still · 0 of
16" at once, then the frames saved of how many there will be; the shutter is a stop square in a ring of the share
done, and ends it with what there is. The merge waits its turn behind the camera (`MergeQueue`), as a burst's does,
and the thumbnail opens it. In the library the shot is "Low light".

### The simulator

No camera: `TestChart.series(.lowLight)` takes what the plan asks of a phone on a rest, four frames of the chart
half a second apart, each a pixel or two off the first; the shutter button ends it early. They merge as the camera's
would. `TONALITE_CRAWL_ONLY=LowLightCrawl dev/crawl` walks it (written 2026-12-30, not run yet: the simulator was
taken); the walk has the same steps after the series'.

### On the phone (2026-12-30)

Seventeen shots by the owner, sixteen of the main lens and one of the telephoto, their frames and motion files read on a Mac.

- **It shoots**: every shot came whole. From the press to the last frame 2 to 5 s, the merge 6 to 10 s behind the camera, no
  heat, and the camera service never hung.
- **The noise is the long exposure's.** One view, on a rest, brought to one brightness, a plain part of it (of 255,
  finest noise of the light, then of red against green): low light 0.33 and 0.09, the owner's own 4 s at ISO 50 0.35 and
  0.22, a burst of eight 0.76 and 0.57, one frame of 1/2 s 1.06 and 0.79.
- **A frame's time is the end of its exposure**, not its start. How far apart the frames' pictures lie follows the gyroscope
  best with the middle of each exposure 0.12 s before its time at 1/4 s and 0.06 s before at 1/9 s. Read as the start, a
  frame's shake was the next one's, and the last frame's was never known: the merge then went by the pictures alone, in
  every shot.
- **The stabiliser takes away a fifth at most** of the hand's turn, where three fifths had been assumed: each frame's loss of
  detail against its own turn (correlation −0.9; none at all with the time as the start) says 0.65 to 1.1 is left, the
  middle one of six shots 0.82. The app asks iOS for no stabilising of these frames. `-photo.steady standard` (or
  `lowLatency`, `previewOptimized`, `auto`) at launch asks for it, to be tried: a shot's notes say what was in force. Settings,
  Test this phone, Steadying takes three photos each way (docs/PHONE-TEST.md). Tried on 2027-01-02, twelve photos: these frames
  are offered `standard` alone, and with it a frame keeps about 0.6 of the hand's turn across, against about 1.05 with none; but it
  states no intrinsics then, which the merge reads the turn by. Not used yet.
- **On a rest the finger was taken for a hand** (0.010 to 0.013 rad/s with it, 0.001 to 0.002 up to it).
- **By hand 1/2 s was too long**: the main lens's picture moved 2.4 sensels in the middle frame and 3 to 7 in the worst; at
  1/4 s 1.4 and 2.5. Sixteen frames of 1/15 s at ISO 4000 beside eight of 1/2 s at ISO 400, the same view: a plain part's
  noise 0.59 against 0.44 to 0.59, and what moved in the scene far sharper.
- **One shot was violet all over**: the camera's own white, 7 s after it opened, had blue 2.1 times and red 0.7 of what the
  same view had 26 s later, and was held for every frame. The owner's explanation, from years of pictures: orange lamps, which a
  camera takes for the light of the whole scene and corrects for too much. It fits: for that shot the camera's colour matrix
  lies towards the ones it gave under lamps indoors, and none of the other 24 taken outdoors that day does. A shot that stands
  out from those around it is what to look for; the notes and the diary say the white from now on.
- **Now and then the first press took nothing, and the next worked** (the owner, 2026-12-31: "It's only refused to grab frames at the
  start of the app, but after a single failure it starts working"). Every shot since shows how a frame says its ISO: not as asked, but as
  the nearest of the usual steps (519 as 500, 890 as 800, 2351 as 2500). Held to a sixth of a stop, an ISO midway between two steps (565,
  say, one in some 45) was shown by no frame, so all were let go; the next press asked for another. It is held to a quarter now, and every
  ISO from 25 to 12 800 is shown by its step (`SeriesTests`). That this was the failure is likely and **not proven**: it was said on
  the screen alone, and the diary had nothing. A photo not taken is in the diary now, with what was asked and what came. What the video
  camera had held on the lens may have had a part too ("Changing lens or mode", above).
- **Merged again on the Mac with all of that**, from the same frames: by hand at 1/4 s a quarter more of the finest detail at no
  more noise; at 1/9 s 5 %; where much of the scene moved, as before.

Still to try: these numbers on the phone, by hand and on a rest; 1 s frames (dark enough that 1/2 s wants over ISO 800); the
stabiliser; the ultra wide and the front; sixteen frames with the phone hot, on its charger, and what they hold in memory.

## The screen

`App/Tonalite/PhotoCamera.swift`. The picture, Panorama, Three cameras and Depth (a chip lit is on; tapped again,
off), the shutter, the last shot (tapped, its main DNG opens in the editor, or its merge) and Video. A tap on the
picture focuses and exposes there. A shot of three cameras, or a panorama, has **Merge** under the picture: one linear
DNG of them all, beside them (docs/PANORAMA.md). Panorama lit, the lenses in the top row, Options (Hold, Auto and Keep
frames, and the exposure by hand, two taps deep), the survey, the picture wall to wall with the sphere's points and
the frames taken floating in it: docs/PANORAMA.md, "Taking one". The merge runs in a continued processing task, as a
develop does, and goes on off the screen.
The top row is one row in every state (the owner, 2026-12-23: "aim for one row only", for a larger picture): close,
then Panorama, Three cameras and Depth (or, Panorama lit, the three lenses, Panorama and Options), each a symbol over
its word in small type, in a chip of the other chips' height, as Final Cut Camera's compact controls are. Where that
does not fit, the lit chips keep their word and the others show their symbol alone (the owner, 2026-12-23: "if icons
or short labels are confusing, focus on the selected mode and show its whole name"); where even that does not fit
(the largest text sizes), the symbols alone. VoiceOver reads the words either way. As word chips they needed 445
points of the 370 an iPhone 17 Pro has, and Three cameras and Depth went on a second row. The picture is as wide as
the screen, so the room the second row took goes to it: in a photo's mode, 395 × 526 points where it was 362 × 482
(the iPhone 17 Pro, default text size).

A panorama's lenses are in the top row too, between close and Panorama (the owner, 2026-12-23, questions doc I8),
each by its factor as Apple's camera writes it: **0.5×**, **1×**, **4×** on an iPhone 17 Pro (from the triple
camera's switch-over zoom factors and the factor the system shows for the ultra wide; those of the iPhone 17 Pro where
there is none, as in the simulator). The lit one, always one, has its whole name under its factor ("1×" over
"Main", "0.5×" over "Ultra wide", "4×" over "Telephoto") at every text size; VoiceOver reads the whole name
("The telephoto lens") always. The row of lenses under the exposure row is gone, and its room went to the picture:
285 × 380 points where it was 249 × 332 (default text size; 283 × 378 where it was 247 × 330 at the next), and with
Options open 249 × 332 where it was 213 × 284. With the default text size the row keeps its words whichever lens is
lit; at the next, with Ultra wide or Telephoto lit, Options shows its symbol alone (its word back when it is open).
The exposure row: Shutter, ISO, and what the shutter takes, Single, HDR or Burst ("Brackets and bursts").

## Next

- **Three cameras of one moment**: not in 'btp2' on this phone (above). The owner's wish (2026-12-13): of one moment,
  else one after another as fast as can be, telephoto first, then main, then ultra wide: what is built.
- **Faster still**: a swap is 350–500 ms. Shorter only if a later iOS lets 'btp2' run beside another camera, or the
  triple camera give 'btp2'; the probe for the second runs on each open (the notes say).
- **A colour chart** in daylight through each lens, the three DNGs side by side, and the DNG in the editor against the
  same scene from the Camera app.
- **The centre and its context**: built (docs/PANORAMA.md): the telephoto's frame placed in the ultra wide's with
  the intrinsics and `fromMain`, then aligned on the pictures themselves, at the main lens's pixels. Parallax remains
  for things near.
- **Sending shots** to the paired server: the footage intake files into the videos folder; photos belong in the
  server's photos folder. Where they go is the owner's call, with tonality-editor (docs/ONE-SERVER.md).
- **The shader comparison** (docs/ONE-APP.md, step 5b) on these DNGs: full-sensor frames, high resolution. The
  plan: docs/SHADER-COMPARISON.md.
