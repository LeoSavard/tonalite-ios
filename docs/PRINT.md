# A paper print from close-ups of it

*Tonalité for iPhone. Built 2026-12-30. The other merges of photos taken before are in [PANORAMA.md](PANORAMA.md)
("From photos taken before") and [MERGES.md](MERGES.md).*

The owner's request (2026-12-29): old family prints whose negatives are gone, photographed in parts from close, merged
into one picture: "extract the most information possible from those prints". A panorama's merge does not do it: it
takes the camera for turning about one place, and a camera moved over a sheet of paper is the opposite.

**The screen**: Photos → Merge photos → **Printed photo** (`MergeKind.print`, `PhotoMerge.paperPrint`). The result goes to
Shots in a folder named `print-…`, listed as "Printed photo", and opens in the editor. One option, **Remove glare** (on unless turned off).

**How to take the photos**: the print flat on a table, the phone held over it and moved, not turned, each photo
overlapping the last by a third or more, in rows. One photo of the whole print may be among them: it helps place the
others and fills what they missed, and counts for little where they saw. Light from the side, the phone's own shadow
off the print.

## Taking one: the guide and the camera's screen (2026-12-30)

The owner (2026-12-30, on the printed photo): "add a grid like the panorama mode". A panorama's guide places its
points by how the phone turns (Core Motion). Over a print the phone moves and does not turn, so its motion says
nothing: the camera's own picture has to. `Packages/TonaliteKit/Sources/Stitch/PrintGuide.swift`, plain Swift:

- **The first photo is of the whole print**, filling the frame. Its details are kept at three sizes (1600, 1130
  and 800 pixels long), since a close-up shows them two to four times larger.
- **Where the camera is** (`find`): any picture after it (a close-up taken, or a frame of the preview: 420 pixels
  long is what is read) is found on the first photo by the details they share and the one map most agree on, as a
  print's photos are placed. Its four corners and its middle there, and how many times closer it is. Nil where
  fewer than 16 details agree: the guide then shows nothing rather than a guess.
- **The grid** (`plan`): from the first close-up found, rows and columns of points over the first photo (less a
  margin of 4 % for what lies around the print), 0.4 of a close-up shared between two neighbours (the merge wants
  a third), the outermost close-ups reaching the margin. Asked again when the hand comes nearer, with what was
  taken kept.
- **What is taken, what is next, what was left out**: `took(at:)` marks the point nearest a close-up's middle;
  `next` goes along the rows, back and forth; `holes` are points not taken between taken ones.

The test (`PrintTests`, the guide's): a first photo from 2.2 times as far as the close-ups; a close-up is found
within a hundredth of the first photo's width (79 details agree), 2.3 times closer; the grid is three by three; a
frame from another place, leaning, is found within two hundredths.

### The camera's screen

`App/Tonalite/PrintCamera.swift`, opened by **Take the photos** in Merge photos, Printed photo. It asks nothing of
that screen but the glare's choice and where to open the merge, so the camera's own screen could open it too (where
it is reached from is the owner's to say). The owner's choices (2026-12-30):

- **The ultra wide lens alone**, which focuses from nearest; a phone without one, its main lens. **No flash, no
  light**: either would be more glare on the paper.
- **It starts with one photo of the whole print**, then the close-ups.
- **The exposure and the white are held from the first close-up**, so the close-ups compare; the white once it
  stands still (1.5 s at most: iOS's own can be far off just after the camera opens, the Mac session's measure of
  2026-12-30). **The focus is each
  close-up's own**: the autofocus goes on, and the shutter waits (1.5 s at most) until the lens has stopped. A tap
  on the picture focuses there and leaves the exposure.
- **The points**: the camera's own picture is found on the first photo about five times a second (a frame of the
  sensor, 420 pixels long), and the grid's points are drawn over the picture where they are on the print: a ring
  for each still to take, the next one filled (at the picture's edge while it is off it), yellow for one left out
  between two taken, a dot for each taken, and a ring in the middle to bring the next into. Nothing is drawn while
  the picture is not found. The shutter is the person's: nothing is taken by itself.
- **The grid** comes from the first close-up found, and is planned again when a later one is a quarter closer. A
  close-up found nowhere on the first photo is kept and said: the merge places the photos itself.

**The frames are the sensor's**, four merged into each photo as a panorama's direction (`PanoramaCapture.write`),
in `Shots/print-…/` with `print.json` (`PrintCapture.Package`: the first photo, the close-ups, what was held).
**Merge** closes the camera and merges the close-ups (`PrintCapture.merge`: developed as a panorama's frames, each
turned upright, the first photo not among them), into `merged_print-….dng` beside them, which Shots shows as a
printed photo. Leaving before the merge deletes what was taken, after asking: nothing else in the app shows a
print's frames.

**The lens.** A photo the phone develops comes straightened; the sensor's frames do not (docs/PANORAMA.md, "The
lens"). So for these the merge finds the lens's distortion with the cameras (`PrintMerge.Options.lens`; Brown's two
radial terms, one lens for all the photos): two more unknowns in step 2, what is left measured where the lens drew
each detail, and the two held a little towards none (each costs as if every detail were moved by a thousandth
of it: nothing against a lens that bends, enough that a narrow lens which shows little of its bend comes out as
none rather than follow what the curl left); then the photos' details are matched again with the lens found, since one plane's map loses those the
lens bent away near the edges, and the fit is made again from there. Off for photos from Photos or Files.

**In the simulator** there is no camera: the print is the test world seen about one direction
(`PrintCapture.standIn`), the whole of it at 80°, a close-up at 36° turned to the next point (the stand-in hand goes
there by itself), and the picture's place is a plain dark screen with the points on it.

**Not checked on a phone or in Xcode** (2026-12-30): the screen is written on Linux, where the app does not
compile; it parses, and everything under it is tested (below). Not known: whether the sensor's ultra wide frames,
bent as they are, are found on the first photo as well as the made-up ones; how long a `find` takes on a phone, and
so how often the points really move (they jump from place to place between finds: they are not carried by the
phone's motion as a panorama's are); what the ultra wide's distortion really is and whether two radial terms are
enough for it close up; how the merge of sixteen 12 MP frames does for memory (they are kept in mapped files past
120 million pixels in all). The grid takes the print to fill the first photo: the print's own edge is not found.

## What it does

`Packages/TonaliteKit/Sources/Stitch/PrintSolve.swift`, `PrintMerge.swift`: plain Swift, tested on Linux.

1. **What the photos share** (`PrintMerge.pairs`): the details of each photo at about 1600 pixels on its long side,
   and at half that (`Details`, as photos of a panorama are placed); every photo against every other. Two photos of
   one flat thing are one 3 × 3 map apart: the map most of a pair's shared details agree on, of 500 tried, within 8
   pixels (loose: the curl moves a detail by that much), is the pair's, when 16 or more agree. A photo from further
   away is found by its fine details beside the other's coarse ones.
2. **Placing** (`PrintSolve.solve`): every photo is a camera somewhere over one plane: three numbers for how it is
   turned, three for where it stands. From the photo that shares the most, outwards along the pairs' maps; a pair
   whose own map puts a photo elsewhere than the chain does is two things that look alike, and is left out. Then all
   the cameras at once, by least squares on where each shared detail lands in the other photo of its pair (both
   ways; one far off counts less). The focal length is the photo's own (EXIF's, in 35 mm film's terms). The plane
   seen square is the print straightened: no edge is marked or looked for.
3. **The curl**: a print is not flat, and from a hand's width a millimetre of height is twenty pixels between two
   photos. The plane has a height at each point of a 9 × 7 grid, found with the cameras, held smooth and a little
   towards none. A photo that shares nothing with the others is left out and named.
4. **The picture** (`PrintMerge.sheet`): as fine as the middle photo of them all, as large as the photos of that
   fineness reach (a photo of the whole print adds no margin), at most 150 million pixels.
5. **Brought together** (`PrintMerge.settle`), twice: each photo's light on the picture at a quarter of its size,
   against the mean of them all; at each point of a grid 96 pixels apart, the move that best lays the one over the
   other (each window about its own mean, so a lighter photo is not a moved one), believed by how much there is to
   see there, smoothed across the photo. What the cameras and the curl left (a lens's own distortion, a curl finer
   than the grid) goes here.
6. **The light** (`PrintMerge.light`), at an eighth: a gain for red, green and blue a photo, from where the print is
   light (a phone exposes and balances each photo by itself). Then, with Remove glare, each photo's **veil**: what it
   still has over the mean of them all, smooth across it. That is light the paper threw back at the camera, and it
   adds the same to dark and light, which a gain cannot take off. All the veils together come to nothing, so nothing
   drifts; every photo's is then lowered by the least of them at each place, so the least veiled photo is believed.
7. **Each place** (`PrintMerge.rows`): from every photo that saw it (bicubic), by what each counts: less towards a
   photo's edges, and far less for a photo coarser than the picture. The photos whose light is well over what the
   lowest three tenths of them show are left out: a glossy or lustre paper's surface sparkles in one photo and not in
   the next. The rest are averaged, which is also what takes the camera's noise down.

The file: a linear DNG as the other merges write, the photos' camera named where all came from one, its notes saying
what was done, the last of them the method ("Tonalité print 1"). It opens as bright as its photos do: they are read as
the editor shows them, so no gain of a file's is still to come (`Frame.opens` 0, set where they are read).

## On the owner's first print (2026-12-30)

Seventeen HEICs of an iPhone 17 Pro (the ultra wide, close: about 6.5 cm from the print; one of the whole print and
sixteen of parts), on a Linux machine of 48 threads, read whole: 6920 × 4723 in 32 s. 122 pairs believed, 0.43 px
left at the size the details are found at; the photos moved 1.4 px to be brought together, then 0.4. By eye against
the photos: as sharp as the best single photo of a place, the surface's sparkle and the patches of glare in the dark
parts gone, the noise and the phone's own smoothing marks averaged out. What is on the print (dust, scratches,
scuffs) is in the picture.

## Tests

`StitchTests/PrintTests`: the cameras and the curl found from details scattered over a curled print (0.006 px left;
0.04 taken for flat); six made-up photos of a curled print, exposed each on its own, merged: all placed, the picture
within 0.006 of a clean photo of it, and no further with a sparkle put in one photo. `realCloseUpsOfAPrint` merges a
folder named by `TONALITE_PRINT_FRAMES` (plain linear files; its header says how they are laid out).
`theLensIsFoundWithTheCameras`: the details as a lens of −0.12, 0.02 drew them, six wide photos: 0.78 px left taken
for a pinhole, 0.015 with the lens found (−0.122, 0.020). `aPrintTakenWithTheStandInCameraIsGuidedAndMerged`: what
the screen does with the stand-in camera, end to end: the whole print, a close-up at each of the guide's twelve
points (each found within three hundredths of where it was aimed), written as the camera writes them, merged from
the folder with none left out, its lens found to bend nothing (0.0001, 0.0000) and the picture the size of one
merged without looking for a lens. The stand-in's picture has corners pulled outwards either way: its close-ups are
the camera turned on the spot, whose frames spread on a plane, not a fault of the fit.

`RenderTests/PaperPrintTests`: `PhotoMerge.paperPrint` from photos in files, as the app calls it: six made-up close-ups
of a made-up sheet as JPEGs, one stored on its side, all placed, the merge as large as they saw it and opening within
0.15 stops of its photos, with Remove glare and without; a photo of something else left out and named.

**At a camera's size** (`atACamerasSize`, run with `TONALITE_MEMORY=1`; an Intel MacBook, 2026-12-30): sixteen photos of
12 MP at the phone's budget (read at 78 %), 9249 × 6793 in 167 s, 68 of them placing the photos and 50 drawing.
The most memory the process held was 1.56 GB, while placing; 0.9 to 1.1 GB in the other parts. iOS ends the app at
about 3.4 GB.

## Limits

- **Not run on a phone** (2026-12-30): the app's part is built and walked through in the simulator. The photos are read
  as a panorama's are, to 120 million pixels in all: sixteen 12 MP photos at 78 % of their size. The memory is known
  from the Mac (above); the time a phone takes is not. Each photo's veil is kept on the whole picture's grid, so many
  photos of a large print take more: by arithmetic about 28 MB a photo at the largest picture, 1.1 GB for forty.
- **Tuned on one print, one phone and one lens**: a lustre print, an iPhone's ultra wide from close, HEICs the phone
  had already straightened. Another camera's lens bends its photos, which only step 5 takes up; a mirror-glossy
  paper's glare is not smooth, and may show as patches. The numbers that decide what is sparkle (0.003 and 4 % of a
  place's light) assume a picture whose white is near 1.
- **The print's edge is not found**: the picture shows what lay around the print, to crop in the editor.
- **Dust and scratches** are the print's own and stay; the editor's retouch is for them.
- The made-up test does not show that taking the veil off helps (its photos are too small for a veil's smoothing):
  that was judged on the real print alone.
- No one has merged a print on the server: the server has no such merge (docs/PEER.md, P-94).
