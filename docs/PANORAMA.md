# Panoramas and merges

The owner's request (2026-12-13): "Start working on merging images, for panoramas and shots like these. I would like
a guided panorama tool that can use any of the three lenses and show thumbnails where a shot has already been taken
and store the raw DNGs in the working folder for a high resolution and high bit depth image. Exposure has to get
locked, or transitions between images need to get smoothed."

Both are built: the exposure is held from the first frame (Hold, on by default), and the merge matches what still
differs (each frame's gain, each lens's fall-off) and fades every seam.

## Taking one

`App/Tonalite/PhotoPanorama.swift`, in photo mode (docs/PHOTO-MODE.md). Panorama lit:

- **The lens**: Ultra wide, Main or Telephoto, opened alone (`StillCamera.Options.lens`), its 'btp2' frames full
  size; the main lens's chip tapped again stays the main lens, another's tapped again goes back to it. Fixed once the
  first frame is taken.
- **Hold** (on by default): the first frame holds the exposure, white and focus (`StillCamera.hold`) until Done. An
  exposure by hand (Shutter, ISO) holds as it is. Off, each frame is exposed on its own and the merge brings them
  together.
- **Auto** (on by default): after the first frame, a frame is taken when the camera looks at a target, within 5 %
  of a frame's width, and the phone has been steady (turning under 0.06 rad/s) for a third of a second.
- **The picture** has a ring in its middle and the next target's dot: bring the dot into the ring.
- **The map** under the picture: each frame's thumbnail where it looked (yaw across, growing to the left as the
  phone turns left; pitch up), turned as it was held, the camera's view now as a frame, the targets beside the frames
  as rings, the next one lit. It shows three frames' width at least, the whole way round at most.
- **Done** ends the panorama: the exposure is the camera's own again, and the panorama is the last shot; **Merge the
  panorama** under the picture merges it, and the thumbnail then opens the merge in the editor.

The targets (`Still/PanoramaGuide.swift`): rings around the world's vertical, the first at the first frame's height,
the next a frame's height less 30 % above and below while they stay off the poles; around a ring, a frame's width
less 30 %, the yaw step widened by 1/cos(pitch). The next target is the nearest to where the camera looks of those not
taken (no frame within a fifth of a frame's width of it) and beside a frame taken (within a frame and a half).

The simulator has no camera and no motion: its stand-in phone turns a step to the left after each frame, and each
frame is a made-up world all around (`Still/TestWorld.swift`), so that dev/crawl takes three frames, merges them and
opens the merge in the editor.

## The folder

`Shots/pano-<yyyyMMdd-HHmmss>/`, beside the shots:

- `001-main.dng`, `002-main.dng`, …: each frame a mosaic DNG as photo mode writes them (docs/PHOTO-MODE.md, "The
  DNG"), the lens in its name.
- `panorama.json` (`Still/Panorama.swift`), rewritten after each frame: when, the lens, whether the exposure was
  held, and for each frame its file, size, time, exposure, ISO, focal length, intrinsic matrix, field of view and
  rotation (below), with its yaw and pitch in degrees for reading.
- `merged.dng`, once merged.

## Directions

`Still/Rotation.swift`. The world: z up, against gravity; x and y level, CoreMotion's
`xArbitraryCorrectedZVertical` (its x is wherever the motion started: a panorama's frames share it, and the merge
needs no more). A camera: x along the sensor's rows, y down its columns, z out of the lens, the frame as the sensor
reads it. A frame's rotation takes a world direction to the camera's, v_c = R v_w; the direction falls on pixel
K R v_w, K the frame's intrinsics.

From the phone's motion: CoreMotion's attitude matrix, read whichever way round takes the world's down to where the
phone measures gravity (`PanoramaGuide.worldToPhone`; the documentation does not say, and a check costs nothing),
then the back camera's axes against the phone's (`Rotation.phoneToBackCamera`: the camera's x is the phone's −y, its
y the phone's −x, its z the phone's −z; held upright, a frame turns a quarter clockwise, TIFF orientation 6, which
the shots' DNGs confirm).

## The merge

`Packages/TonaliteKit/Sources/Stitch`, plain Swift, tested on Linux (`Tests/StitchTests`): `Merge.panorama(folder)`
and `Merge.shot(folder)`.

1. **Develop** (`Picture.swift`): each DNG demosaicked bilinearly (each sensel's two missing colours the mean of its
   neighbours of those colours), through its own matrix to XYZ and linear Rec. 2020 (D65), scaled by its
   `BaselineExposure` against the first frame's. Kept as 16-bit codes of the square root (up to 8, four stops over
   white): finer than the sensor near black, half a float's memory. And its luminance at full size (or halved until
   1 600 pixels on the long side), then halves down to 64 pixels.
2. **Alignment** (`Align.swift`): the phone's motion (or a three-camera shot's calibration) says roughly where each
   frame looked; each frame is turned until its luminance matches the frames already placed where they overlap, by
   their normalised correlation in tiles of 8 × 8 samples (a frame's brightness and the fall-off of its corners
   barely change across a tile). From the frame the others overlap most, outwards. A grid over ±5° on small pictures,
   then a climb on larger ones: the 27 points of a cube around the best so far fitted with a quadratic, whose top is
   tried with all three axes together (a turn about the line of sight and a tilt trade off where the overlap is to
   one side; one axis at a time stalls there), the cube halved when its middle is best. A frame whose best match
   correlates under 0.5 (a plain wall, the dark) stays where the motion or the calibration said. Both frames are compared at
   pixels of the same size: a sharp level against a blurred one leans (0.2° on the tests).
3. **Exposure** (`Photometric.swift`): each frame a gain, each lens its corners' fall-off (log: a r² + b r⁴, r from
   the middle to the half diagonal), fitted together by least squares on the logs of the luminance two frames see at
   the same points, twice, the points off the first fit by more than three times its residual left out the second
   time (a thing that moved, an edge misplaced). The first frame (or the main
   camera's) keeps a gain of 1.

   A lens's fall-off can only be told from the scene's own light where the lens sees one place at different
   distances from its middle: two frames of it overlapping, a panorama. A shot of three cameras has one frame a lens,
   all sharing their middles, and a room lit from where they look fits every lens's fall-off at once: only how the
   lenses differ is known. There the main camera's lens keeps none and the others are fitted to agree with it. Each
   lens's correction is held beyond the farthest point the overlap measured, never extrapolated; and a fall-off of
   more than 3 stops down or half a stop up there is not believed: gains alone instead.
4. **The picture** (`Stitcher.swift`): a projection, flat for a view within 55° of its middle every way (seen from
   the middle, so a view straight down or up is flat too), a cylinder
   around the vertical for a wider one, a sphere for one also more than 60° up or down from level; its pixels as fine as the frames' at their middle
   (the finest lens's, for a shot of three), at most 150 million. Each pixel is a direction; each frame that sees it
   gives its colour divided by its gain and fall-off, weighed by its distance from its own edges, squared, so that
   seams fade, and by its priority (a shot's finer lens counts more, as the square of its focal length).
5. **The merged DNG** (`Still/LinearDNG.swift`): written band by band as the picture is made, too large to hold.
   Linear Rec. 2020 (LinearRaw, the colour matrix Rec. 2020's, AsShotNeutral 1 1 1) as Tonalité writes its own
   linear DNGs (tonality-editor, `crates/raw/src/dng_write.rs`): 16-bit floats in 256² tiles, Deflate with the
   floating-point predictor (`Still/FloatTiles.swift`; Apple's Deflate, stored blocks on Linux), white 1.0 at the
   brightest value the merge holds; `BaselineExposure` brings the first frame's white back. Tonalité's server and this
   app's editor decode that layout themselves and keep its `BaselineExposure` (`Decode/LinearDNG.swift`); a 16-bit
   integer DNG they read as any other RAW, at the stand-in exposure, 1.15 stops. A small sRGB preview in its SubIFD.
   Its notes (ImageDescription) say what the merge found.

   Until 13 December the merge wrote 16-bit integers: the editor opened them at the stand-in, as many stops dark as
   the merge had headroom, and black where a fit had gone wrong (the owner's three lamp-lit shots: +18 to +21 stops,
   black but for the ultra wide's corners). The floats also keep the shadows: the old merges rounded them to 1/65 535
   of the brightest value. Deflate makes the merge about 40 % smaller (the 18:08 shot: 131 MB, 223 MB before). Core
   Image opens no DNG under about 100 kB: no merge is that small.

   **As bright as Tonalité shows its frames** (the owner's choice, 2026-12-13: "They should match Tonalité"). The
   editor shows the camera's own mosaic DNGs at the stand-in, 1.15 stops, and not at their `BaselineExposure`. A
   panorama's or a shot's merge states the stand-in plus its headroom (`Merge.editorExposure`, tested equal to
   `ImageDecoder.standInBaselineEV`), so it opens as bright as its first (or main) frame does in the editor. Before,
   it stated its frames' own exposure and opened that far from them (the 18:08 shot: a stop darker, its main frame
   stating +0.10). In another DNG reader, which keeps the frames' `BaselineExposure`, the merge and its frames differ
   by the same amount. A merge of photos taken before keeps 0: its photos were decoded as the editor shows them.

A shot of three cameras: the main camera's frame in the middle, the others placed by their calibration
(`fromMain`), then aligned on the pictures (the calibration is a degree out or so); a flat view at the finest lens's
pixels, turned as the shot was. Written as `<shot>-merged.dng` beside the frames.

### On the Mac (2026-12-13)

The tests: three frames 30° apart of the made-up world, the motion off by up to 1.8°: aligned within 0.04°, the
third frame's third more light found (+0.41 stops), the corners' fall-off within 6 %; the picture within 6 % of the
world (median). A shot of three lenses: each lens placed within 0.05°.

The phone's three-camera shot of 13 December (the ceiling, a lamp at 1.5 m): 7 282 × 5 390 in 19 s on the Mac. The
telephoto 1.7 stops and the ultra wide 0.8 under the main camera at its exposure (their apertures), the ultra wide's
corners 2.5 stops down (that figure from the fit before it was bounded: see below). At 100 %, the lamp's bar steps where the ultra wide meets the main camera: parallax, the
lenses a centimetre apart and the lamp near; a merge by rotation cannot remove it (below).

The owner's three-camera shots of a lamp-lit room (13 December, 18:04 to 18:08) merged white. The fit had given the
ultra wide's corners a fall-off of e^−14 (the main camera's e^−3.6), each agreeing with the other where they overlap
and both meaningless beyond: the merge is scaled by the brightest a corrected frame can be, so the picture fell into
the lowest codes of 16 bits and `BaselineExposure` rose by 20 stops. With the rules above the same shot merges as it
should (main none, ultra wide −3.48 at r², telephoto −1.19), in 23 s on the Mac. What is left in it: the telephoto's
frame is cooler than the main camera's (only the light is matched, not the colour), and the frames were 0.67 s apart,
so the children moved between them.

### On the iPhone 17 Pro (2026-12-13, `App/TonaliteCrawl/PhotoOnPhone.swift`, `testPanoramasAndMerges`)

The phone lay on its back, its camera to the surface: two frames with each lens, Hold on, then a shot of three
cameras, each merged on the phone. A frame takes 0.7 to 1.0 s from the shutter to the map (the DNG written, 26 MB).
The merges: the ultra wide's in 5.2 s, the main lens's in 19.8 s, the telephoto's in 45 s, three cameras' in 19.7 s.

The frames were black, which found two faults, both fixed: two frames looking straight down (pitch −88°) were merged
on a cylinder around the vertical, 16 674 × 5 542 for the main lens and the 150-million-pixel cap for the
telephoto (900 MB, hence its 45 s), where a flat view fits (the telephoto's now 3 720 × 4 690, 105 MB, 8.6 s on the
Mac); and the alignment turned black frames by up to 2.9° on correlations of 0.01 to 0.36, where it now keeps the
motion's. Pictures with something in them, by hand: next.

## From photos taken before

The owner's request (2026-12-13): "Can you make a panorama tool for images that have been shot beforehand?"

Home's **Merge photos into a panorama** (`App/Tonalite/MergePhotos.swift`): photos chosen in Photos (their originals,
a RAW where there is one) or in Files (any camera's RAW, ProRAW, HEIC, JPEG), copied into a folder of the merge's
own, ordered by when they were taken where every one says (EXIF `DateTimeOriginal` and its sub-seconds), and merged
into `Shots/merge-<time>/merged.dng`, which then opens in the editor. The engine is `PhotoMerge`
(`Packages/TonaliteKit/Sources/PhotoMerge`), plain of the app:

1. **Read**: each photo decoded as the editor decodes it (Decode's `ImageDecoder`: scene-referred, linear
   Rec. 2020, upright), in bands of 256 rows into the merge's own 16-bit picture, so a photo is never whole in
   floats. All together at most 120 million pixels, every photo reduced alike.
2. **The lens**: the focal length from EXIF's `FocalLenIn35mmFilm` (35 mm film's half diagonal, 21.63 mm, to the
   photo's); 28 mm where a photo doesn't say (the notes say so).
3. **Placing, with no motion**: each photo after the first is searched for among those placed (`Align.chain`): at
   the coarsest level, every turn that leaves a tenth of it overlapping, two pixels a step, rolled −4°, 0° or +4°;
   the three best then refined as a panorama's frames are, at every level. A photo whose best is under a correlation
   of 0.4 is put beside the one before, and the notes say so.
4. Then as a panorama's frames: exposures matched, flat, cylinder or sphere, seams faded, one linear DNG with the
   camera named where all came from one (DNG's `Make`, `Model`), its notes saying where each photo went.

Two options, on the sheet (the owner's request, 2026-12-13):

- **Ignore each photo's rotation** (off unless chosen): each photo as its sensor read it, whatever its EXIF
  `Orientation` says, and the result shown the way most of the photos said (the first of them on a tie). Pointed up
  at trees or down at the ground, a phone can't tell which way it is held, and the way it says can turn between two
  photos of one panorama while the phone did not: the owner's 39 photos of trees overhead (13 December) were decoded
  upright, so half of them were turned a quarter against the rest, and placing searches rolls of ±4° only. One
  photo was found nowhere, several kept where they were put, and the merge came out in pieces. The test
  (`RenderTests`, `photosWhoseRotationTurnedMidwayArePlacedIgnoringIt`): four DNGs, the last two saying 6 (turned a
  quarter): upright, one is found nowhere; ignoring rotation, all are placed.
- **Smooth tones** (on unless turned off): after the gains and fall-off, what is left of the photos' differences where
  they overlap (a phone's own tone curve and local adjustments in a HEIC or JPEG, a fall-off not of the form
  a r² + b r⁴, light that changed between photos) is taken out by each photo's own smooth correction: a 6 × 6 grid
  of log gains over the photo, bilinear between, fitted by least squares on the same pairs of points as the exposure,
  each grid point held to its neighbours and a little towards none, at most a stop either way
  (`Photometric.smoothed`, conjugate gradients). A pair more than 0.5 apart in log is taken for something that moved
  and left out. The test: three frames, the middle one 0.5 brighter in log on its right than its left: where they
  overlap they differ by 0.082 on average with gains alone, 0.021 smoothed. A camera panorama is smoothed too; a
  shot of three cameras is not (its lenses' differences are fitted as fall-off).

On the Mac: four photos of the made-up world, 30° apart, no order known: placed within 0.1° and merged in 2.9 s,
1.6 s of it placing. White balance is not matched between photos: each photo's own is kept, and the gains are
luminance only; photos taken with one white balance (or a RAW's as shot) merge best.

## Limits

- **Parallax**: frames are merged as if taken from one point. Near things double where frames meet: turn the phone
  about its lens, not the wrist, for a panorama of a near subject. For three cameras the lenses are a centimetre or
  two apart: things nearer than a few metres step at the seams. The depth could place them; later.
- **Memory**: each frame is developed whole (12.8 million pixels, 77 MB). Twenty main frames is 1.5 GB; the phone
  may refuse more. Frames could be read in bands instead.
- **The develop** is bilinear: soft beside the editor's. The merged DNG is what the editor grades; for its detail,
  the editor's own demosaic of each frame first (Core Image's `CIRAWFilter`) is the next step.
- **Movement** between frames (people, water, leaves) is not handled: the frames blend where they overlap.

## Next

- The merge from the editor's own develop, frame by frame (detail and noise as the editor's).
- Seams cut along the frames' quietest paths instead of blended, for things that moved.
- Depth for parallax on three-camera shots.
- The phone's measurements of a real panorama: how far the motion's rotations are from the merge's.
