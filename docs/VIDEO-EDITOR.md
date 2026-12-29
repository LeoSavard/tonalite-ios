# The video editor

The owner's direction (2026-12-13): "Use the web NLE as a base. In the context of the video editor, use the tonality
editor as a colour grading pass." The base is Tonalité NLE's web editor (tonality-nle `crates/nle/web`, and
`crates/nle/src/project.rs` for projects and exports), since the editor part has not landed in tonality-editor yet
(docs/ONE-APP.md).

## What it is

Home has two zones since 13 December (the owner: "start with a video or photo choice, then videos and photos each
have a recents section"), each with a word on what developing means there. **Videos**
(`App/Tonalite/VideosPage.swift`) is laid out as Photos is since 26 December (the owner: "The video library should take
inspiration from the photo library, its confusing to look for movies in takes instead of recents"). It holds:

- **From Photos** and **From Files**, copied into Documents/Videos: one video brought in opens on its own page, as a
  photo chosen does; and **Your server**, where it lets the phone in.
- **Recent**: what was recorded, brought in or opened lately, the latest first, timelines, films and takes in one row
  slid sideways, each saying what it is and when; held, **Remove from Recent**. When each was opened is kept in
  `Recent/videos.json`, beside the photos' own.
- **Timelines**, the latest first, each opening its editor, and **New timeline** ("Name of the new timeline"); held,
  **Delete the timeline** (its clips and exports stay).
- The **Library**: every movie on the phone, two across, newest first by when it was recorded. A film (what the phone
  developed of a take, `developed.mov` and the rest of Capture's `MosaicDevelop.filmNames`; what your server made of
  it; a video brought in; a clip of your server) opens its own edit. **A take not developed yet is there too**, with a
  picture of its own: one frame of its mosaic developed at half size (`TakePoster`), made once and kept in the app's
  caches. **Develop** is on its tile, as Merge is on a burst's, with its progress and **Pause**; one asked for while
  another is developed waits its turn, in the same background task (`DevelopQueue.add`), so it is developed with the phone
  locked too. The bin deletes, after a question. A film's tile, held, has **The take's files**
  (the take's own page: its files, and sending it).
- **Develop or send all**, on the Library's line: Takes, for every take at once and for your server.
- The camera button at the bottom right, in video mode (Photos' page has its own, in photo mode; Home's keeps the
  mode last used).

**Two steps** (the owner, 2026-12-26: "It should be easier to change the settings for developing a take, they are buried in
the video mode or the takes page and it's not obvious that the process takes two steps"): a take is recorded, then developed
into a film. **Develop**, on a tile, on a take's page or for every take, opens a sheet (`DevelopSheet.swift`), as Export does for
a photo: the two steps, the first ticked; where, if your server can develop it too; the film's size, format and rate, and whether
the recording goes after, each remembered; about how large the film will be; and Develop in the bar. The same settings are in
Settings → Camera, "Developing" (`DevelopOptions`), those for a test folded under More. The camera says "Recorded · develop it in Videos" for a
few seconds after a take (or how many takes wait there, when more than one), and Home how many takes are left to develop, under Videos.

A **timeline** (`App/Tonalite/VideoEditor.swift`) is the web's page on a phone, in its words:

- **The viewer**: a clip of the storyline plays whole, as edited, from its in point, so that **Set in** and **Set
  out** take the playhead. **Earlier**, **Remove** and **Later** move it; **Edit the clip** opens its own edit.
- **Storyline**: the clips in order, its length and "60 fps HLG"; **Play** plays it all; **Export** writes it.
  **Add video**: **From your clips**, **From Photos** or **From Files** (the owner, 2026-12-13: "I couldn't find how
  to add videos to the timeline"), each added whole at the end. In **From your clips** each + turns into a check
  for a moment, the row says "In the storyline ×2" and the title counts the storyline's clips (the owner,
  2026-12-15: "the app did not indicate in any way that the clip had been added to the timeline, so I added it
  twice").
- **Exports**: what was exported, to play or share.
- The menu at the top right: **Rename**, and **Delete this timeline** (the owner: "or remove an existing timeline").

Where Home has got to is kept while a photo is open in the editor (`HomeNavigation`): grading a clip opens a still of
it in the photo editor, and **Back to Tonalité** returns to the clip.

## A clip's own edit

The owner (2026-12-13): "The video section must include a way to go into a video and edit it separately from the
timeline, audio levels, stabilisation, colour grading, etc. and the changes must be applied in the timeline."
`App/Tonalite/ClipEditor.swift`, kept as Cut's `ClipEdit` (plain Swift, tested on Linux) by the clip's key, all of
them in Documents/Clips/edits.json, and applied by `StorylineComposition` wherever the clip is used, but for the grade:

- **Grade**: the clip's in the library ("The grade", below). A timeline's piece starts with it and then has its own.
- **Sound**: **Level**, −40 to +12 dB in half decibels, and **Mute**: an audio mix, each clip's level from where it
  starts on the storyline.
- **Steadying**: by the phone's motion where the clip is a take of Tonalité's camera (below), otherwise by the
  picture (`Export/SteadyAnalysis.swift`, `Cut/ClipEdit.swift`'s `Steadying`): every frame read 1024 pixels wide
  (the decoder scales it: scaling the full frame afterwards with Core Image took 42 of 44 s on a 4216 × 3016 take
  of 434 frames on the Mac, 16 s now, the decode itself 5 s and Vision 2 s; 2026-12-15), its shift from the frame
  before found by Vision's translational registration; the path of the picture their sum,
  smoothed by a Gaussian of 0.6 s; each frame shifted from its path to the smooth one, at most a tenth of the frame
  each way, and the picture enlarged by just what the largest shift needs (up to a fifth). In the stored picture,
  before the clip's rotation. Turns and tilts of the camera are not undone. Vision's registration finds whole pixels:
  read 256 wide at first, a hand-held take of the owner's measured no shake at all (its shake, about 5 pixels of a
  4216-pixel film, was under one pixel there), hence 1024. Near either end of a clip the Gaussian narrows to stay
  even about the frame, so that a pan keeps its course to the ends (the first and last frames are left as they are).
  The tests: a pan with a shake of ±1 % every other frame steadies to within 0.2 % a frame of the pan; Vision's sign
  checked on a picture moved 10 and 6 pixels. The clip editor says which way a clip was steadied.

  *The crash of 2026-12-15.* The owner's app died twice steadying a take, and the phone kept no report. Found with
  `TonaliteCrawl/SteadyOnPhone.swift` (the app launched with `-steady.log YES` keeps a diary of the measure with its
  memory in Documents/steady-log.txt; `TONALITE_PHONE_STEADY=picture` asks for the picture measured even where the
  take has its motion): each frame's buffer and Core Image's and Vision's objects are autoreleased and, in the
  measure's task, lived until it returned: 3 MB a frame at 1024 wide (143 → 1475 MB over the take's 434 frames,
  8 s on the iPhone 17 Pro); read full size, as then, 51 MB a frame, past the app's 3.4 GB in about 65 frames,
  two seconds in. Now each frame is let go before the next (an autorelease pool a frame). The owner's two takes of
  2026-12-13 also had no `stats.json` (below), so they took this path at all; by the motion they steady in 0.1 s.

### Steadying by the phone's motion

The owner (2026-12-13): "integrating the motion.csv into the stabilisation algorithm". Tonalité's camera writes,
beside each take, Core Motion's attitude about a hundred times a second (`motion.csv`: `t` on the host clock,
`qw,qx,qy,qz` the phone in a world frame with z up), each frame's capture time, its time in the movie and the
camera's intrinsics (`frames.csv`: `t`, `movie`, `fx`, `cx`, `cy` in the sensor's pixels), and the sensor's size
(`stats.json`'s `captureSize`; where a take's stop was cut short and it has no `stats.json`, as the owner's two
takes of 2026-12-13 20:32 and 20:33 were by the watchdog, `mosaic.json`'s `sensorWidth` and `sensorHeight`, else the
film's own size: `motion.csv` and `frames.csv` alone make a take steadied by its motion); Capture's `Motion.swift`.
`Cut/MotionSteadying.swift` (plain Swift, tested on Linux):

1. **Where the camera looked at each frame**: the frame's movie time to the host clock through `frames.csv`
   (between frames in proportion), the attitude there (slerp between samples), turned into the picture's axes by
   `TakeMotion.cameraFromPhone`: the picture's x is the phone's −y, its y the phone's −x, the lens out of the back
   (−z). Fitted on two of the owner's takes against Vision's shifts between frames: on a sharp take at 60 fps the
   motion predicts Vision's shifts within 1.6 pixels a frame (Vision 1.08 × the motion's), best with the samples at
   the frames' own times (0 ms; −7 ms on a dark take, where Vision is unreliable).
2. **The smooth path**: the quaternions averaged under a Gaussian of 0.6 s (σ in frames), along one hemisphere,
   narrowed near the ends as above.
3. **Each frame turned** from where it looked to where the smooth path looks: the homography `K · Cₖᵀ Sₖ · K⁻¹`, with
   K the intrinsics in the film's pixels (the sensor's picture cropped about its middle, or scaled where the film is
   smaller by a quarter or more: a half-size develop) and the enlargement about the picture's middle folded into
   K⁻¹. It undoes turns about all three axes, the roll included, which a shift can't.
4. **The enlargement**: the least that keeps the turned frame covering the picture for nine frames in ten, at most
   `1 + 2 · margin` (a fifth); a frame that would show its edge even so is turned only part of the way (its turn
   slerped towards none until it covers).

Kept in the clip's edit as `Steadying` with `homographies` (nine numbers a frame, row-major, from a pixel of the
steadied picture to the frame's, y down) and `size` (the film's width and height they are in); an edit kept before
reads as a steadying by shifts. The compositor (`Export/VideoGrade.swift`'s `steadied`) takes the nearest analysed
frame's homography, maps the frame's corners through its inverse, and warps by Core Image's `CIPerspectiveTransform`
(exact for a homography: four points fix it), in the stored picture before the clip's rotation, then crops.

Measured on the Mac (`RenderTests/SteadyByMotionTests`, `STEADY_TAKE=…/developed.mov`): every frame as the compositor
turns it, the mean difference of each frame from the one before (512 wide, the middle 80 %, of 255), and the shake
left by Vision at 1024 wide (whole pixels, so coarse):

| Take | Frames | As shot | By Vision | By the motion | Reading the steadying |
|---|---|---|---|---|---|
| The owner's hand-held take (compare-20261212, 4216 × 3016, 60 fps) | 240 | 1.51 (5.1 px) | 1.42 (3.3 px) | **0.98** (2.7 px) | Vision 22 s; the motion 0.13 s |
| A take on the charger (autopilot 20261210-014656, still) | 300 | 0.68 | 0.68 | 0.69 (zoom 1.0002) | Vision 32 s; the motion 0.18 s |

Steadied by the motion, the hand-held take's frames differ a third less; the still one is left as it was, but for its
resampling. Reading the motion costs nothing next to measuring the picture, so a take with its motion beside it is
steadied by the motion, and others by the picture.

Not yet: **rolling shutter** (the sensor reads its rows over some milliseconds while the phone turns, so a frame is
sheared, not only turned: a homography per band of rows, from the motion at each band's time, would undo it); the
lens's distortion (the intrinsics are a pinhole's); the phone's movement as opposed to its turns (Core Motion's
acceleration is in `motion.csv`, but a shift of the phone moves near things more than far ones, which no single
homography undoes); and a choice of how steady (the 0.6 s is fixed).

### Framed on its people (2026-12-28)

The owner's ask (2026-12-27): record the whole frame, and still have the path a Center Stage camera would have taken,
on or off afterwards. The system's Center Stage never says where it crops (docs/SENSORS.md), so the path is ours. The
camera writes where its detector finds people beside the take (`people.csv`, Capture's People.swift); the clip's page
offers **Follow the people** where that file is there, and keeps the result in the clip's edit as `framing`
(`Cut/Framing.swift`, plain Swift, tested on Linux):

- At each of the detector's times, everyone found (a face widened to its head and shoulders; an animal only where no
  person is) and the window that holds them: the picture's own shape, the people taking `closeness` of its side
  (0.55, the slider How close: 0.3 to 0.85), no smaller than a quarter of the picture.
- On an even clock, fifteen a second: the latest the detector said; when the people are lost, the window stays 1.5 s
  where they were, then opens to the whole frame.
- Eased by a Gaussian of one second (the centre, and the side by its logarithm), then kept on the picture.

Kept as `{"times","cx","cy","size","closeness","seconds"}`: the window's centre and side in shares of the stored picture
(before its rotation), from the top left. The compositor (`Export/VideoGrade.swift`'s `framed`) shows the window in the
clip's place, after the steadying and before the turn and the grade; the clip keeps its size. Off forgets the window:
the take was never cropped. How close asks for the window again from the same file, which takes no time.

Not judged on a real take yet (the first builds with `people.csv` went on the phone 2026-12-28): the numbers above are
a first guess for the owner's eye. No server renders it: a render there is refused while it is on (docs/PEER.md, P-91).

## Projects

`Cut/Project.swift` (plain Swift, tested on Linux) reads and writes the web's JSON as it is: `id`, `name`, `width`,
`height`, `fps_num`, `fps_den`, `items` (`key`, `in_s`, `out_s`), `updated`, a missing field taking the web's default
(3840 × 2160, 60 fps). The checks before a save or an export are the web's (`validate`). The phone keeps them in
Documents/Projects, which the Files app shows. A clip's key on the phone is its path under Documents; the server's
library keys are its own, so a project moved between the two needs its keys matched (with Takes' sending, later).

The phone adds two fields the server's reader ignores: `grade`, the clip's recipe, and `grade_from`, the still it is
edited on. The sounds apart (`audio`, `sound_apart`, below) the server reads and keeps.

## The timeline's page (the owner's layout, 2026-12-16)

The page never scrolls (`VideoEditor.swift`, `TimelineTracks.swift`). From the top:
- **The picture**, in the timeline's own shape (the page around it, so portrait reads as portrait), with no
  controls of its own: a tap plays or pauses. As large as its shape can use (the owner, 2026-12-23: "always favour
  the biggest player possible"): upright, its height is the least of the page's width over the timeline's aspect and
  what is left once the controls and the timeline at its least are laid out (the picture is laid out first, by its
  layout priority); sideways, beside the rest, its width is the least of the page's height times the aspect and the
  page's width less 340 points for the controls beside it (`besideLeast`, the transport row's width). The timeline
  takes what is left. On an iPhone 17 Pro, a 16:9 timeline: upright 370 × 208 (it was 334 × 188, the meter beside
  it), sideways 366 × 206 (it was 317 × 178, half and half). A portrait timeline upright is as tall as the page
  leaves it with the timeline at its least.
- **Full screen** (the owner, 2026-12-23: "a way to watch full screen and have play controls in that mode";
  `FullScreenPlayer.swift`): the sign in the picture's corner (`video.fullscreen`, "Full screen"; `clip.fullscreen` on
  a clip's page) shows the picture over the whole screen on black, in the timeline's shape, turning with the phone.
  It is the page's own player, so the same composition plays, graded, from the same playhead, and the page is where
  full screen left it. Over it: leave (the collapse sign, top left, or a swipe down), Play or Pause in the middle, and
  a scrubber between the playhead's time and the length (let go, it plays on if it was playing). While it plays, the
  controls go after 3 seconds; a tap brings them back, a tap while they show hides them; with VoiceOver on they stay.
  Not while a clip is being transformed on the picture (its handles have the corners).
- **Undo, redo, the time, Play, History and Export.** History is the photo editor's tree (`TimelineHistory.swift` on
  `VersionTreeList`), each version named by what changed. Its first version is the timeline as it was made (its name,
  frame and settings, nothing in it), so opening it brings back that frame and adds no step; a tree begun from the
  blank timeline, before 2026-12-16, is given that start when read (the owner's report, 2026-12-16). What is set
  before the first clip (the shape, the rate, the name) is still the making of it: it goes into that first version.
- **The tools:** + (your clips, Photos, Files), **Grade** (the chosen piece's own grade, lit where it has one; held, the
  library's or none), the clip's own page (its sound and steadying, wherever it is used, and its grade in the library),
  then, for the chosen clip, its place in the frame, cut at the playhead, separate its sound, remove.
- **The timeline:**
  - Time runs left to right under a playhead fixed in the middle. Scrolling scrubs the picture, playing scrolls the
    timeline, and a pinch zooms. It opens whole and stays whole as clips are added, until a pinch. A drag moves it
    across (scrubbing, gliding on after a flick) or up and down (the rows), never both at once; the ruler stays above
    the rows (2026-12-16). The timeline's own pan, not nested scroll views, which lost the drag so the playhead
    wouldn't move (the owner's report, 2026-12-16; `ScrubCrawl`); the rows and the ruler are moved by negative
    padding, which moves them on the screen (alignment guides there moved nothing: the time changed, the timeline
    stood still, the owner's second report). A chosen clip's brackets take a drag only a few points beyond them, so a
    drag begun on the clip itself scrubs. Going back from the page is by the screen's edge
    only: iOS 26's swipe anywhere to go back is off there (`EdgeSwipeOnly`), so a drag on the timeline is never taken
    for it.
  - Held still mid-scrub, or while trimming, the timeline zooms in about the playhead or the edge, a few points a
    frame, and goes back half a second after letting go; while trimming, the picture shows the frame at the edge.
  - The storyline is the first row; where the rows leave room (one row of sounds apart at most), each clip's sound
    is drawn under its picture as a waveform, without being separated. A clip's sound separated from its picture goes
    in the rows below, overlapping sounds stacked. The storyline and one row are in view at the least
    (`TimelineTracks.least`; sideways one row, `leastBeside`, so a chosen clip's timing and Level rows still fit
    the column); the timeline takes what the picture leaves (2026-12-23), and more scroll within it.
  - **The level meter** beside it, as tall as it (the clip mark by the ruler, the bars by the rows), on the side away
    from the controls' hand: left for the right hand (the owner, 2026-12-23: "left of the timeline, not the video
    player"; it was beside the picture). Its reading as before (docs/DESIGN.md, "A piece's own level and the level meter").
  - A tap chooses a clip or a sound: a yellow outline, with a bracket at each end. Dragging a bracket trims (a clip's
    in or out, the clips after it following; a sound's start or end). Holding a bracket still for a moment makes the
    drag fine, a tenth as far, with a tap felt.
  - Holding a clip lifts it to move: a storyline clip drops into its place among the others, a sound anywhere in
    time, to the playhead when near it.
  - A clip's title: the film's sign, a settings sign when its own edit was changed, its name; a speaker crossed out
    where its sound was separated.
- **Beside the menu:** the timeline's settings, a tap away. The ⋯ menu holds Rename, Exports and Delete.

**Item ids** (2026-12-16, tonality-editor docs/VIDEO.md "Item ids"). Each storyline item and each sound apart has
its own `id`, saved: a lowercase UUID made when it is made (`Project.newID`), kept through every trim, move, grade and
separation; a cut in two keeps it on the first half and gives the second a new one, a sound separated is a new entry
with its own, a clip added twice is two ids. One read from JSON is kept as it came (1 to 64 bytes), one used twice in a
list replaced; a timeline saved before ids is given them once, in its file, when first read. So your server merges two
devices' changes item by item, and its answers' ids are the phone's from then on.

**Sound apart.** `Project.sounds`, `"audio": [{id, key, in_s, out_s, at_s}]`, and `Item.soundApart`, `"sound_apart"`,
agreed with the server, which keeps and renders them (tonality-editor `video-prores-raw` dc83721). A separated clip's
picture is silent; the same button on it brings its sound back, and the sound apart goes (`rejoinSound`). Each sound plays at its clip's own level, whole: one that
goes on past the storyline's end holds the timeline open ("Placing clips around the storyline", `Project.length`; cut
at the storyline's end until 2026-12-17). The web's timeline page keeps these fields but doesn't show them yet.

**Whose sound it is** (the owner, 2026-12-18: "Fix it properly"). A sound separated from a clip says so: `"owner"` on
its `audio` entry, the `id` of the storyline item or lane clip it came from (`Sound.owner`; left out where there is
none). Bringing a clip's sound back removes the sounds that name it and no other. A cut of a separated clip cuts its
sounds at the same moment: the part before stays the first half's, the part after is a new sound that names the
second half, so bringing one half's sound back leaves the other half's alone. Before, a sound was found again by its
clip's key and the seconds it played, and bringing one half's sound back took the other's with it. A sound follows
its clip between the storyline and the lanes (the id changes there, and the sound's `owner` with it), and stays, still
naming it, when its clip is removed. **A sound saved before owners** has none and is read as it is, not rewritten: it
is taken for a clip's by the rule of then (the same key, playing seconds within the clip's cut) at the moment the
clip is cut, moved between the storyline and a lane, or has its sound brought back, and is given its owner then;
where two separated pieces of one clip share one old sound, each takes the part it plays and the other keeps its
own. Your server is sent the field and gives it back (`ServerTimeline`'s `soundFields`); a phone from before it
ignores it, writes its sounds without it, and brings a sound back by the rule of then.

## Transform (the owner, 2026-12-16)

"The clip geometry tools … moving the position of clips in the image, overlaying videos, text, images." The owner's
calls (2026-12-16): a clip's place in the frame belongs to **each use** of it in a timeline (an item's, not the clip's
own edit); overlays go on **free lanes** above the storyline, like the sounds apart, with a box drawn by holding a
blank space and dragging to choose every clip of a lane it covers; **Transform first**; the **phone first**, the
server's export and the web after.

- **The data.** `Project.Item.transform`, saved as `"transform": {"x", "y", "scale", "rotation", "crop": {"left",
  "top", "right", "bottom"}}` (Cut/Transform.swift), left out when it moves nothing; a missing key is its default.
  `x` and `y` move the picture's centre in fractions of the frame's width and height, right and down; `scale` 1 is as
  the timeline fits or fills it; `rotation` is clockwise in degrees, about the frame's centre; the crop is what goes
  from each side, in fractions of the picture, the rest staying where it was. A cut clip's two halves keep it.
- **The picture.** The compositor (`FrameGrader.write`) fits or fills the picture, then crops, scales, turns and moves
  it by `Transform.matrix`, the one the viewer's outline is drawn with; a picture scaled up is read at the detail it
  is shown at. The export is the same path.
- **The tool.** The crop-and-turn button, for the chosen storyline clip (a second tap turns it off): the playhead goes
  into the clip, paused; its outline in yellow on the viewer; a drag moves it, a pinch scales it, a twist turns it, a
  corner's handle scales it about its centre; the frame's middle and the square angles catch it, with a guide and a
  tick. Crop puts handles on the edges, each cropping its side along the picture's own axes; the whole picture is a
  dashed line. Under the tools: Crop, the scale and the angle, Reset. While dragging, the frame is composed again
  thirty times a second with the transform being dragged (`LiveTransforms`), the storyline not made again, and each
  layer's developed picture laid again from its kept texture rather than developed again (`FrameGrader.Developed`:
  the same layer of the same composition at the same moment), the size it is developed at moving in steps of two
  during a pinch (the owner, 2026-12-16: the picture stuttered behind the outline, each step a whole develop). A
  change is kept a moment after the last movement without clearing the gesture, so a pinch held still and moved again
  goes on from where it was.
- **History** names it "Clip 2 placed", "Clip 2 cropped", "Clip 2 reset in the frame"; a clash is "Where clip 2 sits
  in the frame".
- **Your server** keeps the field (it keeps an item's fields it doesn't know) but doesn't place pictures yet: Export
  on your server refuses a timeline with a transform, saying to export it on this iPhone.
- **Next:** titles.

## Overlays (the owner, 2026-12-16)

Videos and pictures over the storyline, on free lanes (the owner's call): each keeps its own time when the storyline's
clips move, as a sound apart does.

- **The data.** `Project.overlays`, saved as `"overlays": [{id, kind, key, in_s, out_s, at_s, lane, transform,
  opacity, from}]` (Cut/Overlay.swift), left out when there are none. `kind` is `video` (a clip of the library, cut by
  its in and out, with its sound) or `picture` (a still in Documents/Pictures, `in_s` 0 and `out_s` how long it shows,
  4 s when added). Lane 0 is just above the storyline; a higher lane is drawn over a lower one. Two overlays never
  overlap on a lane: one put where another is goes to the nearest free lane above, and an empty lane under a used one
  closes up. A trim stops at a video's clip and at its lane's neighbours. Lanes run from -16 to 16 (`Project.lanes`,
  what a file's `lane` is read within: 17 over the storyline, 16 under it): where every lane of a side is taken at
  one moment, a piece added goes on the side's last lane after everything there, and a move or a slower speed that
  would need another lane is refused (2026-12-17; an eighteenth piece went to lane 17 before, which read back as 16,
  over another).
- **The picture.** A stretch of the composition between each start and end of a clip or overlay is a stack of layers
  (`GradeInstruction.layers`, `Layer`): the storyline's clip, then the overlays lane by lane, each with its own grade,
  turn, steadying, transform and opacity, laid over the one under it over black (`FrameGrader.compose`, a pair of
  textures each, sized to how large it is shown). A lane of video overlays is a video track and a sound track; a
  picture is read once from its file, an HDR photo's gain map applied (`Pictures`). An overlay past the storyline's end
  plays whole, over black (`Project.length`; cut at the storyline's end until 2026-12-17). The export is the same path.
- **Bringing media in** (the owner, 2026-12-16; `WaitingArea.swift`). The + is one menu: Import from Photos (photos
  and videos; a picture kept as Photos holds it, with its edits), Import from takes (the takes and videos on this
  iPhone), Import from Files (movies and pictures), Import from your server (its clips, where it lets this device
  browse them). What is chosen waits in a row above the timeline. The person moves the timeline to where it should
  go, then holds a piece and drags it onto the timeline: on the storyline it goes in among the clips (a yellow line
  where), on a lane over the storyline from where it was let go, above the highest lane on a new one (its length
  outlined). A picture dropped on the storyline lies over it instead. Placed, it leaves the waiting area, chosen.
  VoiceOver: each piece's actions put it in the storyline or over it at the playhead.
- **On the timeline.** The overlays' lanes above the storyline, the highest at the top, the storyline kept in view. A
  tap chooses one (its brackets trim it, the playhead following its edge); held, it moves in time and from lane to
  lane, to the playhead when near it. The Transform tool places it as it does a storyline clip, with an Opacity slider
  in its row. Edit clip edits a video overlay's clip.
- **The box.** Holding a blank space and dragging draws a box that chooses every clip, overlay and sound it covers
  (outlined in yellow, without brackets), the timeline scrolling when the box reaches an end. The bin removes all
  those chosen; holding one of them moves the overlays and sounds among them together (the storyline's clips keep
  their order). A tap on a block or a blank space lets them go. VoiceOver: "Choose with the others" on each block.
- **History** names "Overlay added", "Overlay moved", "Overlay trimmed", "Overlay placed", "Overlay's opacity".
- **Your server** keeps the field (proposed to it 2026-12-16); its export doesn't compose overlays yet, so Export on
  your server refuses a timeline with overlays, saying to export it on this iPhone. A video overlay's clip goes by the
  server's key where it has one. A picture's key is its content key (Server's `ClipKey`, a clip's function; the
  server's review, 2026-12-16), the file named by it in Documents/Pictures, its place in `from.path`; a timeline's
  missing pictures go as the imported videos do, take `imported` under the day each was taken, by their own names,
  Immich asked first where footage goes there (the owner, 2026-12-16).

## Placing clips around the storyline (the owner, 2026-12-17)

"The picture on top of the video does not show, the timeline is also set to the length of the clip … I cannot place
an image on the same timeline as the video or underneath it … it should be more flexible in how it allows me to place
clips around."

- **The timeline's length** is from its first frame to its last, whatever holds it (`Project.length`): the clock,
  the scrub, play and the export run to it. A picture after the storyline's end was cut away before. The composition
  holds itself open with a second of black stretched over the whole timeline on a track no layer draws (`Filler`):
  AVFoundation drops an empty stretch at a track's end.
- **Lanes under the storyline**: an overlay's `lane` below 0 (-1 the nearest), drawn beneath the storyline (it shows
  where the storyline is cut, moved or smaller), listed under the storyline on the timeline. Lanes close up toward
  the storyline on both sides.
- **Pictures in the storyline**: an item of `kind: "picture"` (its key a picture's, in 0 and out its length), a
  stretch of no film whose layer is the still; trimmed with no clip to run out of. Its in stays 0 (a trim at its
  start comes off its length, and each half of one cut shows from 0), and it has no speed and no sound to separate
  (2026-12-17; one read with an in point or a speed has them folded into its length).
- **Moving between them**: a storyline clip held and let go over the storyline or under it goes onto a lane there,
  from where it was; a lane's clip or picture let go on the storyline goes in among its clips (a clip at another speed
  or with its sound apart stays in the storyline). VoiceOver: "Move to a lane over the storyline", "… under", "Put in
  the storyline".
- **Any clip moves** (the owner, 2026-12-17): a lane's clip has its own `speed` and `sound_apart` (silent there, its
  sound playing from the sounds' rows), kept both ways between the storyline and the lanes; the Speed menu sets a
  lane clip's too.
- **A row's start anchors its blocks**: each row draws a full-width, invisible anchor first, so a lone block placed by
  its time is drawn there (a lone overlay was drawn at the row's start: the owner's picture at 36.8 s showed at 0).
- **Brackets and short clips**: iOS widens a small control's touch, so a short chosen clip's brackets reach over most
  of it. A drag from a bracket trims only when it goes sideways, or after it is held still a moment; one that goes up
  or down moves the clip, its edge put back.
- **Room to drop**: where the rows don't fill the timeline, the storyline sits in the middle, a space above it for a
  new lane over it and one below for a new lane under it; a waiting piece goes where it is let go by the same rules.
- **Your server**: Export there waits for its capabilities' `video.storylinePictures` and `video.lanesBelow`.

## SDR in an HDR timeline: the owner's A/B (2026-12-17)

"SDR, before external drive with an A/B." Timeline settings → Picture → SDR clips (A/B), shown for an HLG or PQ
timeline, on the viewer and in the export alike (`Encoding.sdrAsOnSDR`, saved as `sdr_as_on_sdr` while it is an A/B):

- **A, as converted** (the phone until now): AVFoundation converts an SDR clip's frames into the timeline's colour
  before the compositor sees them; read back in Core Image's linear light, an SDR grey of 0.18 stays 0.18 (measured,
  `sdrClipsMiddleTonesAreKeptBrighterInBThanInA`), and an HLG screen's system gamma (1.2) then shows its middle tones
  darker than an SDR screen does. White sits at reference white.
- **B, as on an SDR screen**: the SDR clip's light raised to the power 1/1.2 first (`GradeCompositor.asOnSDR`), so the
  system gamma brings its middle tones back where an SDR screen shows them; white and black stay. Closest to the web,
  which places SDR with libplacebo, white at 203 cd/m². Applied to clips tagged SDR (their track's own tags), photos
  without an HDR gain map, and titles.
- The owner chooses by eye on an SDR clip, a photo and a title; the other goes, and the choice goes to the server.

## Speed and fades (the owner, 2026-12-17)

- **Speed.** A storyline clip's `speed` (0.1 to 16; offered ¼×, ½×, ¾×, 1×, 1.5×, 2×, 4×, the fractions written as fractions everywhere: the owner, 2026-12-17): its cut kept, its length on the
  timeline the cut divided by it (`Item.duration`); the composition scales its stretch of the picture and sound tracks
  (`scaleTimeRange`), the sound keeping its pitch (the player's and the export's `.spectral`). Its in and out stay in
  the clip's seconds: a bracket dragged a second moves them `speed` seconds, a cut at the playhead falls at the clip's
  second under it, and a sound separated keeps the speed. The steadying reads the clip's own time.
- **Fades.** `fade_in` and `fade_out`, seconds of the timeline, on a storyline clip (its picture from and to black,
  its sound from and to silence), a sound apart (its level) and an overlay or title (its opacity, a video's sound),
  kept within its length. The compositor multiplies a layer's opacity (`Layer.covering`), the mix ramps the level.
- **The row.** Under the tools while a clip, a sound or an overlay is chosen (the Transform row in its place while
  that tool is on): Speed (a storyline clip's), Fade in, Fade out. The clip's title says its speed ("· 2×").
- **A cut of a faded clip** (the owner, 2026-12-18: "Cutting a faded clip should open a dialog bubble that points to
  the cut and asks the user if they want to fade left, fade right, both or none"). The cut is made at once, plain, and
  a bubble pointing at it (the playhead; `TimelineTracks.swift`'s `CutFadeBubble`) offers **Fade left** (the piece
  left of the cut fades out into it), **Fade right** (the piece right of it fades in from it), **Both** and **None**
  (a hard cut; a tap elsewhere is None). The clip's own fade in stays at the first piece's start and its fade out at
  the second piece's end whatever is chosen. The fade at the cut is as long as the clip's own: its fade out's length
  on the left of the cut and its fade in's on the right, the one it has for both where it has only one, and never
  longer than the room its piece's own fade leaves (`Project.split(at:fade:)`, `Project.CutFade`, `cutFades`). A clip
  whose sound is apart has its sound cut with it, at the same moment, each half's sound its own, faded at the cut by
  the same choice over the sound's own fades. A clip without a fade (and whose sound apart has none) is cut as it
  always was, with no bubble. The cut and its answer are one step of History ("Clip 2 cut in two, fade left", "…,
  fade right", "…, fade left and right") and one undo; the bubble's choices are `cut.fade.left`, `.right`, `.both`,
  `.none` (`CutFadeCrawl`). Before 2026-12-18 a cut kept each fade at its own end and offered nothing.
- **History**: "Clip 2 at 2×", "Fades". **Your server**: Export there waits for its capabilities' `video.speed` and
  `video.fades`.

## Titles (the owner, 2026-12-16)

"Ready-made styles first, then plain text too. Make the pre-made styles as objects that can be moved on the canvas."

- **The data.** An overlay of kind `title` (key `"title"`), its words and look in `"title": {text, style, size,
  colour, box, bold, align}` (Cut/Title.swift): `style` is `lower-third`, `centred`, `caption` or `plain`; `size` the
  text's height as a fraction of the frame's; `colour` `#rrggbb`; `box` a dark box behind (black at 55 %). Each style
  comes with its words, size and place (a lower third at the lower left, a caption low in the middle, a centred title
  and plain text in the middle). These looks are a start: colour and tone are the owner's call by eye.
- **The font.** Inter Display, Regular and Bold (OFL-1.1, the files your server draws with; the owner, 2026-12-17:
  one open font on every device, the licence rule's font exception), from the package's own resources.
- **The picture.** Drawn by Core Text in the frame's own pixels (Export's `TitleRenderer`, once for each look and
  frame size), at most nine tenths of the frame wide, and placed by its transform at its own size, not fitted to the
  frame (`Transform.matrix`'s `natural`), so the preview and the export agree. White is reference white in an HDR
  timeline, as a photo's is.
- **Adding and moving.** The + menu's Text ("Aa"; the owner, 2026-12-17: the four styles folded into one): plain
  text waits, is dragged onto a lane, and lies there chosen with the Transform tool on: an object on the picture,
  moved, scaled and turned like any overlay. Its style (Lower third, Centred title, Caption, Plain text) is chosen on
  it, with Edit clip.
- **Editing.** Edit clip, with a title chosen, opens its words and look (`TitleEditor.swift`): the text, the style
  (another keeps the words), size, colour, box, bold, alignment; each change shows a moment later.
- **History**: "Title changed". **Your server** draws titles once its capabilities say `video.titles`; until then
  Export on your server refuses a timeline with one.

## Shared with your server (2026-12-16)

Every timeline is on your server once paired with a server that keeps them and gives this iPhone its library
(`TimelineSync.swift`; docs/TIMELINES-ON-SERVER.md). A change here is sent two seconds after the last of a run, from
the version last seen, in this run's editing session; the server merges what changed elsewhere, or keeps it apart
with its conflict, which the page offers to settle per clash (`TimelineConflict.swift`). Since items have ids the
server merges item by item, so a clash is small and named by this iPhone's storyline: "The in point of clip 2",
"Clip 3's sound apart", "Sound 1's start", "Clip 2, removed on one side", "The order of the storyline" ("a clip"
where it is gone here), and as before the name, frame size, frame rate, the storyline or the sounds apart whole (a
timeline saved before ids). The other device's choice is put into the version kept: a field set on the item or sound
with that id, an item replaced, put back or removed, the storyline in the other's order
(`ServerTimelineState.Conflict.choose`). On opening the app, coming back, and opening Videos, timelines changed, made or deleted elsewhere come
here; while the app is open, as they happen, from the server's event stream. Export on your server sends a timeline
saved there by its id, and a clip whose take your server hasn't developed reads "Your server develops its take
first, then exports." (unless a clip of the phone's has an edit made here, which only the timeline sent whole
carries). A clip this iPhone can't play shows where it is ("On Léo's iPhone: take-01") and plays as black and silence; a
clip here the server hasn't got shows an arrow, and its take is sent by the network rules. The line under the
transport says where the timeline stands; tapped, what isn't on the server and how it gets there.

## The grade

The owner (2026-12-26): "When I grade a video, it pulls the frame under the play head from the video and opens the editor.
However, if the video has been graded prior, it still opens a new photo with an empty editor history. I think the grade
should be applied to a whole clip and rather than save the frame that's been edited, just save the settings that made
the grade and apply them to the clip and any later frame that's used for grading. These settings should follow the clip
between the phone and the server. A clip that's graded in the library is separate from a clip within a timeline. A clip
that has a grade in the timeline, or several grades if it's been cut and graded after, should save its grading in the
timeline itself."

**A grade is settings** (Cut's `Grade.swift`): a recipe of the photo editor, `ClipEdit.grade` for a clip in the library,
`Item.grade` and `Overlay.grade` for a piece of a timeline. Until then it was the edit of one still, named by the still's
content: Grade on another frame made another still with no edit, which then was the clip's grade, and the first was lost.

**Grade** (`GradeDesk.swift`) opens the frame under the playhead, ungraded, as a 10-bit HLG picture in the photo editor.
The picture is thrown away when the editor closes. The editor's history is the grade's own (`EditStore`, under `grade-` and
the piece's id, or a hash of the clip's key), so any frame goes on with it. What counts is the settings: where they were
changed elsewhere (on your server, by the timeline's Undo), they become the history's next version, or make current the
one it had (`PhotoEdit.goOn`). When the editor closes, or the app is opened again after it was closed with a film in the
editor, what it left is written to the clip or the piece.

**Whose it is.**

- A clip put on a timeline takes a copy of its library's grade, and the history with it; the two are apart from then on.
- A cut gives each half the grade and its history. A clip moved onto a lane or back keeps its own.
- A piece with no grade of its own is drawn with its clip's (one added on another device, or before 26 December), as the
  server draws it. Before a clip's grade changes in the library, such pieces are given the one they show, in every version
  of the timeline, with no step in its history (`VideoLibrary.keepTimelines`): grading a clip changes no timeline.
- An empty grade on a piece is the clip as it came. The timeline's Undo takes a grade back as it does a cut.

**With your server.** A timeline's grades go with the timeline, as `EditParams` (`ServerTimeline`). The library's go with the
clip where both have it: a take sent there, a video handed over (`ClipGrades`), the grade alone, met when its page is
opened, when Videos is, and a second after it is graded here. Each side keeps its own history; what comes from the other
is its next version. A clip opened from your server is graded the same way, and one graded there on a still has its still's
settings written as its grade, the still let go. A lane's own grade is drawn by a server that says `video.laneGrades`;
until one does, a timeline with a lane graded apart is exported on the phone.

Each frame of a graded clip goes through an exported photo's own steps, in its order (`Export/EditPasses.swift`, which
`Exporter` and `VideoGrade.swift`'s `FrameGrader` share), in the editor's working space (linear
Rec. 2020, 1 the reference white), developed for an HLG screen's headroom (1000 cd/m² over 203, ITU-R BT.2408), and
written back as HLG. A test on the Mac's GPU exports a grey HLG movie cut in two, the second clip graded a stop
brighter: the first comes out within 3 % of its source, the second twice as bright, and the file is tagged HLG
(`Tests/RenderTests/StorylineTests.swift`).

**What a grade draws** (2026-12-29). The owner, grading a clip: "The editor allows all the tools that a photo editor features,
including crop, rotation, depth, etc. Obviously, many of those do not work", and "In an ideal world, I would want all the visual
changes applicable to an image to also be available for video, and not just our own in-app raw video." Until then a film's frame had a
list of steps of its own, shorter than a photo's: the develop, and the map Highlights by region reads. What a tool set was kept with
the grade and drawn by nobody but the server. Now there is one list for both, and what a film has no part in is not offered while a
film's frame is graded (`Tool.onFilm`).

| Tool | On a film | How |
|---|---|---|
| Light, Curve, Tone rendering, White balance, Mixer, Grading, LUT, black and white with its stocks, grain, Channels | drawn | |
| Texture, Clarity, Dehaze | drawn | their maps made for each frame |
| Crop and straighten, turns, mirror, perspective | drawn | the photo's warp, after the develop. The clip is then a picture of the crop's shape, wherever it is used ("The crop", below) |
| Sharpening and noise | drawn | the noise measured on the clip's first frame seen, and held for the clip. Sharpening's radius is in the film's own pixels: on the viewer, smaller than the film, it is as much smaller, and left out under 0.3 of a pixel |
| Defringe | drawn | |
| Retouch (spots) | drawn | a spot stays at its place in the frame: right for dust, or where the camera and the subject hold still. The panel says so |
| Masks: brush, gradients, colour range | drawn | one drawn by hand stays at its place, which the panel says; a colour range is found in each frame |
| Colour film stocks | as on any developed photo: not | they start from a RAW's own colour |
| Masks of people, the sky, the subject; Depth (lens blur, haze by distance) | not offered | a mask or a depth map for every frame: found ahead of playing, on the phone or the server, and steady from one frame to the next |
| Lens correction | not offered | a film does not say its lens; our own takes do |

`FilmGradeTests` and `FilmToolsTests` hold each tool on a film's frame to the same on a photo, and to the place it was put at, and
a frame to itself whatever came before it: the textures are kept from frame to frame, never made anew for each (below).

What a tool draws is the same whatever the clip: a film from another camera goes through the same steps as our own takes.

**The crop** (the owner, 2026-12-29: yes to "a crop made in a clip's grade follows the clip everywhere, with the timeline's Transform
applied on top"). In the server's order (its docs/VIDEO.md, "Placing a picture"): the steadying, the clip's turn, the grade with its
crop, and what comes out is fitted into the timeline's frame, or fills it, as a clip of that shape would be; then the piece's
Transform. `Grade.size(of:grade:)` is the size of it, which the outline on the viewer and the clip's page go by. A frame is made
smaller before it is graded, to what is shown of it: of the crop, not of the whole (`FrameGrader.shrink`).

**What it costs** is in the diary, a line for each stretch of graded frames played (`Export/GradeCost.swift`): how many, the time each
took, their size and the steps. Not measured on the phone yet with the new steps.

*The crash on playing and exporting a graded clip (2026-12-15).* The owner: the app died at once playing the 14 s
take, graded, and on export; the ungraded 18 s take played. The phone kept no report (a kill by the system, signal
9). With `devicectl device process launch --console` and `-steady.log YES`, `GradeCompositor` prints each frame's
footprint: on export (frames 3840 wide) it grew 170 MB a frame, 92 MB to 3447 MB in thirty frames, then the kill at
the app's 3.4 GB; at playback speed the memory came back between frames. The grader made two rgba16Float textures
a frame (two 102 MB at 4216 × 3016), not returned before the next frame's. Now the compositor's frames go through
`FrameGrader.compose`, which keeps a layer's textures between frames while the size holds and drains
each frame's objects, and the frame is scaled to the output first (the viewer renders at half size).

## The timeline's settings

The owner (2026-12-15): "The timelines need to have a configuration menu so that I can create videos in the open gate
ratio, landscape and portrait 16:9, 1:1, or just a custom aspect ratio, and a specific colour space and encoding for
both video and audio." **Settings** in the timeline's menu (`App/Tonalite/TimelineSettingsView.swift`; Cut's
`Project.Shape` and `Encoding`), saved with the project as flat fields the web's reader ignores:

- **Frame**: the shape (Open gate, the camera's own frame, 4216 × 3016; Open gate, portrait, 3016 × 4216, for
  takes held upright (the owner, 2026-12-16); Landscape 16:9; Portrait 9:16; Square 1:1;
  Custom, a width and a height typed in, made even) and the long edge (the camera's 4216, 4K, 2560, HD, 1280); the
  frame rate (24 to 120); and how a clip of another shape meets the frame: fitted with black around (the web's way)
  or filling it, cropped about its middle (`fill`).
- **Picture**: the colour the storyline is composed in and the export is tagged with (`colour_space`: Rec. 2100 HLG,
  the camera's own and the default; Rec. 2100 PQ; Rec. 709 SDR), the codec (`video_codec`: HEVC 10-bit, H.264 8-bit,
  ProRes 422, 422 HQ, 4444) and, for HEVC and H.264, the bit rate (`video_mbps`; automatic is about a tenth of a bit
  a pixel a frame, 50 Mb/s for 4K at 60, as the iPhone records; half as much again for H.264). H.264 with an HDR
  colour is refused (`Project.Problem.eightBitHDR`): it is 8-bit.
- **Sound**: AAC or linear PCM 24-bit (`audio_codec`), the sample rate (44.1, 48, 96 kHz) and AAC's bit rate.

The grade renders for the colour's headroom: 1000 cd/m² over reference white at 203 for HLG and PQ (BT.2408), none
for Rec. 709. Core Image places the working space's 1 at reference white in all three (HLG's code 0.75, PQ's 0.58,
Rec. 709's 1; measured on the Mac, 2026-12-15), so the develop is the same and only the encoding differs. The
storyline's header reads the settings back: "0:14.00 · 3840×2160 · 60 fps · HLG · HEVC". A project rendered on your
server (`ServerJobs`) is still the server's HLG HEVC: it reads the frame and the rate, not the phone's encoding.

## Export

`Export/StorylineComposition.swift`: the clips cut by their in and out points one after another, each frame fitted
into the project's frame (letterboxed where the shapes differ, or cropped to fill it) at the project's rate, through
the grade, into a movie as the timeline's settings say, as the web's export conforms its clips (`segment_args`).
The export reads the composition sample by sample and writes it with an asset writer (`export(to:project:)`): the
picture through `AVAssetReaderVideoCompositionOutput` (10-bit 4:2:0 for HEVC and ProRes, 8-bit for H.264) into the
chosen codec with the colour's tags, the sound through `AVAssetReaderAudioMixOutput` (the levels mixed, resampled
to the project's rate) into AAC or PCM. An export session's preset would fix both codecs at once. Exports go to
Documents/Exports. The Mac's `StorylineTests` export a square frame from a 16:9 grey clip in Rec. 709 H.264, PQ HEVC
and HLG ProRes 422 with PCM at 96 kHz, filled and fitted, and check the file's size, tags, codec and grey.

**Where each piece is laid** (2026-12-18, found by the stress test, docs/TESTING.md). The composition's clock ticks
600 times a second. Every clip, picture, overlay and sound goes from the tick nearest its start on the timeline to
the tick nearest its end (`StorylineComposition.ticks`), so pieces that touch on the timeline touch in the
composition, and a storyline of any number of clips ends where the timeline says. Before, each in and out was cut
down to the tick before it and the storyline's clips laid end to end, so each clip's error was added to the next: the
stress test's two hundred clips ended an eighth of a second before the timeline did, with black after them (two
hundred clips cut anywhere, about a frame at most), a clip at ¼× came out up to four ticks short, an overlay or a
sound apart could be a frame off the cut it had been laid on, two pieces that touched could leave a tick with neither,
and a stretch after a clip at another speed began a billionth of a second after the one before it ended. A clip is
laid no further than its file has picture or sound (`lay`): a movie's sound may stop before its
picture, and the rest of the stretch is silent; where its picture stops before its sound (the clip is as long as the
longer), its last frame holds to the end, where it was black. A fade is in whole ticks, the fade out in what the fade in leaves of
the piece, and a track's ramps never cross: AVFoundation's mix refuses a ramp over another with an exception, and a
clip slowed to ¼× whose two fades filled it stopped the app each time its timeline was shown. A piece shorter than
half a tick (a frame at 120 a second at 16×) is not laid; before, it made the whole timeline fail to compose
(AVFoundation's -12780), so it neither played nor exported. An export that the reader or the writer refuses says which
and why ("this device cannot write HEVC (10-bit) at 128 × 72"), where it said "the storyline is empty".

**The grader's textures** (2026-12-18, the memory check). The grader keeps a pair of textures for each graded layer
of a frame, from frame to frame (`FrameGrader.textures`; made anew each frame they filled the memory, 2026-12-15). A
layer's pair is given back once thirty frames have been made without it: before, a stretch with many graded layers,
once played, was paid for until the app closed (eight layers' textures still held with one showing). Not at once, so
layers that come and go from frame to frame do not make theirs anew each time.

## Your server's videos

The owner (2026-12-16): "The video editor cannot yet pull videos from the server and edit on the proxies." Built
that day (`App/Tonalite/ServerVideos.swift`; the routes and the edit's translation, docs/SERVER-OFFLOAD.md, "In the
app: your server's videos"):

- **Videos → From your server**, when the paired server has videos and lets this iPhone into its library: its
  folders and its clips, the latest first, with a search field.
- **A clip opens on its preview**: the server makes a proxy when first asked, the phone waits, downloads it into its
  cache and opens it in the clip editor. The clip then sits among the phone's clips ("Your server · …"), under the
  key `Server/<key>.mp4`.
- **The same clip editor**: Grade, Sound, Steadying. The edit is the server's, saved back a moment after each
  change; the page's **Your server** section says where the save stands, and names what of the server's edit the
  phone keeps without a control for it (its in and out, its turn, parts of a grade the phone can't show).
- **The grade**: where the server keeps a still for the clip, Grade opens that still (a photo on the server) in the
  photo editor; otherwise the phone makes its own still from the preview, as for any clip, starting from the
  server's grade when there is one.
- **In a timeline**: a server clip is added like any clip. The timeline is the phone's, and it cuts and exports the
  preview (1080p or less), not the original. For the original, the cut belongs to the server's own timelines, which
  the phone doesn't use yet.
- **Remove from this iPhone** (the clip's menu) deletes the preview here, and takes the clip out of the phone's
  timelines; the clip and its edit stay on the server.

## Open questions for the owner

- **A server clip in a phone's timeline.** Today it is the preview that is exported. Either the phone's timelines
  go to the server (its `…/video/timelines` routes, so the export is made there from the originals), or a timeline
  with server clips is marked as a draft. To decide.

- **An SDR clip in the HLG storyline.** AVFoundation converts a clip that isn't HLG into the storyline's HLG before
  the grade sees it: an SDR clip's white stays where it was and its mid-grey comes out darker (about its level to the
  power 1.2, HLG's system gamma). The web places SDR white at 203 cd/m² by libplacebo. Which is right is a tone call,
  by eye. The phone's own footage is HLG and passes unconverted.
- **The grade's still.** One still a clip, the frame under the playhead when Grade was pressed. A grade that changes
  along a clip, or one grade for several clips, is to decide.

## Next

- The photo editor's tools that read the whole frame (Highlights by region, a developer's adjacency) run on each
  video frame as on a photo; their cost a frame on the iPhone is to measure.
- Trimming on the storyline by dragging, as the web's next steps have it.
- Steadying by the picture that also undoes turns (Vision's homographic registration), for clips without the phone's
  motion; rolling shutter by the motion (above); the cost of either on a long 4K clip on the phone.
- A clip's own trim and speed; the sound's fades between clips.
