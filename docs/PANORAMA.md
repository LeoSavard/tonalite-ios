# Panoramas and merges

The owner's request (2026-12-13): "Start working on merging images, for panoramas and shots like these. I would like
a guided panorama tool that can use any of the three lenses and show thumbnails where a shot has already been taken
and store the raw DNGs in the working folder for a high resolution and high bit depth image. Exposure has to get
locked, or transitions between images need to get smoothed."

Both are built: the exposure is held from the first frame (Hold, on by default), and the merge matches what still
differs (each frame's gain, each lens's fall-off) and cuts its seams where the frames agree ("Seams").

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
the next a frame's height less 30 % above and below, ring after ring while they stay off the poles (one each way
until 2026-12-18; the owner wanted more rows); around a ring, a frame's width
less 30 %, the yaw step widened by 1/cos(pitch). The next target is the nearest to where the camera looks of those not
taken (no frame within a fifth of a frame's width of it) and beside a frame taken (within a frame and a half).
The overlap, the share of a frame its neighbours see too, is the lens's (`PanoramaModel.overlap`, 2026-12-19): 50 % for
the telephoto, 35 % for the main lens, 30 % for the ultra wide. The phone turns about itself, not about its lens, so a
near subject moves against the background from frame to frame; with the telephoto close to a subject the frames at
30 % were too far apart to stitch (the owner).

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
- `merged_<the folder's name>.dng`, once merged (`Shot.mergedName`; `merged.dng` until 2026-12-18).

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
into `Shots/merge-<time>/merged_<first>-<last>.dng` (`merged_IMG_0412-0419.dng`: the first photo's name and the last's
number; the owner, 2026-12-18), which then opens in the editor. The engine is `PhotoMerge`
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
4. Then as a panorama's frames: exposures matched, flat, cylinder or sphere, seams cut, one linear DNG with the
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

- **Cut around moving things** (on unless turned off): seams cut where the photos agree instead of blending every
  overlap ("Seams", below).

On the Mac: four photos of the made-up world, 30° apart, no order known: placed within 0.1° and merged in 2.9 s,
1.6 s of it placing. White balance is not matched between photos: each photo's own is kept, and the gains are
luminance only; photos taken with one white balance (or a RAW's as shot) merge best.

## HDR merge and focus stacks

Two more merges of photos taken before, each of one view rather than of a turn: a bracket into one picture that
holds every frame's light (`PhotoMerge.hdr`), and a focus stack into one picture sharp wherever a frame was
(`PhotoMerge.focusStack`). They are Tonalité's server's, translated (`Packages/TonaliteKit/Sources/MultiFrame`), and
write the same linear DNG, as bright as their reference frame in the editor. How the phone's decode relates a
photo's values to its exposure, where it clips, the memory they take and what differs from the server:
[MERGES.md](MERGES.md).

## Seams: cut around what moved

The owner (2026-12-13), of the 39 photos of trees overhead merged on the phone: "It has a lot of ghosts of branches
that have moved however. That set is extremely challenging. See if you can resolve it on the computer, sparing no
compute." Blending every overlap, a branch the wind moved between two photos shows twice, each half-transparent.
`Stitch/Seams.swift` (for photos merged and the camera's panoramas alike, `Merge.panorama`'s and `Merge.photos`'s
`cutSeams`, on by default) instead gives each place of the merge to one photo, and cuts between photos where they agree, so
that what moved is taken whole from one of them: graph-cut textures (Kwatra, Schödl, Essa, Turk, Bobick 2003), the
minimum cut by Boykov and Kolmogorov's maximum flow (2004; `Stitch/MaxFlow.swift`, written from the paper, Int64
capacities, checked against brute force on 300 random graphs).

1. **The grid**: the merge's plan in cells of a few pixels (`seamCells`, 2 million cells by default, 8 million in
   the runs below); each photo's look over the cells it covers: the log of its luminance (its exposure, fall-off and
   smoothed tones taken out), how far in from its edges, and its fine **detail** (the mean size of the Laplacian of
   its log luminance at its finest level, over the cell and two cells around).
2. **The order**: the photo that overlaps the others most first, then each the photo overlapping those laid most.
3. **Each photo cut against what is laid**: where it overlaps, a graph of the shared cells, the source keeping what
   is laid, the sink taking this photo. Between neighbouring cells, the cost of a seam there: how far apart the two
   photos are in log luminance at both cells (at most 1: a moved branch is as bad as can be wherever it is) plus a
   floor of 0.02 (shorter seams). Each cell's own cost of either side: 0.05 × how near its photo's edge it is, and
   0.1 for each unit of log detail the photo lacks against the other (at most 2 units): a shaken or out-of-focus
   photo gives way to a sharp one where the seam allows. Cells beside the laid photo alone, or this photo alone,
   pay the seam cost to leave them.
4. **Softened**: each cell's share of each photo, the mean over the cells one around it of those given to that photo
   (where it sees), up to four photos a cell; the render (`Stitcher.render`) takes a place from the photos the seams
   give it, bilinear between cells, and from the old blend only where they give it to none that sees it.

The tests (`StitchTests/SeamsTests`): a moved thing between two photos, blended, shows at 0.28 and 0.59 of its
strength in the two places; cut, at 0.00 and 1.00 (no ghost). Two photos overlapping, one shaken (a 9-pixel smear):
without the detail term, the sharp one is taken in about half the overlap (0.46, 0.54 the two ways round); with it,
about 0.8 (the seam runs near the sharp photo's edge).

### Placing photos read large (fixed 2026-12-13)

Merged on the Mac "sparing no compute" (all 39 read at 56 % of their size, 600 million pixels), 17 of the 39 were
found nowhere and the merge came apart, where the phone, at 25 %, had placed all but one. Not the rotation (honouring
it, 14 failed). `Align.refine` climbed through a fixed list of angles, [a 48th of its range, 4 pixels, 1 pixel],
skipping any not finer than the one before: a photo read at a quarter had a 48th of the range under a pixel, and
climbed 4 pixels then 1; read at a half, the 48th was 1.3 pixels, the 4 was skipped, and its climbs began at its
finest level, where a place the search found a few pixels off scores nothing in foliage (0.73 at the search, 0.05
refined). Now the climbs start at the search's own step (half the range) or after the grid (half its step), each
next half the one before, down to the picture's pixels: the same steps in angle however large the photos are read.
And a photo is refined from the search's best six places, not three (one of the trees' was its fourth); one still
found nowhere is searched again against every photo placed so far, six places each, the best twelve refined, and
taken only at a correlation of 0.55 or more (more places tried are more chances of a false one: two photos turned a
quarter, which no roll tried matches, were placed at 0.4 somewhere wrong). And the matching's largest level, when the
photo is read larger than 1600 pixels, is now filtered by a tent twice the step wide rather than a box of the step,
which aliased the needles (the refined correlations of 15 of the trees read at 40 % rose from 0.58–0.73 to
0.61–0.75). On those 15: read at 40 %, 3 found nowhere before, none after; read at 18 %, none either way.

On all 39 read at 56 % that still left one found nowhere and nine kept where the chain put them, a block of the
merge misplaced, where read at 25 % all fitted. So a photo read more than twice 1600 pixels is now **matched on its
own smaller decode** (`PhotoMerge.matchEdge`, 1600 on the long side; `Frame.match(on:)`): placed, its exposure fitted
and its seams cut on the size the matching was made for, and rendered from the large one. Such a photo is decoded
twice (the second small, quick).

At first this was any photo read larger than 1600 pixels. On the phone (its budget of 120 million pixels, the trees'
48 MP photos read at 25 %, about 2016 px long) that read every photo twice and kept levels up to 1600 px rather than
1008, about 240 MB more across 39 photos, and the merge ran out of memory while reading them (crash of 2026-12-13,
23:08, twice: `swift_abortAllocationFailure` in `Picture.oriented`). Read under twice `matchEdge`, a photo's levels
start from it halved (1008 px here, near the size matching was made for) and it is read once
(`PhotoMerge.readsSmallToMatch`, tested by `aMergeReadAtThePhonesBudgetIsReadOnce`). The trees at the phone's budget
on the Mac, before and after: all 39 placed either way, the same layout (7762 × 11464 and 7860 × 11492), 401 s and
314 s.

## Test sets

`TestSets/` holds photos for the merge, as the merge reads them (Tonalité's linear DNG, half floats in Deflate
tiles, at most 1008 pixels on the long side, each with its own orientation, maker, model, time to the sub-second and
35 mm focal length), made by `RenderTests/TestSetTests.swift`'s `aTestSetIsMadeFromPhotos` (`MAKE_TEST_SET=<folder>
MAKE_TEST_SET_OUT=TestSets/<name>`), and merged by `theTreesOverheadMergeWithEveryPhotoPlaced` (`MERGE_TEST_SETS=1`):

- **`pano-trees`** (the owner's, 13 December 2026, 39 photos, 141 MB): pines overhead, from below, an iPhone 17 Pro
  at 100 mm (35 mm equivalent; every photo's EXIF says so). Hard on purpose: needles and branches everywhere (all
  texture, nothing to tell one place from another at a glance), branches moving in the wind between photos, the
  phone's orientation flipping from 6 to 3 at IMG_4062 while the phone did not turn (pointed up, it can't tell),
  exposures over about six stops (sky to shade), and five of the photos shaken (IMG_4074, 4039, 4045, 4036, 4073:
  the least fine detail of the 39, by the mean Laplacian of their middles). Merged from the test set on the Mac
  (ignoring rotation, smooth tones, seams cut): every photo placed, 3922 × 5770, in 211 s.

The originals (48 MP DNGs, 2.4 GB) merged on the Mac, ignoring rotation, read at 56 % (600 million pixels), seams on
8 million cells:

| | Placed | Size | Time |
|---|---|---|---|
| Before (blended, 56 %) | 22 of 39, 17 found nowhere | 17050 × 8796, 68 % unseen | 6 min |
| Climbs fixed, six places, retry, sharp seams | 38 of 39, a block misplaced | 10786 × 13906 | 7 min |
| Matched on a smaller decode | **all 39** | **10078 × 14882**, 41 % unseen | 9.4 min (reading 3, placing 2.3, aligning 1.3, seams 0.2, merging 2.4) |

![The trees overhead, 39 photos merged](images/pano-trees.jpg)

The same places at full size (2000 × 1400 pixels of the merge each), the same placing, blended (left: seams off) and
cut (right):

![Blended and cut, where several photos overlap](images/pano-trees-seams-1.jpg)
![Blended and cut, a branch that moved](images/pano-trees-seams-2.jpg)
![Blended and cut, near a trunk](images/pano-trees-seams-3.jpg)

Blended, the branches the wind moved show two and three times over, half-transparent, and the shaken photos' smear
lies over the sharp ones; cut, each place is one photo, sharp where a sharp one sees it.

Where a branch moved and the photos disagree all along the overlap, the cut still has to cross it and the branch
steps at the seam (in the middle crop, lower right).

## Limits

- **Parallax**: frames are merged as if taken from one point. Near things double where frames meet: turn the phone
  about its lens, not the wrist, for a panorama of a near subject. For three cameras the lenses are a centimetre or
  two apart: things nearer than a few metres step at the seams. The depth could place them; later.
- **Memory**: each frame is developed whole (12.8 million pixels, 77 MB). Twenty main frames is 1.5 GB; the phone
  may refuse more. Frames could be read in bands instead.
- **The develop** is bilinear: soft beside the editor's. The merged DNG is what the editor grades; for its detail,
  the editor's own demosaic of each frame first (Core Image's `CIRAWFilter`) is the next step.
- **Movement** between frames (people, water, leaves): cut around where the photos agree ("Seams"); where they
  disagree everywhere (a whole tree swaying across the overlap), the cut takes the cheapest path through it and a
  branch can still step at the seam. Within one photo, a shaken photo stays shaken where no other sees it.

## Next

- The merge from the editor's own develop, frame by frame (detail and noise as the editor's).
- The seams' costs on gradients as well as luminance, and a multi-band blend across them.
- Depth for parallax on three-camera shots.
- The phone's measurements of a real panorama: how far the motion's rotations are from the merge's.
