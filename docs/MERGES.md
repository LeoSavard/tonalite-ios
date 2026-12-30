# HDR merge and focus stacks

*Tonalité for iPhone. Built 2026-12-17. The panorama is in [PANORAMA.md](PANORAMA.md).*

**The screen**: Photos → Merge photos (`MergePhotos.swift`) chooses at the top what the photos make: Panorama, HDR,
Focus stack or Printed photo ([PRINT.md](PRINT.md)). The panorama's options (rotation, smooth tones, seams) show for a panorama alone. The result goes to
Shots, in a folder named `hdr-…` or `stack-…` (a panorama's `merge-…`), and opens in the editor.

Two merges of photos taken before, each of one view: a **bracket** (the same view at several exposures) into one
picture that holds every frame's light, and a **focus stack** (the same view focused at several distances) into one
picture sharp wherever a frame was. Both are Tonalité's server's, translated: tonality-editor's `crates/merge`
(`align.rs`, `hdr.rs`, `focus.rs`, `blend.rs`, `linalg.rs`) and the `hdr`, `merge_bracket` and `stack` of
`crates/devtools/src/merge.rs`. Each writes one linear DNG, as the panorama does, which the editor opens.

Not here: HDRIs (the sphere, EXR and RGBE), and anything on the server. The camera's own brackets and bursts, taken
and merged in photo mode, are in [PHOTO-MODE.md](PHOTO-MODE.md) ("Brackets and bursts"); their merge is this one,
and frames of one exposure are a **burst**, merged by rules of its own ("A burst").

## What the app calls

`Packages/TonaliteKit/Sources/PhotoMerge/Merges.swift`:

```swift
PhotoMerge.hdr(_ sources: [Source], to url: URL, budget: Int = 120_000_000, progress:) throws -> Merge.Outcome
PhotoMerge.focusStack(_ sources: [Source], to url: URL, budget: Int = 120_000_000, progress:) throws -> Merge.Outcome
PhotoMerge.focusStack(_ sources: [Source], to url: URL, force: Bool, budget:, progress:) throws -> Merge.Outcome
PhotoMerge.series(_ folder: URL, budget: Int = 120_000_000, progress:) throws -> Merge.Outcome
```

- `series` is photo mode's: a shot folder's bracket or burst (`shot.json`'s `frames`) through `hdr`, into
  `merged_<the folder's name>.dng` beside the frames.

- `Outcome.notes` say what was done: the reference, how each photo aligned and was exposed against it, the samples
  dropped as ghosts, the pixels no frame measured, the crop, the size. They are the DNG's ImageDescription too.
- `Outcome.result`: the size, `.flat`, the DNG's BaselineExposure, nothing unseen.
- `progress` gets "Reading the photos", "Aligning", then "Merging" (a bracket or a burst) or "Finding what is sharp", "Blending" (a stack), then "Writing".
- A bracket's order does not matter: its photos are ordered by what each let in. A stack's photos are taken in the
  order they were shot (`PhotoMerge.ordered`, by EXIF's time), whatever order they are given in: neighbours in
  focus align best.
- Photos that are not one stack are refused: `MergeFailure.notOneStack(first:second:reason:)`, its description a
  sentence ("a and b don't look like one focus stack (the scene itself changed, not only its focus)"). `force: true`
  stacks them all the same (the server's `--force`), the notes saying why they did not look like one. Photos that
  don't align at all are refused either way. Fewer than two photos: `MergeFailure.tooFew`.

## Where it is

| | |
|---|---|
| `Sources/MultiFrame/` | The merges, plain Swift, tested on Linux (`Tests/MultiFrameTests`): no Core Image, a photo is a value that can be read (`Photo`). A new module rather than part of Stitch or PhotoMerge: Stitch already has an `Align`, a `Frame` and a `Merge` that mean other things (rotations, a panorama's frame), and the server's names are kept; PhotoMerge needs Core Image, so nothing in it is tested on Linux. |
| `Align.swift` | `align.rs`: `Grey`, `Feature`, `Homography` (the server's `H`), `Alignment`, `Align.features`, `matches`, `dlt`, `homography`, `refine`, `overlap`, `align`. And the phone's `Align.Pyramid`, `trusted`. |
| `HDR.swift` | `hdr.rs`: `HDR.Frame`, `HDR.Accum`, `HDR.nearWhite`, `measuredRatio`. And the phone's `HDR.Anchor`, `agreement`, `moves`, `linearTo`, `measuredStep`. |
| `Focus.swift` | `focus.rs`: `Focus` (`add`, `depth`), `Focus.warp`, `measure`, `coarseDifference`, `moved`, `weights`; and `largestRectangle`, from `pano.rs`. |
| `Blend.swift` | `blend.rs`: `Plane`, `Blend.reduce`, `expand`, `fill`, `Bands`. |
| `Linalg.swift` | `linalg.rs`: rotations, Horn's absolute orientation, the Jacobi eigensolver, Gaussian elimination. Nothing of the two merges uses it yet (the server's panorama and HDRI do); translated with the rest. |
| `Sensels.swift`, `Refine.swift`, `Series.swift` | The phone's own: photo mode's frames as the sensor gave them, the merge corrected by them, and a folder's series into one DNG ("From the sensels"). |
| `DepthFusion.swift`, `Field.swift` | A series' depth, from the LiDAR's map and the hand's shake ("The depth of a series"); a single photo's edges (docs/PHOTO-MODE.md, "The depth's edges"). |
| `Bracket.swift`, `FocusStack.swift` | `merge.rs`'s `hdr` with `merge_bracket`, and `stack`: the merges whole, to a DNG. |
| `Photo.swift` | A photo as the merges read it, half floats (`Half`, `Decoded`), `MergeFailure`. |
| `Sources/PhotoMerge/Merges.swift` | The entry points: the phone's decode into `Photo`s. |
| `Tests/RenderTests/MergesTests.swift` | The merges through Core Image, on the Mac. |

## The photos, as the phone decodes them

The server reads a RAW's own mosaic and demosaics it into camera-native RGB, the sensor's white at 1, with a flag
where a sensel clipped. The phone has the editor's decode instead (`ImageDecoder.decodeRows`): scene-referred, linear
Rec. 2020, upright, white balanced as shot; Core Image's `CIRAWFilter` for a RAW, colour management for a HEIC or a
JPEG. What that does to a photo's values is what the merges need to know, and `Photo` says it.

**A RAW's values and its exposure.** Measured on made-up mosaics (2026-12-17, `MergesTests`'
`eachDecodeStopsMeasuringARawUnderTheMergesNearWhite`): the decode gives the sensor's values, black taken off, white
at 1, times 2 to a **baseline exposure**. That is the one the editor sets (`ImageDecoder.baselineExposure`): the
stand-in, 1.15 stops, for every other camera's RAW, whatever BaselineExposure the file states (a mosaic stating 0 and
one stating 0.7 decode alike); the file's own for a linear DNG the server decodes itself (ProRAW, a merge) and, since
2026-12-25, for a photo of Tonalité's own camera (docs/DESIGN.md, "As the preview showed it"). So:

- `Photo.white` is 2 to that: 2.22 for a camera's RAW. Divided by it, a frame's values are the sensor's own, as the
  server's are, proportional to what the frame let in: shutter × ISO / f².
- The baseline exposure the decode applies is the same for every frame of another camera's bracket and falls out of
  their ratios. A ProRAW's, and a frame's of Tonalité's own camera, is its own, a different one each photo: dividing by each photo's white takes it out.
- **The BaselineExposure a file states is part of what the frame recorded.** An iPhone's sensor gives a frame a part
  of its ISO and leaves the rest to that tag, another part each time: a bracket's three frames, at 0, −2.1 and +2.0 EV by
  shutter and ISO, stated 1.94, 0.59 and 1.41 stops and had recorded 0, −0.63 and +2.58 (the owner's first real one,
  2026-12-24). So `Photo.light` is shutter × ISO / f² over 2 to it: 0, −0.76 and +2.51 there.
- A rendered photo (HEIC, JPEG, TIFF) has its white at 1 and went through its camera's tone curve: its values are
  not proportional to the light (`Photo.linear` is false). Its merge is as good as that allows: right where the
  frames' tones agree, which the measured step makes them do in the mid-tones.

**The scale of each frame** is measured, as the server's is, EXIF only the starting guess:

1. The reference is the median of what each photo recorded by its EXIF and its BaselineExposure (`Photo.light`; the
   aperture counts only where every photo states one). Where a photo states no exposure, the photos are ordered by how bright their proxies are.
2. Outward from the reference, each frame against its neighbour a step nearer: the median ratio of their greens
   over what both expose well (`HDR.measuredStep`).
3. A step more than half of those places are within a tenth of a stop of is the frames', whatever EXIF says.
   Otherwise one more than half a stop from EXIF's is a failed measurement, and EXIF's it is. For rendered photos, a
   stop and a half: their tone curves move the tones further. With no EXIF, the measurement stands.
4. **How far up a frame is linear** is measured on the same pair (`HDR.linearTo`): from which level of the brighter
   one the step is no longer what it is lower down, by 3 % or more. From there on the frame measured nothing
   (`nearWhite`), and the notes say so. The iPhone's main camera bends from about 0.7 of its white: 6 % low at 0.75,
   12 % at 0.80, 25 % at 0.86 (both of the owner's first brackets, 2026-12-24).

A focus stack's frames are scaled the same way: a phone exposes each photo on its own (its exposure follows the
point tapped to focus), where the server's stacks come from a camera held at one exposure. The step is taken out
before the test for a scene that moved, too (`Focus.coarseDifference`'s `offset`).

## Clipped samples

What the phone's own decode does to a RAW it unpacks (a DNG of a mosaic, since v0.2.3: docs/DESIGN.md, "The RAW
decode, the server's"), measured (the same test, 2026-12-21; values over the decoded white): a sensel is measured to
the ingest's clip level (`Levels.ingestClip`: 98 % of the brightest sample, at most 98.5 % of the white), and what
clipped is rebuilt at or above it.

| The sensor's | Decoded | |
|---|---|---|
| Grey, 0.1 to 1.0, and over white | As Core Image's, below | |
| Green 0.92, red and blue low | Green 0.92 | Measured. |
| Green 1.0 or 1.5, red and blue low | Green 0.999 | At the clip level. |
| Red 0.95, green 1.2, blue 0.99 | 1.0, 0.999, 1.0 | White: no channel of it passes for a measurement. |

What Core Image does to a RAW's highlights (the RAWs the phone does not unpack, and every linear DNG), measured (the
same test, on the same mosaics; values over the decoded white):

| The sensor's | Decoded | |
|---|---|---|
| Grey, 0.1 to 1.0 | The same | Linear to the white. |
| Grey, over white | 1.0 | With no white balance to apply. With one (red × 2, blue × 1.54), a grey runs on to 2.0, where the last colour clips: those that clipped before are rebuilt from those that did not. |
| Green 0.88, red and blue low | Green 0.88 | |
| Green 0.92, 1.0, 1.5, red and blue low | Green **0.90** | A green at or above 90 % of the RAW's white is taken for clipped, whatever the black level (tried apart from the test: 0, 64, 512 of 12 bits, 2048 of 14). |
| Red 0.97, green and blue low | Red 0.97 | Red and blue alone run to the sensor's white. |
| Red 0.95, green 1.2, blue 0.99 | 0.96, 0.98, 0.98 | The clipped green is rebuilt beside red and blue, which are moved a little too: a guess, right for a white wall, and no measurement. |
| A linear DNG of floats, green 0.95 or 1.0 of its white, red and blue low | Green 0.90 | The same in the merges' own files. |

So through Core Image a decoded value measured the light only **under 90 % of the decoded white**, through the
phone's own decode under its clip level. The decision:

- **Near the decoded white, per channel**: a sample is taken for saturated when any of its three decoded values is
  at or above `Photo.nearWhite` of `Photo.white`. For a RAW (and a linear DNG) through Core Image that is **85 %**
  (`PhotoMerge.rawNearWhite`): the server's 95 %, of the 90 % where Core Image stops measuring. At the server's 95 %
  a green that reads 0.90, whatever it was, passes for a measurement and pulls the merge down: in the test bracket
  (`aBracketOfRAWsMergesAsBrightAsItsMiddleFrame`, its greens the first to clip) the greens the middle frame gives at
  0.90 come out 9.9 % under the scene's at 95 %, and within 0.05 % of it at 85 %.
- **Not the RAW's white level**: through Core Image the phone does not read a RAW's mosaic, and what it returns
  above 90 % is already rebuilt. There is no flag to read.
- **A RAW the phone unpacks carries the ingest's clip flag** (2026-12-21, v0.2.3), as the server's merge reads it
  (crates/devtools/src/merge.rs: `clipped`, the demosaic's alpha above 0; crates/merge: `clipped || v ≥
  NEAR_WHITE`). The ingest's alpha is its clip coverage: a pixel any of whose sensels (its 2 × 2) reached the clip
  level, a share of them once reduced. `MosaicDecode` keeps it beside the picture as a bit a pixel (`ClipMask`; the
  editor's picture stays opaque, as Core Image would divide the colour by an alpha), `ImageDecoder.decodeRows` gives
  it as an alpha of 0, `Photo.decoded` keeps it as a bit a pixel (`Decoded.clipped`, an eighth of a byte beside the
  six of the values, nil where none is set), and `HDR.Sampler` takes a flagged tap for saturated whatever its value.
  Without it, a frame whose clip level is under 85 % (a colour saturating short of the declared white, or a frame
  whose brightest sample is low: 98 % of it, `Levels.ingestClip`) had what the ingest rebuilt taken for a
  measurement: in `whatTheIngestRebuiltIsNoMeasurementInAMerge` (a green saturating at 70 % of the declared white),
  the middle frame's lamp, rebuilt at 0.70 of white, pulled the merged lamp 56 % under the scene's beside the dark
  frame that measured it; flagged, it is 0.05 % from it.
  The value test stays **85 %** for these RAWs too: the server's 95 % is of camera-native RGB, the phone's decoded
  values are Rec. 2020 after the camera's matrix (a follow-up: test in the camera's RGB, as `clipSpace` does for a
  rendered photo).
- Each of the four pixels a bilinear sample is made of is tested (the server flags a sample when any of its four
  was flagged): a sample that touches a saturated pixel measured nothing.
- **A rendered photo clips in its own primaries**, not in Rec. 2020's: sRGB's red at its most is 0.63 of Rec. 2020's
  red, and would pass. `Photo.clipSpace` (from the file's colour space, `PhotoMerge.clipSpace`) takes a decoded value
  back to the photo's own RGB, where 95 % is looked for. Test: a red sign at 1.5 × the middle frame's white, in
  sRGB TIFFs, comes out within 0.1 % of the scene's red. A HEIC's gain map is applied by the decode; what it lifts
  over 1 is taken for saturated and left to a darker frame.
- Not checked camera by camera: after the camera's matrix, a channel clipped alone could decode under 85 % of white
  if its own colour weighed little in the Rec. 2020 channel it mostly becomes. On the made-up cameras (colours as
  Rec. 2020's, and as sRGB's) a lone clipped green decodes at 0.90 and 0.87.

**The merge's own file** keeps its brightest value at 85 % of the file's white (`Bracket.peakShare`), for the same
reason: the editor opens it through Core Image, which would take the top tenth of its greens for clipped.

## The HDR merge

`Bracket.merge` (`merge_bracket`, then `hdr`'s writing):

1. **Proxies**: each photo read at 1600 pixels on the long side, and its log₂ luminance (the mean of the three
   channels over its white, floored 12 stops under).
2. **Aligned to the reference** (`Align`): FAST corners spread over a grid, steered BRIEF, Hamming matches with the
   ratio test and a cross-check, a homography by RANSAC over the four-point DLT, refitted on its inliers. On log
   luminance an exposure difference is an offset, which corners and comparisons ignore. A frame whose alignment is
   not to be believed is taken as it is, and the notes say so.
3. **Its exposure step** measured (above), on the proxies.
4. **One pass, the reference first**, then the darker frames, nearest first, then the brighter ones: each read at full
   size, one at a time, its noise measured (σ² = gain·v + read, `Develop`'s `NoiseEstimate` on the luminance of its
   centre, three times that for a channel; the server's stand-in where no line fits; the phone's own frames by the
   sensor's noise, "From the sensels"), and added to the running sums:
   every reference pixel's sample of the frame, scaled into the reference's radiance, weighted by the inverse of its
   variance (Granados et al. 2010). A saturated sample weighs nothing.
5. **Each frame placed beside its homography** (`HDR.moves`): on a grid of 64 pixels, the move of up to 4 pixels its
   greens agree best with the reference's by, to a part of a pixel, each place drawn to its neighbours as far as it says
   little itself. One homography, found on proxies, leaves a full-size frame a pixel or two off, and nothing in it
   follows what is near when the hand moved. On the two real brackets: 0.24 to 0.29 pixels in the middle, 7 at most.
6. **What moved is left out** (`HDR.Anchor`, `agreement`): a sample is held against the reference frame's, in the
   noise of both and 2 % of the light besides, its three colours together, over the 5 × 5 pixels around it. Where they
   are apart, squared and on average, by up to twice that noise's square it counts whole, from four times not at all;
   nor where its own pixel is 4 standard deviations off. Where the reference is saturated it says only
   "at least this": a darker frame is taken there unless it saw less than 85 % of that, judged by the saturated pixels
   around alone, and is then what the brighter ones are held against. So the picture is of the reference's moment,
   the shutter's: what is in another frame only is not there, and what is in the reference is.
7. Where no frame was kept: the reference's value (saturated), or the darkest's that sees the place.
8. **Written** as a linear DNG, a band at a time from the sums.

## The focus stack

`FocusStack.merge` (`stack`):

1. **Proxies**, as above. The reference is the middle photo.
2. **Aligned as a chain**: each photo to its neighbour (they differ least in focus), the homographies composed
   onto the reference. Focusing changes the field of view (focus breathing): a homography includes the scale.
3. **Is it a stack?** For each pair: the alignment to be believed (Brown and Lowe's test: at least 20 matches agree,
   and more than 8 + 0.3 × the matches), a scale within 0.9 to 1.1, and the coarse pictures alike (both blurred over
   a fiftieth of their width: a median difference of at most 0.15 stops, `Focus.moved`). Else refused, unless forced.
4. **First pass**: each frame's focus measure (the modified Laplacian of log luminance, squared, averaged over a
   window; Nayar and Nakagawa 1994) into the sharpest frame's index at each pixel and the mean measure.
5. **The depth map**: that index, trusted by how far the sharpest stands out from the mean, spread by push–pull
   into what carries no focus information; a fractional frame index.
6. **Second pass**: each frame warped, filled where it sees nothing, and blended by its share of the depth map (1
   at its own index, falling to 0 a frame away) over six bands (Burt and Adelson 1983).
7. **Cropped** to what every frame saw (the largest rectangle, in whole blocks of 8; all of it when every frame
   saw all of it), and written.

## The merged DNG

As the panorama's (`Still/LinearDNG.swift`): linear Rec. 2020, half floats in Deflate tiles, upright, the camera
named where every photo came from one, the reference's time, the notes in its ImageDescription.
A bracket or a burst of photo mode's taken with depth: the depth map too, as the camera's own DNGs carry it
(docs/PHOTO-MODE.md, "The depth of a series").

**As bright as its reference in the editor** (the owner's rule for merges, 2026-12-13). The merge's values are in
the reference's units, its white at 1. The file holds them over a headroom (1 while the merge's brightest value is
within 85 % of the reference's white, else what puts it there) and states `BaselineExposure` =
log₂(the reference's decoded white × the headroom). The editor's decode multiplies by 2 to that: the merge's values
come back times the reference's own white, as the reference's do. For the phone's own frames that is
the gain the reference states, for another camera's RAW the stand-in, 1.15, plus the headroom's stops; for photos already rendered, the headroom's
alone. The test bracket, opened through the editor's decode beside its middle frame: 0.08 % apart (median) where
that frame is well exposed.

A reader keeps a BaselineExposure of at most 8 stops (`Decode/LinearDNG.swift`): a merge brighter than that over its
reference's white is clipped there, and the notes say so (nine frames two stops apart would be).

## A burst

Photos that all state one exposure (each within a third of a stop of the reference, `Bracket.burstStops`) are a
burst: the same view several times, merged for its noise, which is one frame's over the square root of their
number. The server has no such case; the phone's camera takes bursts (docs/PHOTO-MODE.md). The notes begin "Burst
merge of 8 photos of one exposure".

It is merged as a bracket is, against its reference, but for this:

1. **The reference is the sharpest of the first three frames** (`Bracket.detail`, the mean square Laplacian of the
   proxy's log luminance): a hand shakes each frame differently, and every other frame is resampled onto the
   reference, so the reference's sharpness is the merge's. Of the first three, to stay near the moment of the press.
2. **Every frame is aligned and its step measured against the reference itself**, not its neighbour: all are of
   one exposure, so none is nearer the reference than another.
3. **The noise is measured once**, on the reference: one exposure and one ISO.

(Until 2026-12-24 a bracket was held against a first pass's mean, the server's rule, and only a burst against its
reference: "What the bracket's ghosts were", below.)

## From the sensels

Photo mode's own bracket and burst (`Bracket.series`), since 2026-12-24. The owner: "Can you look at the hdr and burst
modes too and refine them like you have with the panoramas?"

**What limited them.** Each frame was demosaicked, then read between its pixels to lie on the reference. Both soften,
and what a demosaic guesses wrong, a fine line's colour above all, was averaged in with the rest: on eight made-up
frames of a real scene the merge was 0.6 dB nearer the scene than one frame of it, and kept less of its detail. But a
hand's shake puts every frame's red, green and blue sensels somewhere else on the scene. Together the frames measured
what each had to guess.

**What is done.** The merge above, in the camera's own colours, is only the start. Then, twice (`Refine`):

1. **Each frame's place is refined** against the picture on its slopes (Lucas and Kanade 1981), on the grid of
   `HDR.moves`, each place drawn to its neighbours. What is left is about a hundredth of a pixel.
2. **Every sensel is held against the picture where it falls** (Catmull and Rom's cubic), in its own colour.
3. **What the picture is off by there is gathered** into the pixels around (Irani and Peleg 1991), by a kernel 0.4
   pixels wide where there is detail and 0.85 where it is plain (Takeda, Farsiu and Milanfar 2007; for a phone's burst,
   Wronski et al. 2019). Each colour from its own sensels: there is no demosaic to guess.
4. **Each sensel counts by its noise and by how well its place agrees.** Its place, over 5 × 5 sensels, may be off by
   the noise and 15 % of how much the picture varies there, and not all to one side; and over 7 × 7, no move of more
   than 0.1 to 0.2 pixels may explain what it is off by. That last is for what moves in a wind: without it, it came out
   as coloured dots, while a test strict enough by itself took the gain away where nothing moved. At an edge a frame's
   error is its place's and not its noise's, so there a frame of six times the light counts as any other.
5. **What keeps dots out.** One sensel in four is blue, and one red: with three frames a pixel's blue may be one sensel of
   one other frame, and where that was a part of a pixel off it drew blue and black dots along hard edges (the owner's
   brackets, merged by the first version of this). So each colour counts what all three say together beside its own; a
   pixel is put no further than a tenth outside the range of its neighbours, nor darker than 0.7 of the darkest,
   less the noise; what a frame reads near the most it can hold counts for little, since there only what reads low is
   left; and beside a light the reference lost the first merge stands. On the made-up frames none of it costs anything.

**The sensor's noise** is measured from the sensels alone (`Mosaic.plain`, `noise`): in tiles of 16, how far each is
from the mean of the two of its colour beside it. Texture only adds to that, so the noise is the highest straight line under
the plainest tiles of every brightness; one line for all the frames, each at its ISO. On the owner's: σ² = 1.6 to
2.9 × 10⁻⁶ v + 1.4 to 2.6 × 10⁻⁷ at ISO 80, white at 1: two levels of the 4,079 in the dark.

It is what the first merge weighs the frames and finds ghosts by too, since 2026-12-25. Measured on each demosaicked
picture it came out a third short at ISO 500, and five times short in a darkest frame that is mostly black. On the first
real series taken by `Bracketing.Plan`:

| Dropped as ghosts | By each picture's noise | By the sensor's |
|---|---|---|
| The bracket's frame at −2.3 EV | 39 % | 17 % |
| Its frame at −5.9 EV | 86 % | 16 % |
| The whole bracket | 20.1 % | 5.0 % |
| Two bursts | 4.1 %, 10.6 % | 0.5 %, 3.6 % |

Its darkest parts have a tenth less noise for it; made-up series where half of the picture moves come out the same within
0.1 dB. Each frame's share is in the merge's notes.

**The camera averages its frames over time already**, in the 'btp2' it gives, while the phone is still. In a burst from a
phone at rest, two neighbouring frames share about 85 % of their noise's variance, two seven frames apart about a third,
and a frame is that much cleaner than its light alone would have it. Eight such frames merged have about 0.85 of
one frame's noise, not 1/√8; in a burst where the phone moved a little, 0.6 to 0.65. No choice of weights gives more: what
the frames share is already averaged. The tests' made-up frames, whose noise is each its own, show neither this nor the ghosts above: judge both on real series.

**How near the scene** (dB, more is nearer; made-up handheld frames of a real scene with that noise, half of the
picture moving in a wind of a pixel or so in the last two):

| | One frame | Merged as before | From the sensels |
|---|---|---|---|
| A burst of eight | 45.9 | 46.6 | 49.7 |
| Three as metered, five of four times the light | 45.9 | | 50.0 |
| A bracket of three (1, 0.4, 5.6 times the light) | 45.9 | 46.4 | 47.9 |
| Three as metered, two at 5.6, one at 0.4 | 45.9 | 46.5 | 49.3 |
| A burst, where it moves (and where not) | 46.1 (45.8) | 46.1 (47.1) | 46.1 (50.4) |
| A bracket of three, the same | 46.1 (45.8) | 46.1 (46.7) | 46.1 (48.3) |

On the owner's burst and two brackets, by eye: the false colours along fine lines mostly gone, the lines whole, the burst more
than the brackets, whose three frames are few. Nothing doubled; the places furthest from one frame's, looked at one by one, have no dots but
a faint dark pixel or two at a moving lamp's edge.

**The reference** is the shot's own frame, or the sharpest of the first three at its exposure. **A brighter frame that
nothing places is left out**: it would count for more than the reference in the shadows, and blur them. When little
matches because one frame is white where the other shows something, both are compared again only as far up as both
measured.

**The colours** go to Rec. 2020 by the frames' matrix at the end, upright, the size a frame opens at in the editor, as
bright as the reference opens. Frames that are not the phone's own mosaics are merged as any photos (`hdr`).

**Its memory**: after the sums are let go, the picture before and after (12 bytes a pixel) and every frame's sensels
(2 bytes each a sensel, so 16 a pixel for eight), under the first merge's 36; a band of 96 rows at a time for each processor. On the
owner's burst and on a bracket, on Linux with the processor's demosaic, the process held 1.1 GB at most, while a frame was
demosaicked in the first merge. The burst took 27 s on six cores, 12 of them for the correction; a bracket 10 s.

## Low light

A burst of one exposure taken in little light (`LowLight.series`), since 2026-12-30: the merge of the camera's Low
light mode (docs/PHOTO-MODE.md, "Low light"; `PhotoMerge.series` sends a folder whose `series` is `low-light`
here, from the queue behind the camera), and of the command line (`series-merge <folder> <merged.dng> low-light
[smoothing grain]`). The owner, 2026-12-29: a mode for little light beside Single, HDR and Burst.

**Why another merge.** In little light a frame of the phone's is noise with a picture under it: on the owner's five
bursts (eight frames of 1/15 to 1/4 s by the telephoto) the picture's mean is 1.7 to 3 levels over black of the
4,079, and a sensel's noise about one. The burst merge above cuts a frame at black before it sums it, so the
noise under black is lost and the dark comes out lighter and tinted; it looks for corners to place a frame by, and
noise has many; and the phone's noise is not white (it has been worked on: stronger at coarse scales, and that part
stays from a frame to the next), so eight frames take off less than the square root of eight says, and a noise
reduction made for white noise leaves blotches. Burst and HDR keep the merge above, unchanged.

**The merge** (`MosaicMerge`, on the mosaic, one frame in memory at a time):

1. **The reference** is the first frame about as steady as the steadiest where the burst has the hand's motion beside it ("The
   hand's shake" below); else the sharpest of the first three frames: the power of its grey between two blurs (sigma 2 and 6),
   where the picture still shows and noise adds the same to every frame.
2. **A frame's place** is found by phase correlation (Kuglin and Hines 1975; `PhaseShift`), which adds up every
   sensel's say and needs no corner: the whole frame's shift first, on the middle of the grey at half its size; then
   each tile's beside it (512 wide, 256 apart), a tile further than a pixel from the middle of its nine neighbours
   taken to it. The whole's shift is believed when its peak stands 9 spreads over the rest (noise alone reaches 5);
   a frame without one is taken as it lies. On the owner's bursts the frames lay 0.7 to 25 px from their reference.
3. **Each colour's sensels are drawn on the reference's** by lines between their own (no demosaic yet), and the
   frame is held against the reference: in each colour the squared distance, in its noise there, over 3 × 3
   places and the four colours. The noise is measured on the distance itself: by the light in twelve bins (the middle
   of the distances from their middle, which what moved does not move), times what a tile of 32 has more than that
   (1 to 2.5: the lens's shading is made up for towards the corners), times what its row and its column have (the
   phone's first and last rows are three to four times noisier). A place counts whole under 2 and not at all over 4,
   the picture's middle put at 0.8; the same on the grey blurred by 3 sees a faint thing a little larger; then the
   least of 3 × 3 and a blur of 0.7, so a place around what moved goes with it.
4. **Lights.** A sensel from 0.97 of the way to white measured nothing: it gives nothing, and what was drawn from
   it gives nothing. Where the reference itself is there, its own value stands. (The first version summed the others'
   values around a light: the ring around it came out 9 to 60 times further from the scene than one frame's.)
5. **A frame that shows something else.** The rule measures a frame by itself, so one that differs everywhere would
   pass for a noisy one. Its noise is held against the reference's own fine noise (what is left of each colour
   under B3's weights): frames of one scene have 0.6 to 2 times it; one over 6 is left out whole, and the notes say so.
6. **The sum of the weights** is kept: how many frames each sensel had. Frames whose light (seconds × ISO) is more
   than a tenth of a stop from the first's are left out, and said.

The merge is a mosaic still, with its values under black.

**Black by sensel** (`LowLight.dark`, `Settings.dark`; 2026-12-30). With the lens covered the back cameras do not
read the 16 their files state. Three sensels of each 2 × 2 read 0.12 to 0.40 of a level under it, and the last,
whatever its colour (blue on the telephoto and the ultra wide, red on the main), 0.42 to 0.52 over those three: six
bursts, three cameras, 1/15 and 1/4 s. Where a frame's light is 1.5 to 3 levels that is a tint in the darks, blue
on the telephoto. The merge takes each camera's four readings off its mosaic (`series` knows the camera by its
name in the shot's notes); the front camera's are even and nothing is taken. On a burst made of a long exposure's
light and covered frames (below) the middle of what is left moved from −0.39, −0.37 and +0.04 levels (red, green,
blue) to +0.01, +0.02 and −0.01. Measured on one iPhone 17 Pro in one night: the three sensels' common level moved
by 0.04 to 0.25 between two bursts of a camera, the last one's step by 0.05 at most.

**The picture** is made by a demosaic that only adds and subtracts, so the values under black stay what they are and
noise is not bent before it is measured. Each colour is drawn from its own sensels alone, by the four-point cubic
rule between them (−1, 9, 9, −1 over 16; Keys 1981): along rows and columns for red and blue, along the two
diagonals for green. No colour corrects another's. Without noise it keeps 0.93 of green's swing at 0.2 cycles a
sensel and 0.75 at 0.3, and 0.77 and 0.34 of red's; an edge's green is 2.2 % of its step off within four sensels.
White noise of 1 on the mosaic comes out 0.82 to 0.84.

**The noise reduction** (`LowLightBands`) works on the light (red, green and blue weighted by how little noise
each has: about 0.42, 0.42, 0.16) and on two colours (red and blue less the light), each in eight bands (the à trous
transform with B3's weights: Starck, Murtagh and Bijaoui 1998), the two finest at the picture's size and the rest at
half (a band that coarse holds nothing finer).

- **A band's noise is measured on the band**: the 15th centile of its power around each place, over what white
  noise gives (0.72 to 0.66, measured once: `plainest`). A coarse band's plainest places still hold the scene, so
  its noise is held under the finer band's times what the camera's noise falls by (0.75, then 0.66 in the light; 0.56
  to 0.78 in colour: measured in the plainest tiles of the owner's bursts merged, through this demosaic).
- **The gain** is Wiener's: S / (S + k V), S the power around the place less k V. k is the **smoothing**. The light's
  six finest bands are cleaned, its two coarsest kept; colour's eight are, at 3 k (2 k until 2026-12-30).
- **One sensel far out with nothing around it is no detail**: at the finest band its own share of the power is
  taken out; in the four finest a spot with nothing in the ring around it is the camera's noise, unless it stands
  30 times over it (a lamp).
- **Colour follows the light**: a colour's band is first explained by the light's cleaned band around the place
  (a slope over six sensels at least), and only the rest is judged.
- **In the dark the bar is higher** ("The pits" below): where the light is under 50 times its fine noise, a band's
  power must pass k V times as much as the light is under, up to twice, in the light's four finest bands and in
  colour's all. Over the bar a value keeps the gain it had.
- **Grain**: a share of what was taken off the light's finest band is given back, held within 1.5 spreads. That
  is the **grain**; 1 is all of it, the merge's own finest noise as it is. (Until 2026-12-30 a share of the two
  finest bands: the second's is 4 to 8 sensels wide and, given back in full, reads as worms.) What the noise
  reduction takes under 12 sensels is grain, not picture: two bursts of one scene share none of it (0.00 ± 0.02).
- **Where fewer frames were summed** (what moved, the border) more noise is left: there each band's noise is
  between the merge's and one frame's (measured the same way on the reference's middle), by the sum of the weights.

Smoothing and grain are `LowLight.Settings`; `standard` is little smoothing (1.25, grain 1.5; grain 0.5 of two
bands until "The pits"), the one place that says so. Medium was 1.5, with a grain of 0.25 of two bands. The owner,
2026-12-30, of the first pictures (little then 1, colour at 2 k): little; and a round against their long
exposures, which moved it to 1.25 and colour to 3 k ("Against the owner's long exposures" below).

**Nothing a folder holds stops the merge** (2026-12-30). A file that is not a photo, one cut short, or a frame
of another size is left out and the notes say so; a motion file that is empty, of one row, with gaps or of another
time gives no shake, and the merge chooses by the pictures. Frames of zeros, of one value, or the same frame
several times are merged as they are. Only a folder with no frame of the phone's at all is an error. (The same
frame given twice used to end the process: its distance from the reference is 0 in a noise of 0, 0 / 0 went
through the mean, and the grain's store trapped on it. The distances now have a floor, and a mean that is not a
number is the reference's value.)

**The file** is the linear DNG the other merges write: Rec. 2020, upright, the size its frames open at, as bright as
its reference. Its notes: each frame's distance and the share of its weight it gave, how many frames a sensel had in
the mean, the smoothing, the grain, the light's noise by band. **Values under black end at black there**: the
writer's values begin at 0 and the editor's develop takes none under it. After the noise reduction 0.1 to 6 % of the
values are under black (the darkest burst: 6 %), by 0.3 to 1.5 levels; ending them raises the darkest tenth of that
burst by 0.09 levels where its mean is 0.2, and the others' by 0.002 to 0.03. If the dark shows a lift, a black
level in the writer would keep them.

**The border** is not cropped: where a frame does not reach, fewer frames are summed, and the noise reduction is
told. On the owner's bursts the first and last 8 rows and columns had 2.3 to 7.1 frames of 8, and at +2 EV a rim of
10 to 25 sensels still shows along the top and the left as coarser specks: these are the sensor's noisier rows,
which today's merge has too, under its own noise.

**The frames with the lens covered** (2026-12-30: eight bursts of eight, 1/15 and 1/4 s, four cameras; the front's
at 1/4 s was not dark, 2.5 levels over black, and is left out). What they say, and what was wrong before:

- **A frame holds the one before, moved.** On the telephoto a frame's noise matches the one before's at 0.3 to 0.7
  once shifted, by up to 44 sensels at 1/4 s and 10 at 1/15 s, and at 0.00 to 0.02 where it lies; on the main lens
  the shifts are a quarter of that, as its focal length is. With no picture to follow the camera carries its average
  along the hand's turn. The match is at every scale, and the last frame on the first is 0.03 to 0.19: little is
  fixed to the sensor (rows' and columns' means repeat at 0.5 to 0.95, but are 0.07 to 0.18 of a level). The
  front camera's frames match at 0.33 where they lie, and not two frames on.
- **The merge follows that noise**: with nothing else to see, phase correlation placed the covered frames 27 to
  49 px apart. In a lit burst the noise goes with the picture. Whether it still does in a scene too dark for the
  camera to follow is not known: a burst with its motion file will tell.
- **Covered frames are noisier than lit ones**: their merge of eight has 0.14, 0.18 and 0.14 of a level in the three
  finest bands, a lit burst's at the same frame time 0.12, 0.14 and 0.10. The camera averages more when it has a
  picture.
- **The noise measured on the picture is right.** On a burst made of a long exposure's light and these frames, the
  measure of the four finest bands is within 5 % of what the frames alone give; the two coarsest read 18 and 26 %
  over (the light's own noise, and the scene). A table by camera would not do better, and would be wrong for lit
  frames by the difference above: none was made.
- **The specks are the noise.** The two greens differ (a spread of 0.9 to 1.0 against 1.2 to 1.3 on the telephoto),
  red and blue more. The tails are heavy and even (0.07 % of blue's sensels over +6 levels, as many under −6), come
  in clumps (half have a neighbour of their colour over +3; 8 % by chance) and are not the same sensels in the
  next frame (1 to 5 %). One frame cannot tell one from a small light; they go as noise does, with more frames.
- **No sensel is dead.** Those that read 0 (0.004 to 0.09 % of a frame) are all within 100 sensels of an edge and
  change with the frame. The border is where the camera's average has no frame before: its noise is 3 to 6 times the
  middle's at the edge, twice at 50 to 60 sensels, 1.2 to 1.5 at 100, on whichever sides the hand came from.

**Against the owner's long exposures** (2026-12-30). The owner's target is how their long exposures look: nine sound
ones by hand, 2 to 8 frames of 1 s at ISO 400 averaged by the camera. Bursts were made from them: a long exposure's
light (halved to three colours and mirrored to the sensor's size, which halves its own blur and noise), the shake
of a real trace of the owner's hand by the gyroscope less what the stabiliser takes, the covered frames as the
noise, carried with the picture as the camera does, and the light's own noise. What the engine leaves, against the
scene as its reference frame saw it, is held against the long exposure's own noise in the same band (the engine's
measure, on the long exposure as one frame). Five telephoto exposures (three held out of the tuning) and four by
the main lens (two held out); the held-out ones say the same.

Eight frames by the telephoto, what is left over the long exposure's noise (a long exposure of 4 × 1 s is 1):

| Frames of | At 4 to 16 sensels | At 32 to 128 sensels | dB nearer the scene than with smoothing 1 |
|---|---|---|---|
| 1/4 s (four exposures) | 1.1 to 1.8 | 1.9 to 3.0 | +1.5 to +1.9 |
| 1/8 s (one) | 1.5 to 1.7 | 2.8 to 3.7 | +1.4 |
| 1/15 s (three) | 2.4 to 3.4 | 3.5 to 5.9 | +1.0 to +1.1 |

- **Smoothing 1.25 and colour at 3 k** come from these: on the telephoto's bursts the result is 1.0 to 1.9 dB nearer
  the scene than at 1 and 2 k, follows it better at 8 to 16 sensels (0.64 against 0.59 of its swing at 1/4 s), and
  leaves a fifth to a third less colour noise. With round 3's model of a lit burst's noise in place of the covered
  frames, the same. On the main lens's exposures, of a scene ten times brighter, it is 0.2 dB further at 1/4 s
  (34.5 against 34.7) and 1.4 nearer at 1/15 s. Smoothing 1.5 is 0.5 to 0.7 dB nearer still on the telephoto
  and 0.35 further on the main at 1/4 s. Grain stays 0.5.
- **The coarse bands cannot be smoothed closer**: more smoothing at 32 sensels and over takes more of the scene
  than of the noise (twice the smoothing there: 2.0 and 2.3 become 2.7 and 3.3), less leaves more noise. They
  close with more light only.
- **How much light**: a frame's noise does not grow with its time, so what counts is a frame's time times the
  root of how many. The long exposure is 1 s × √4 = 2. With the phone on a rest, by the telephoto, what is left
  over the long exposure's noise at 4 to 16 and at 32 to 128 sensels: 8 × 1/4 s (0.7) 1.3 and 2.1 to 2.4; 16 × 1/4 s
  or 4 × 1/2 s (1.0) 0.9 to 1.0 and 1.5 to 1.7; 32 × 1/4 s or 8 × 1/2 s (1.4) 0.8 to 0.9 and 1.2 to 1.35;
  16 × 1/2 s (2.0) 0.7 and 1.0. Eight frames of 1/15 s are 0.19: no number of frames that short reaches it
  (900 would). Past the eighth frame the made-up frames' noise shares nothing with the first eight's: a little kind.
- **The look, as the app opens each** (two of the owner's bursts of 1/4 s beside a long exposure of the same
  place, in half the light). Blue over green in the darkest twentieth, over the picture's middle value: 0.21 to
  0.26 before black by sensel, 0.00 to 0.04 after; the long exposure 0.05. Fine grain over the middle value:
  0.028 (0.037 before), the long exposure 0.13, today's merge 0.20; coarse grain over fine 0.53 to 0.58 (0.72 to
  0.81 before), the long exposure 0.50. Colour noise is a twentieth of the long exposure's. The darks open lighter
  than before (the first centile at 0.29 to 0.34 of the middle value, 0.20 to 0.26 before, the long exposure
  0.16): the three sensels' true black is under the stated one. How much grain to give back is the owner's to see.

**The pits** (2026-12-30, after the round above). Opened two stops brighter, the picture at smoothing 1.25 was
strewn with small dark pits and their bright twins, 8 to 32 sensels wide, which a long exposure has none of. They
are the light's bands 1 to 3 kept where their power around passes k V by chance: the estimate is of a few dozen
values, and the phone's noise has heavy tails in clumps. The grain was not the cause (with none given back from the
second band, as many). A count on one of the owner's bursts at +2 EV, one place of 480 sensels: the share of the
picture darker than its surround by an eighth (a blur of 1.5 against one of 6), and the fine grain over the light.

| | Pits | Fine grain |
|---|---|---|
| Before (1.25, grain 0.5 of two bands) | 1.83 % | 0.042 |
| Smoothing 2 everywhere | 1.53 % | |
| The bar up to twice in the dark, values over it at their old gain, grain 1 | 0.73 % | 0.036 |
| The same, grain 1.5 (the standard) and 2 | 0.81 and 0.98 % | 0.050 and 0.066 |
| The whole gain at up to twice the smoothing in the dark | 0.43 % | 0.033 |
| A long exposure of the same place (its own grain, in streaks, counts) | 4.80 % | 0.099 |

- **Only the bar is raised.** A value kept by chance is one just over the bar: raising the bar takes most of them,
  and an edge well over it is as it was. With the whole gain at twice the smoothing fewer pits are left, but one
  frame alone of the tests' scene is cleaned by 6 % in place of 31 (26 with the bar), and the bursts made from the
  long exposures come out 0.9 dB further from the scene.
- **Against the long exposures** (the bursts of the round above, eight frames of 1/4 s by the telephoto, before
  and now): 28.5 and 29.5 dB, following the scene at 8 to 16 sensels at 0.64 and 0.76 of its swing, on the one
  tuned on; 26.6 and 27.6 dB, 0.68 and 0.79, on one held out; at 1/15 s, held out, 19.0 and 19.65. What is left
  over the long exposure's noise in the second and third bands: 1.20 and 1.24 before, 0.91 and 0.95 now. On the main lens's
  brighter scene 35.8 and 35.6 dB, and 34.45 and 34.3 held out: a tenth to a sixth of a dB lost there.
- **The light's two coarsest cleaned bands are left alone**: a higher bar there took more of the scene than of the
  noise (2.10 and 2.38 over the long exposure's became 2.54 and 2.91).
- **What is left**: a few specks along the rim of a bright thing, where the surround's power lifts them over the
  bar. The grain at 1 is fine and even but a third of the long exposure's; at 1.5, the standard since (nearer the
  target and still even), half; at 2 two thirds and still no worms. Over 1 it is more than was taken off.
- **Not tried**: a steadier estimate of the power (a wider window, which blurs where an edge ends) and keeping a
  band only where the next coarser one agrees.

**The hand's shake** (`Shake`, 2026-12-30). Where a burst's folder holds `motion.csv`, each frame's shake is the
spread of its picture's path while it was exposed (root mean square, sensels): the phone's rotation rate about its x
and y summed over the frame, times the lens's focal length in sensels (the frame's `intrinsics`), times what the
stabiliser leaves. That share is 0.85, measured on the owner's shots of 2026-12-30 (docs/PHOTO-MODE.md, "On the phone"); it
had been taken as 0.4, and what is said below of bursts made with the owner's hand is with that.
The reference is the first frame whose shake squared is over the steadiest's by no more than 1 (`Shake.soon`): what moves in
the scene is shown as the reference has it, and that is to be near the press. A frame's time is the end of its exposure
(`Shake.frameTimeIs`, the one place; `Shake` is in Still, since the camera's mode reads the hand with it). A frame is merged
while its shake squared is over the reference's by no more than 1.5² (it then shows a pattern eight sensels wide at half the
reference's strength at least), and the eight steadiest are merged whatever theirs; where some of those show something else,
the shaken ones are merged after all, the steadiest first, until eight are in. Without every frame's shake the
merge chooses by the pictures, as before. A thing that moves in the scene is not the gyroscope's to see: step 3's
rule holds it, unchanged.

What it earns, on bursts of 16 made with the owner's hand, by the telephoto:

- **At 1/15 s the pictures cannot tell a steady frame from a shaken one**: their sharpness goes with the true blur
  at 0.28 by rank (0.83 at 1/4 s). The gyroscope can.
- **Choosing among frames already shot earns little.** At 1/4 s the 7 steady frames of 16 come out as near the
  scene as all 16 (25.6 and 25.8 dB) and follow it a little better at 4 to 8 sensels (0.25 against 0.22), for
  less than half the merging; the 8 sharpest by the pictures 25.4, the first 8 24.6. At 1/15 s 13 of 16 by the
  gyroscope 19.7, all 16 19.9, the 8 sharpest pictures 19.4, the first 8 18.1. With a motion file right only in
  part (0.7 of it the true one) the same to 0.1 dB. Within 8 frames, leaving the shaken ones out loses (4 of 8:
  −0.4 dB): hence the eight.
- **It knows during the burst.** `Shake.enough` says when enough frames within the limit are in, or the burst's
  limit is reached; and the hand before the burst says how long a frame may be. This hand, the stabiliser leaving
  0.4: by the telephoto 65 % of frames of 1/15 s stay under 1.5 sensels, 37 % of 1/8 s, 24 % of 1/4 s, none of
  1/2 s; by the main lens 98, 95, 90 and 80 %. A phone on a rest: 84 to 99 %, up to 1 s.

`motion.csv` is Capture's motion file (Core Motion's device motion): notes begin with #, then a line that names the
columns, `t`, `rot_x` and `rot_y` among them (radians a second about the phone's x and y), then the samples. `t` is
in seconds on the clock of the frames' `time` in shot.json, and a frame is taken as exposed for its `exposureSeconds` up to
its `time`. A frame the samples do not cover, or with samples more than 0.05 s apart in it, has no shake.

**Measured** (a Mac of 16 threads, Release, eight frames of 4224 × 3024; before 2026-12-30's changes, which add a
pass over the mosaic):

| | Today's burst merge | Low light |
|---|---|---|
| Time | 121 s | 12 s |
| Processor time | 387 s | 57 s |
| Held at most | 1,085 MB | 438 MB |

Held at most: with the allocator's cache of freed blocks off (`MallocLargeCache=0`). With it on macOS counts a
block taken from the cache as not held, and says 231 MB and 724 MB. Seven frames added take 6 s, the noise
reduction 4 s. The phone is to be measured.

On made-up bursts with the phone's noise and three things moving (dB nearer the scene than today's merge cleaned
the same way; little as it was then, smoothing 1 and colour at 2 k, and medium):

| | Still | Moving fast | Moving slowly | Turning and bending |
|---|---|---|---|---|
| 1/4 s | +1.1, +0.5 | +0.7, +0.4 | +1.4, +1.0 | +2.9, +2.5 |
| 1/15 s | +0.5, +0.7 | +3.0, +3.5 | +1.3, +1.9 | +0.7, +2.2 |

On the owner's five bursts each frame gave 94.7 to 97.8 % of its weight; 0.8 to 2.6 % of its samples were dropped,
nearly all at the border; a sensel had 7.65 to 7.80 frames of 8 in the mean.

**Its tests** (`LowLightTests`, eighteen; the camera's plan has ten of its own, `StillTests/LowLightPlanTests`): made-up frames of 384 × 288 whose noise is shared from a frame to the
next: a still scene, three movers, lights over white, a frame of something else, one frame alone, a frame of another
exposure, the file; black by sensel, a frame's shake from a motion file, the steadiest frame as the reference and
the shaken ones left out, a loop held to a few threads; the same frame twice, frames of zeros and of one value,
files cut short and motion files that say nothing; the simulator's stand-in series merged.

**Not done.** The transforms and the blurs are plain Swift on the processor, eight values at a time. The bands'
blurs are the same B3 passes `Render`'s à trous kernels make on the GPU: the noise reduction could go there, for
its 4 s; proposed, not done.

## The depth of a series

The owner, 2026-12-24: "look at upscaling the depth map or generating by using a mix of lidar and point tracking/paralax
analysis". `DepthFusion.swift` does both, where a series was taken with depth.

**What each knows.** The LiDAR measures, in metres, to about five of them, on 320 × 240 samples whose steps are blurred.
The hand moves the phone 2 or 3 mm through a burst's quarter of a second (2.2 mm on the owner's), and near things shift
against far ones by a pixel or so: enough to tell 10 m from 20, but only up to a scale and a tilt. So the LiDAR says
the scale and the tilt from what is near, and the shake says the rest. Chugunov et al. (2022) joined the two so, with a
network fitted to each photo's two seconds of frames; here are eight frames and least squares, some four seconds on six
cores of the Linux machine.

1. **Patches** of 32 pixels, every 28, are tracked from the reference into each frame (Lucas and Kanade 1981), on the
   green at half size.
2. **The turn and the move of each frame, and each patch's inverse distance**, by least squares in turns: the turn changes
   along the rows, for the sensor is read over some milliseconds. The LiDAR holds the patches it is sure of. Of the
   models tried on the owner's burst, this simplest one agreed best with itself, half the frames against the other half.
   It begins from a few parts of the picture at a time and keeps the start most of the LiDAR agrees with: a thing that
   moved before the LiDAR read is one large wrong reading, and pulled the whole background with it.
3. **Every pixel**: how far the frames are off at the distance thought of now is linear in the inverse distance.
4. **All of it joined** at a quarter of the frame's pixels each way (1056 × 756 for 320 × 240): surfaces go on along their
   own slope, and may break where the picture has an edge. Then a median by likeness in the picture puts the steps where the
   picture's are.

It leaves the LiDAR alone where it must: a phone on a tripod, or two halves of the frames that disagree, gives the LiDAR's
own map with its edges put right. What the frames contradict of the LiDAR is not believed. Past five metres a reading is "at
least so far".

**On made-up captures** (a hand's shake, the sensor's noise, a LiDAR as above that says too little past 5 m), the median
error, two places each:

| | LiDAR | Made of both |
|---|---|---|
| To 5 m | 0.7–0.9 % | 0.6–0.9 % |
| 5 to 10 m | 14–16 % | 4–5 % |
| 10 to 25 m | 42–43 % | 4 and 29 % (the hand moved 2.6 and 0.8 mm) |
| Places beside an edge within 15 % | 24–27 % | 69–81 % |
| The same through the telephoto | 0 % | 38–44 % |

Through the telephoto the background's distance stays the LiDAR's guess: its narrow view often holds one near thing alone,
which does not say how the hand moved. **On the owner's burst**, which has no depth, with a plane to 5 m standing in for the
LiDAR: the plane goes on past that as it should, and what is behind comes out far, where the stand-in said 6 m, though not
without patches still wrong. What has nothing to track in it keeps what the LiDAR says. **Not yet tried on a series with a
real map.**

## The depth of three cameras

The owner, 2026-12-25: "the individual pictures have a depth map, but as soon as they are merged, the depth editor is no longer
available, it should be either or". The merge has one (`Stitch/MergedDepth.swift`). The LiDAR's map is the main camera's: where the
merge shows what that camera saw, it is that map, moved by the same placing as the picture. The ultra wide's rim, some two
thirds of the merge, was measured by nothing: there the inverse distance goes on from the map's edge, more easily between places that look alike
in the ultra wide's picture, so that it runs along a surface and stops at an edge. That is an estimate, and the notes say how
much of the map it is. The map is stored as a series' is, and adds under a second to the merge.

**The slope goes on too** (since later the same day). At first each place was the mean of its neighbours, so a floor stayed at
the distance it had at the map's edge. But a flat surface's inverse distance is linear across a picture: now its slope is
carried on as well, and let go over some eighth of the grid (`MergedDepth.spread`: a quadratic in the distance and its slopes, by conjugate
gradients from coarse to fine; no place over twice as near as the nearest known, or as far as the farthest). How right it is can be
measured where the LiDAR did see: of five of its real maps of the main lens, the middle 57 % each way was kept, as much as the
main camera has of a merge, and the rim made from it.

| Error of the rim, median / mean | the middle kept | the middle, and each side in turn |
|---|---|---|
| The mean of the neighbours | 22 / 30 % | 37 / 44 % |
| At the slope it had | 12 / 18 % | 31 / 37 % |
| The same, let go three times as slowly | 7 / 15 % | 27 / 33 % |

(In the logarithm of the distance.) The last is nearest in number, but on the owner's own
merges it ran on too far: something close at the picture's side came out twice as far as it can be. So the cautious one is
used. Five maps of few places: the measure says which is better, not how right the rim of a given photo is. It takes some 0.3 s on one core of the Linux machine.

## What the bracket's ghosts were (2026-12-24)

The owner, of the first real brackets: "the hdr de-ghosting needs some work". Merged as the phone had, on a Linux
machine, frame by frame:

| | First bracket | Second |
|---|---|---|
| As the phone did: EXIF's steps | 87 % of the samples dropped | 79 % |
| The files' BaselineExposure counted | 22.9 %, 2.0 million pixels with no sample kept | 28.4 %, 2.7 million |
| Held against the reference, placed | 17.0 % | 20.4 % |
| And each frame measured to where it bends | 11.8 %, 62 pixels | 13.9 %, 299 |

1. **The steps were wrong.** The measured step was more than half a stop from EXIF's and so not believed, though it was
   right: EXIF does not say what gain a frame was given. Nearly every sample then disagreed, and most of the picture was
   the darkest frame alone.
2. **The mean is no frame's.** Where a thing moved, the first pass's estimate lay between what the frames saw, and
   samples of the thing and of what it hid were dropped alike, a colour at a time: speckles and coloured edges.
3. **A bend taken for a measurement**: the brightest frame's sky, between 0.7 and 0.85 of its white, was up to a
   quarter low, and pulled the merge with it or was dropped in patches.

So the merge is its reference frame, cleaner and with more light held: over 64 × 64 blocks of the first bracket, within
half a hundredth of that frame alone (merged with itself) at every level and in every colour. The old one was not: the
wrong steps made it 1.5 and 0.65 stops brighter than its reference in the lit part, and in the darks, where noise hid
the disagreement and the frames were averaged at the wrong scales, up to 56 % darker beside that and tinted. **A bracket
therefore opens darker than it did**, as bright as its middle frame, which is what "As bright as its reference" says.

What is still dropped is mostly fine detail that did move, or that a frame moved by part of a pixel can't say. The
burst of the same day: 16.1 % dropped where the 4 standard deviations of before dropped 9.8 %; its noise in plain
places is the same but for the brightest, 0.03 % of the light there, and by eye the two are alike.

## Memory

One frame at full size at a time, as the server streams; never all of them. `budget` is the panorama's: pixels of
six bytes, 120 million by default (720 MB). The merges' own memory, for each pixel of the result, at its most:

| | Bytes | What | Result at the default budget |
|---|---|---|---|
| A bracket (`Bracket.bytesPerPixel`) | 36 | The sums, floats (24); what the frames are held against, half floats (6); the frame being added, half floats as decoded (6). | 20 million pixels |
| A stack (`FocusStack.bytesPerPixel`) | 48 | The blend's sums over its bands (21); the depth map (4); the frame as decoded (6), warped (12) and where it has data (4). In the second pass, while a frame is warped. | 15 million pixels |

Photos larger than that are read smaller, all by one factor, and the notes say ("read at 82 % of their size").
The server's `Accum` takes 72 bytes a pixel in its second pass (doubles, and a plane for what unmeasured pixels fall
back to) beside its frames as floats, and keeps the reference throughout; its stack holds each frame as floats,
warped, padded, filled and expanded at once.

How it is kept down:

- A frame stays as Core Image gave it, three half floats a pixel, read through a table of every half's value.
- The sums are floats. What a pixel no frame measured falls back to lives in the weighted sum's own place while
  its weight is still zero.
- What a bracket's frames are held against is kept as half floats: a quarter of the sums.
- The exposure steps are measured on the proxies: one full read of each of a bracket's frames.
- A stack's first pass warps only the frame's luminance; its second warps the frame straight onto the blend's
  canvas. REDUCE and EXPAND work a row at a time; a frame's bands, its filling and the final collapse are made in
  place.
- No allocation a pixel: scratch is a row, for each run of 16 rows.
- `ImageDecoder.decodeRows` drains a pool of its own. Left to the caller's, what Core Image set aside for each
  photo stayed until the merge ended: 800 MB more for two photos of 30 MP read twice. The panorama from photos
  reads through the same call.

Measured on the Mac (an Intel MacBook Pro, a debug build; `aBracketOrAStackFromAnywhere`), a Canon EOS 5D Mark IV's
RAW of 30 MP given twice, the process's footprint at its most, Core Image's own included:

| | Result | Footprint | Time |
|---|---|---|---|
| Bracket | 5477 × 3652 (read at 82 %) | 790 MB | 27 s, 22 of them measuring the two frames' noise (see "Limits") |
| Stack | 4743 × 3162 (read at 71 %) | 561 MB | 5 s |

Not measured on the phone.

## What differs from the server, and why

| | The server | The phone | Why |
|---|---|---|---|
| A frame | The RAW's mosaic, demosaicked: camera-native RGB, the sensor's white at 1, clip flags | The editor's decode: linear Rec. 2020, times 2 to a baseline exposure; the ingest's clip flags where the decode is the server's (a RAW the phone unpacks), none through Core Image; `Photo.white` and `nearWhite` say what its values mean | The editor's picture is what the phone has. Any photo the editor opens can be merged, rendered ones too. |
| Saturated | The flag, or any channel at 95 % of white | The ingest's flag where the phone decoded the RAW as the server does, or any channel at 85 % of the decoded white (a RAW), or at 95 % in the photo's own primaries (rendered); each of a sample's four pixels | "Clipped samples". |
| The exposure step | Measured on the full frames, on a grid of 400 | Measured on the proxies | A full read less of every frame. The proxy is an average over each of its pixels, so less noisy; a patch part saturated reads under saturation there, which the median over the well exposed leaves out. |
| What a frame let in | Shutter × ISO / f² | The same over 2 to the BaselineExposure its DNG states | An iPhone gives each frame a gain of its own and says it there only. |
| The step's tolerance | Half a stop from EXIF | The same for RAWs, unless more than half of the picture agrees on the step; a stop and a half for rendered photos; none without EXIF | "What the bracket's ghosts were". A tone curve moves a rendered photo's steps. |
| Ghosts | A sample 4 standard deviations from a first pass's mean, channel by channel | Held against the reference frame, over 5 × 5 pixels, the three colours together | The same. The picture is the moment of the shutter. |
| Where a frame bends | 95 % of white is measured | Measured on each pair of frames | An iPhone's main camera bends from 0.7 of its white. |
| Where a frame lies | Its homography | And up to 4 pixels beside it, on a grid | A hand held bracket's parallax, and what a homography found on proxies leaves. |
| The reference | Kept in memory | Its values kept as half floats | One frame at a time. |
| Where the darkest frame does not see a pixel no frame measured | Nothing (black) | The next darkest frame that sees it | A frame held by hand does not cover the reference's borders. Found in the bracket test: 1 200 border pixels. |
| An alignment few matches agree on | Taken (a bracket) | Not taken: the frame as it is | A dark frame's few corners can agree on a wrong homography. The test the server asks of a stack's neighbours. |
| The size aligned at | The proxy's, 1600 pixels | Also half and a quarter of it; the largest at which half as many matches agree as at the best | Frames focused far apart, as a phone's two or three are, show no corner alike at 1600 pixels: a blur of 2 pixels there loses them (`framesFocusedFarApartAlignOnSmallerPictures`). At a quarter, a blur of 8 pixels still aligns, to 3 pixels at the corners. Sharp frames align at the proxy's size as before. |
| The homography's pixels | Between pixel indices (`to_full`), applied to pixel centres at +0.5 (`Accum::add`) | Carried between the same convention end to end (`Homography.betweenCentres`) | Half the scale's difference from 1, in pixels: nothing for a bracket, but not what was meant. To bring back to the server. |
| A stack's exposures | One for all | Each frame scaled to the reference | A phone exposes each photo on its own. |
| A stack's white balance | The reference's for every frame | Each photo's as shot | The decode balances each photo as shot, and offers no other. A stack shot with the white balance held merges best. |
| A stack no frame of which moved | Cropped to whole blocks of 8 | Kept whole | A view not a multiple of 8 wide lost its last columns for nothing. A point within a thousandth of a pixel of a frame's edge counts as inside, too. |
| The file | Camera-native, the reference's matrices, `LinearResponseLimit` where no frame measured | Linear Rec. 2020 with `BaselineExposure`, as the panorama's; the peak at 85 % of its white | The phone's linear DNG writer, and Core Image opening it. |
| The noise | Measured on the demosaic | On the decode (after white balance and the matrix to Rec. 2020), by the same estimate | The frame the phone has. A channel's is taken as three times the luminance's, as the server takes it; after a matrix the channels' noise is no longer independent, so this is rougher here. |
| The result's size | The frames' | At most what the budget holds | "Memory". |
| Frames of one exposure | A bracket like any other | A burst: the reference the sharpest of the first three | "A burst". |

## Tests

`cd Packages/TonaliteKit && swift test --filter MultiFrameTests` (36 tests, plain Swift, and the eighteen of "Low light") and, on a Mac, the seven of
`RenderTests/MergesTests.swift`.

On Linux (the CI's `swift:6.3-noble`, Swift 6.3.3, 2026-12-17): the merges' tests pass with Still's and Stitch's,
64 in all, the same numbers as on the Mac. They were built from a manifest cut down to the plain modules they need
(ColorScience, Develop, Still, Stitch, MultiFrame): the whole package did not build on Linux then, for reasons
that are not the merges' (`Decode/ProxyDecode.swift` and `ModelMasks.swift` reached for Core Image and Foundation's
`Data` there; it builds since 2026-12-18, docs/CI.md). Still's and Stitch's own loops did not compile there either,
until `Parallel.each` (docs/CI.md).

A real bracket or stack, by eye, with how long it took and the most the process held:
`HDR_PHOTOS=<a folder, or a.dng:b.dng:c.dng> swift test --filter aBracketOrAStackFromAnywhere` (`STACK_PHOTOS` for a
stack; `MERGE_OUT` the DNG written, `MERGE_BUDGET` the budget, `STACK_FORCE=1` to stack what does not look like one).

The server's own tests, translated, pass: a homography recovered across two stops (417 of 444 matches, each corner
within 0.75 px), unrelated frames not aligned, the DLT exact on four points, Horn's rotation, the eigensolver, a
single frame through the bands, a bracket of 11.5 stops (highlights within 0.03 %, shadows 2 % under, their noise
0.89 of the brightest frame's alone), a ghost dropped, a stack of five against its oracle (0.0263 against 0.0249).

The phone's, on made-up photos:

- **A bracket held by hand** (`aBracketHeldByHandMergesBackToItsRadiance`): 640 × 448, a radiance over 11 stops,
  frames at −2, 0, +2 EV clipped at their white, the outer two 3 to 4 pixels off (one turned 0.2°, one 0.2 %
  larger), their real steps 0.26 and 3.8 where they state 0.25 and 4. Merged: the steps measured within 1.5 %; the
  lit part 0.7 % from the radiance (median), 2.5 % at the 90th centile, 6.4 % at the 95th; the highlights the middle frame clipped
  0.6 %; the shadows 3 % where the middle frame alone is 8 %. Its edges are as hard as a pixel: the brighter frame
  resampled alone is 23 % off at the 90th centile.
- **What moved** (`whatMovedBetweenFramesIsLeftOut`, `aPlaceIsTheReferencesMoment`): a thing in the darkest frame
  only, or in the brightest, is left out; one in the reference is there, its edges and colours as they were; a sky the
  reference clipped is the darker frame's, but for what was before it by then.
- **A gain a frame** (`aBracketWhoseFramesHaveAGainOfTheirOwn`): the first real bracket's figures; the steps come out
  within 1 % with the files' BaselineExposure counted, and without it.
- **Moves and bends** (`aFrameIsPlacedBesideItsHomography`: within a sixth of a pixel, and under a quarter of the
  samples dropped; `whereAFrameStopsBeingLinearIsMeasured`).
- **Without EXIF, within a budget** (`aBracketWithoutEXIFAndABudget`).
- **Two half-focused frames** (`twoHalfFocusedFramesComeOutSharpEverywhere`): each sharp over half the view and
  blurred (2 pixels) over the other, one 0.8 % larger, 3 pixels off and a third of a stop brighter. Stacked: 0.0126
  from the sharp scene on the half that came from the other frame, where the reference's blur is 0.0589; 0.0036 on
  its own half; cropped by a block where the other frame did not see.
- **Not a stack** (`photosThatAreNotOneStackAreRefused`), **a stack within a budget**.
- **A burst** (`BurstTests`): eight frames of 640 × 448 with a sensor's noise, two of the first three blurred. On a
  tripod the merge's noise is 0.352 of one frame's (1/√8 is 0.354); held by hand, each frame a pixel or two off,
  0.264 (a resampled frame averages its own noise: √((1 + 7 × 0.444) / 64) is 0.253). The reference is the sharp
  one of the first three. A bright thing in one frame and a dark one in another are left out; 3.4 to 3.8 % of the
  samples are dropped in all, nearly all of them the two blurred frames' along edges. Each frame's step is measured within 0.15 % of none. Frames whose stated exposures drift
  by a quarter of a stop are still a burst (the limit is a third); two stops apart, a bracket; stating none, a
  bracket.
- Through Core Image: **what it does to highlights**; **a bracket of RAWs** (14-bit mosaics, its greens the first to
  clip: as bright as its middle frame within 0.08 %, the highlights within 1 %); **a rendered bracket whose red
  alone clipped**; **a stack of TIFFs given in the wrong order**; **a burst of eight RAWs** in a shot folder, merged
  by `series` (0.30 of one frame's grain, as bright within 0.13 %, what crossed one frame left out); **the test
  chart's bracket and burst**, as the simulator takes them.

The main camera's own size, for time and memory: `SERIES_AT=4224x3024 swift test --filter
aSeriesOfTheChartAtACamerasSize` (`SERIES_KIND=bracket` or `burst`): docs/PHOTO-MODE.md has what it measured.

## Limits

- **Two real brackets and one burst** (2026-12-24, an iPhone 17 Pro's), merged on Linux as the phone would; not yet on
  the phone with these rules, nor any series exposed as docs/PHOTO-MODE.md now has it. No real stack.
- **A ghost's place is one frame's.** Where a thing moved the picture is the reference's alone: as noisy as that frame,
  and clipped where it is, if what the darker frame saw there had moved.
- **A bracket's darker frame may hold little more** than the reference: 0.63 and 1.45 stops in the two real ones, asked
  for two, since the camera had given the reference less gain than its ISO says.
- **Hard edges** of a bracket held by hand: a frame moved by part of a pixel cannot say what the reference's pixel
  held, and its samples there are dropped as ghosts (15 % of the samples in the hand-held test, whose edges are all as hard as a
  pixel). A real lens leaves fewer.
- **Faint ghosts stay.** A thing that differs by less than about one and a half times the noise and 2 % of the light is
  averaged in, as noise is: a faint trail in a noisy burst. And where something crossed, fewer frames are averaged, so the
  place is noisier than the rest.
- **A burst of any other camera's photos is as sharp as its reference**, less what resampling takes: each other frame is
  resampled once (bilinear) onto it, which softens it a little. Photo mode's own are not ("From the sensels").
- **Where things move, a series is one frame**: what a wind moves is the reference's, with its noise and its
  demosaic's false colours. Following each on a finer grid (8 and 16 pixels) was tried and gained nothing worth it.
- **Rendered photos** merge as far as their tone curves agree.
- **White balance** is each photo's as shot, in both merges.
- **One homography a frame** in a stack: a camera that moved sideways before a near subject (by hand, close up) shows
  parallax, which no homography takes out. A bracket's frames may lie 4 pixels beside theirs.
- **Frames focused far apart** align less exactly: within 0.3 to 0.6 pixels of the proxy at its corners where
  their blurs differ by 2 or 3 pixels there, 1.4 at 5, 2.8 at 8 (a made-up card, each frame sharp over half).
  `Align.refine` (patches, Lucas and Kanade) is translated and could tighten it; it is not used yet.
- **A stack's flat places beside a blurred edge**: the blurred frame's edge spreads wider than the sharp one's, and
  takes a little of the flat beside it (0.004 to 0.006 mean error on the reference's own half in the tests). The
  server's too.
- **The noise is slow to measure in a debug build**: `Develop` is not optimised there (the modules with loops over
  every pixel are, by `optimised` in Package.swift), and its estimate takes 10 s a frame on the Intel Mac, most of a
  bracket's time. Not timed in a release build. The editor's own measure is the same call.
- **The largest result** is 20 million pixels for a bracket and 15 million for a stack at the default budget; a
  phone with room for more can be given a larger one.

## To bring back to the server

- The half pixel between `to_full`'s homography and `Accum::add`'s pixel centres.
- The fallback where the darkest frame does not see.
- Alignment at a half and a quarter of the proxy's size, for frames focused far apart.
- A stack's exposure steps, and the step taken out of `coarse_difference`.
- The trust test for a bracket's frames.
- A bracket's: the gain a file states, the step the picture agrees on, the frames held against the reference, where a
  frame bends, and its moves ("What the bracket's ghosts were"). And a burst's, which the server merges as a bracket.
- The merge from the sensels, should a server ever merge photo mode's series.
