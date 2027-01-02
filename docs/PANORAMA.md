# Panoramas and merges

The owner's request (2026-12-13): "Start working on merging images, for panoramas and shots like these. I would like
a guided panorama tool that can use any of the three lenses and show thumbnails where a shot has already been taken
and store the raw DNGs in the working folder for a high resolution and high bit depth image. Exposure has to get
locked, or transitions between images need to get smoothed."

And again (2026-12-22): "develop a end-to-end capture and panorama merge pipeline that uses all the tools available
on the iPhone (ARKit, motion sensors, background GPU usage, neural engine if necessary) to capture the best images
for a custom panorama merger that will take linear RAW images straight from the iphone's sensor, guide the user
through an AR assisted point cloud of the interior of a sphere where points are spaced depending on the lens focal
length, keep focus and exposure fixed during the capture (an optional pre-capture scan pass […] is allowed […]). The
motion data has to be packaged with the images so that a server can take the package and carry on the development
process if a user so chooses. […] make a panorama merge so cleanly that it looks like it was a single capture at
full resolution and bit depth. Integrate temporal noise-reduction, without reusing the proraw apple files since they
already include tone curves that are detrimental to the blending of the frames."

The second replaced how a panorama is taken and how its frames are brought together; what was there stays: the three
lenses, the frames taken shown where they were taken, photos taken before, the seams cut around what moved, the
memory held to a budget. What was found before building is "What the research says"; what was built, "The pipeline" and
the sections after it; what has been checked and what has not, "Checked, and not". It has run on the owner's iPhone 17
Pro since 2026-12-23; the screen and Auto of 2026-12-24 ("Taking one") have not been compiled yet.

## What the research says

### What the phone gives

- **The sensor's own frames.** Photo mode already reads them: the Bayer mosaic of each frame from a video data
  output ('btp2', docs/PHOTO-MODE.md), linear, with no tone curve, no noise reduction and no sharpening, 12 million
  sensels for each lens. A ProRAW is none of that: it is demosaicked, merged from several frames and denoised by
  the phone, and carries a tone map of its own for each file (docs/DESIGN.md, "A ProRAW, phone and server"), so two
  of them meet at a seam with different noise and different local contrast. The panorama uses the mosaic alone, and
  does its own merge of several frames on it ("Each direction's frames").
- **ARKit cannot see what the capture sees.** An `ARSession` owns the camera while it runs, and gives processed
  video frames (`ARFrame.capturedImage`), never the mosaic; it cannot run beside the app's own capture session on
  the same camera. So it can guide no frame the merge will use. What it could add is before the capture: how far
  things are (the LiDAR's depth) and how far the phone itself moves as it turns, for the parallax between frames.
  That survey is designed for (a survey sample's `near` and `far`, the plan's `pivot`, "The survey") and not built:
  the exposure and the focus, which the survey is for, have to come from the camera that takes the frames.
  ARKit's preview between directions, paused for each direction's frames and run again after (the owner's question,
  2026-12-23), is possible: an Apple engineer calls pausing, taking with the app's own session and resuming a valid
  approach ([forum thread 860558](https://developer.apple.com/forums/thread/860558)). The developer asking there
  measured about a second to hand the camera over and one to 2.3 s for ARKit to find its place again (an iPhone 13
  Pro Max), which in low light it sometimes never did; `.quality` photos are refused while ARKit runs. Not built:
  it would cost that wait at every direction, and what it would give, points that stay on the picture, comes from
  drawing them for the frame the picture shows ("Taking one").
- **Core Motion** gives the phone's attitude a hundred times a second, the gyroscope's bias taken out, on the same
  clock as the frames' times. It is what places the sphere's points over the picture and what says where each frame
  looked. It measures no position: the phone's own move is left to the merge.
- **The lens.** A frame from the video output comes with its intrinsic matrix (the focal length and the middle) and
  nothing on the lens's distortion; Apple gives a distortion table only with depth and with the photos it develops
  itself. The merge finds the distortion from the frames ("The lens").
- **In the background.** A merge is long work the person started: iOS 26's continued processing task
  (`BGContinuedProcessingTask`) lets it go on off the screen with the system showing its progress, and with the GPU
  on the phones that give it there (`BGTaskScheduler.supportedResources`). The develops already use it
  (Capture's Develop.swift); the merge now does too.
- **The neural engine: not needed.** Every step has a published method that can be tested against a made-up world
  whose truth is known, which is how the merge is held to what it claims. A learned denoiser would change the
  noise's look from frame to frame, the very thing held against ProRAW; a learned matcher would need weights under a
  licence the app can take (CLAUDE.md). Where one might earn its place later: matching where the frames share
  nothing with an edge in it (a sky, a plain wall).

### What published work says about frames meant to be merged

- **One exposure, one focus, one white for every frame**, and that exposure as bright as the brightest thing in the
  whole scene allows (Hasinoff et al. 2016, §3, expose so that nothing wanted clips, then merge frames of that one
  exposure for the shadows): frames then differ by nothing a gain and a lens's fall-off cannot explain.
- **Several frames of each direction, merged on the mosaic** (HDR+: Hasinoff et al. 2016; its tiles and pyramid as
  Monod, Delon and Veit analysed them, IPOL 2021; the merge's own robustness from Wronski et al. 2019, §5.2): the
  noise falls as the square root of the frames where nothing moved, the result is still a mosaic with the sensor's
  noise, lower, and is developed like any single frame.
- **A hand held still still turns**: Wronski et al. measured 0.89 pixels between a burst's frames a thirtieth of a
  second apart; Liba et al. 2019 (§2) set the exposure by the blur that turning gives, angle × focal length. So the
  exposure is no longer than a pixel of it, and the shutter waits until the phone turns slower than that.
- **Neighbours share a quarter to a half of a frame**: stitching tools' manuals ask for a fifth to a third; the
  owner found 30 % too little for the telephoto on a near subject (2026-12-19). The phone turns about a wrist, not
  about its lens, so near things move against far ones between frames by about f · 2 r · sin(θ / 2) · (1/near −
  1/far) pixels (r the lens's distance from the pivot, θ the turn; Hugin's manual, "Parallax").
- **Frames, lens and all fitted together** (Brown and Lowe 2007: bundle adjustment over every pair's matches, a
  robust loss; Szeliski 2006), the lens's radial distortion with them (Brown 1966; as Kopf et al. 2007 do for
  gigapixel panoramas), and what one point of view cannot explain taken up by a small warp of each frame (Zaragoza
  et al. 2013; Zhang and Liu 2014) before the seams go around the rest (Kwatra et al. 2003).
- **Resampled once, by a cubic**: every frame goes from its own pixels to the panorama's in one step, with
  Catmull-Rom's weights (Keys 1981); bilinear softens what the develop kept.

The papers are in NOTICE.

## The pipeline

| | Step | Where | With |
|---|---|---|---|
| 1 | **Survey** (if wanted): the phone swept over the scene, the camera exposing and focusing by itself; each look kept | `PanoramaModel.startSurvey`, `Still/PanoramaCapture.sample` | the sensor's frames, Core Motion |
| 2 | **Plan**: one exposure, one focus, the frames a direction, the part of the sphere, the overlap | `Still/PanoramaSurvey.plan` | |
| 3 | **Hold**: the first photo is the person's, of their subject, and its focus every frame's until Done; the exposure is the plan's (or, with no survey, the first photo's, split again for a hand); or, with **Vary**, each direction has its own | `StillCamera.holdFocus`, `hold`, `Still/PanoramaSurvey.split`, `Still/PanoramaExposures` | AVFoundation |
| 4 | **Guide**: the sphere's points, spaced by the lens, and the frames taken, drawn over the picture where they are in the world | `Still/PanoramaGuide`, `PanoramaPoints` | Core Motion |
| 5 | **Each direction**: a burst of the sensor's frames when the phone is on a point and steady enough | `Still/PanoramaAuto`, `StillCamera.burst`, `PanoramaModel.take` | AVFoundation, Core Motion |
| 6 | **Merged on the mosaic** while the phone moves on, written with where the motion says each frame looked | `Still/BurstMerge`, `Still/PanoramaCapture.write` | the processor |
| 7 | **The package**: the DNGs, `motion.csv`, `panorama.json` | `Still/Panorama` | |
| 8 | **The merge**, on the phone or on the person's server from the same package: developed, placed, matched, adjusted with the lens, exposures matched, seams cut, one linear DNG | `Stitch/Merge.panorama`; tonality-editor's `crates/merge` | the GPU for the develop, in a continued processing task |

The package is everything either side needs: a server that receives it can merge it again from the sensor's frames
(with **Keep frames**, the bursts too), with more memory and time than the phone has.

## Taking one

`App/Tonalite/PhotoPanorama.swift`, in photo mode (docs/PHOTO-MODE.md). Panorama lit, the camera's picture goes from
wall to wall, the controls above and below it, a word or two each (the owner, 2026-12-24: "a wall to wall camera
view", and of the screen before it, "a lot of text below the image"). All of the frame shows: it is 3:4, as wide as the
screen, on black. (For a few hours it filled the screen's height with its sides cut off; the owner, the same day: "the
preview should be shown entirely".) The frames taken float past its top and bottom, over the black.

- **The first photo is the person's**, of their subject, by the shutter, never Auto (the owner, 2026-12-24: "so that
  it's the correct item in focus"). A tap on the picture before it focuses there. Once the lens has stopped moving
  (`StillCamera.holdFocus`, a second at most) its focus is held for every other frame, and the points begin where it
  looked: after a survey, over the part the survey saw, grown to hold the subject where that is beside it
  (`PanoramaGuide.Extent.including`). Once it is taken a tap on the picture does nothing: it would move the focus.
- **The lens**: Ultra wide, Main or Telephoto, opened alone (`StillCamera.Options.lens`), its 'btp2' frames full
  size; the main lens's chip tapped again stays the main lens, another's tapped again goes back to it. Fixed once a
  survey has planned or the first frame is taken. The three are in the top row, between close and Panorama, by their
  factors as Apple's camera writes them (0.5×, 1×, 4× on an iPhone 17 Pro), the lit one with its whole name under
  its factor (docs/PHOTO-MODE.md, "The screen"); they had a row of their own under the exposure row until
  2026-12-23, and its room went to the picture.
- **Survey**, over the shutter (if wanted, before the first photo): sweep the phone over everything the panorama
  should hold, then **End survey** (or the shutter). "The survey" below. What was planned is a line under Options.
- **Options**, beside Panorama, opens the next four and the exposure by hand (Shutter, ISO) under the top row and
  closes them again (two taps deep, as the exposure row's values are: Final Cut Camera's menus). Each of the four is
  a chip, lit when on. They stood in the top row at first, and the fourth ran off the screen's edge on an iPhone 17
  Pro.
- **Hold** (on by default): with no survey, the first frame holds the exposure, white and focus
  (`StillCamera.hold`) until Done. An exposure by hand (Shutter, ISO) holds as it is, after a survey too: the
  survey then holds the white alone, and the first photo the focus. Off, each frame is exposed on its own and the merge brings them
  together.

  **The exposure held with no survey is the camera's own, split again** (`PanoramaSurvey.split`, 2026-12-24). The
  camera by itself lengthens a frame before it raises the ISO: in a room it holds 1/15 s, and a hand held still
  blurs that by four pixels. On the owner's capture of 2026-12-23 taken so (21 directions, 1/15 s at ISO 640), read
  from its motion over each frame's exposure: 4.3 pixels of blur for the middle frame, 7.9 for nine in ten, 15 for
  the worst; on the one taken after a survey at 1/55 s, 1.3, 2.8 and 4.2. So the same light (seconds × ISO) is
  split as the survey's plan splits it: a frame no longer than a pixel of blur from a hand held still (0.02 rad/s ×
  the focal length in pixels: 1/56 s for the main lens), the ISO raised for it; where the ISO ends, the frame as
  long as the light then asks, up to four pixels of blur and never longer than the camera's own (a long lens in the
  dark is then darker than the camera's own, and the panorama's notes say by how much). 1/15 s at ISO 640 is held
  as 1/56 s at ISO 2383. What a shorter frame holds less of is made up by more frames a direction: as many more as
  the frame is shorter, up to 8 for the 4 (`Bracketing.burstFrames`). Several short frames merged hold the light of
  one long one, each sharp, and the camera can give them faster at a shorter exposure: a direction need take no
  longer.
  Eight frames of 1/56 s hold half the light of four of 1/15 s, so the merged frame's noise is 1.4 times what it
  was, for a quarter of the blur. Not where the exposure was set by hand, and nothing changes in daylight, where
  the camera's own frame is short already. What was done is a line of `panorama.json`'s `notes`; `held` says the
  exposure the frames have, `from` `first` as before. The camera is asked for the exposure and the frames wait
  until it has it (`StillCamera.settle`). The rule is tested on Linux
  (`withNoSurveyTheCamerasOwnExposureIsSplitAgainForAHand`), and the owner's captures of 2026-12-24 were taken with it.
- **Vary** (off by default; with Hold, and no exposure set by hand): the focus and the white are held as above, and
  each direction is exposed for what it sees ("Each direction exposed on its own", below). Chosen before the first
  photo, for the whole panorama.
- **Auto** (on by default): after the first photo, a direction is taken when the camera has looked at a point, within
  5 % of a frame's width, and turned slowly enough, for 0.15 s (`Still/PanoramaAuto`). Slowly enough is at first a
  pixel of blur over the exposure the camera's frames have, and twice as fast for every quarter of a second the camera
  stays on the point, to 0.06 rad/s at most: short frames go at once, long ones wait for the hand's stillest moment,
  but not for ever.
  Until 2026-12-24 the limit stayed at a pixel after a survey (no less than 0.02 rad/s), for a third of a second, and
  the owner found that "it is not obvious why the tool did not capture the shots automatically when the point was under
  the circle". Read from the motion of five captures taken by hand (110 directions; each played again from when the
  direction before it was done until the hand took it):

  | Capture | Points | The limit at a pixel, 0.3 s | The rule now | Its blur, middle (nine in ten) | By hand |
  |---|---|---|---|---|---|
  | main, 1/15 s | 20 | 0 | 18 | 5.3 px (9.0) | 9.5 px (14.1) |
  | main, 1/55 s | 14 | 0 | 11 | 1.8 (2.7) | 2.0 (4.1) |
  | main, 1/55 s | 11 | 0 | 11 | 1.5 (2.5) | 2.3 (2.8) |
  | telephoto, 1/241 s | 24 | 0 | 22 | 1.2 (2.1) | 1.5 (2.6) |
  | telephoto, 1/241 s | 36 | 0 | 35 | 1.3 (2.1) | 1.7 (2.7) |

  It goes half a second to a second after the camera comes on the point, before the hand did each time. With no survey
  the limit was 0.06 rad/s before, and Auto did go then.
- **Why it waits** is said under the ring while the camera is on a point: **Hold still** (turning too fast for half a
  second), **Saving, a moment** (as many directions as may wait are still being merged), **Take it** (Auto is off).
- **Keep frames** (off by default): the sensor's frames of each direction are written beside the merge of them
  (`001-main-b01.dng`, …), for a server to merge again. Four times the room or more.
- **The picture** has the sphere's points where they are in the world (`PanoramaPoints`): a ring for each still to
  take, a small dot for each taken, the next one filled and kept at the picture's edge when it is outside it, to say
  which way to turn. The ring in its middle, there from the first photo on, is lit when the point is in it and dashed
  while the phone turns too fast: bring the dot into the ring and hold. During a survey, the places looked at.
- **A point left out** (the owner, 2026-12-24: "If a point in the panorama has not had a photo taken and its surrounded
  by points that have had their photo taken, it should show up in yellow in the hud and guide the user back to it"):
  yellow, over the picture and in the overview, and the next point before any other, so the dot at the picture's edge
  leads back to it (`PanoramaGuide.holes`). Left out is a point with the ones on either side of it round its ring
  taken, or the ones above and below it; two side by side in a ring, both; a pole once the ring beside it is taken all
  the way round. A row's end and a corner are not, since the panorama may stop there, nor is a point a frame looked at
  within half the way to the next one. Auto still takes any other point the camera is held on. Played over ten captures
  of 2026-12-18 to 24, frame by frame: two ended with a point left out, one of them since its third frame; in the
  others there was none at the end. Not run on a phone yet.
- **The frames taken float under their points**, where they were taken, at 30 % of their strength (the owner,
  2026-12-24, in place of the map under the picture, which showed each direction's merge): one of the burst's frames
  as the sensor gave it, no merge, no noise taken out (`PanoramaCapture.glance`), with its edge drawn. There about a
  tenth of a second after the shutter. Each is a flat picture seen from where the camera looks now
  (`PanoramaGuide.floating`: the homography of a turn), as a layer's transform, which the graphics processor applies;
  a wide lens's frame in tiles, so that the part of it beside the camera can be left out. The strength is of all of
  them together: where they lie over one another the camera's picture shows through as much. They are shown brighter
  than their exposure, the scene in all of them as much as brings the first one's mean to a middle grey (64 times at
  most): a frame held for its highlights, or taken in the dark, is nearly black as it is. One given more light than
  another is shown as bright as it (`PanoramaCapture.Glance.level`).
- **The overview** (the owner, 2026-12-24: "I find it difficult to know where I've been already. Can we try to overlay
  a small dark squircle just above the camera button with the scaled-down set of images? Without merging them"): over
  the shutter once a frame is taken, every frame's small picture whole, where it was taken (`Still/PanoramaOverview`,
  drawn by `PanoramaMap`), at most 240 points wide and 72 high, the count under it. Laid out as a map is, the way
  round across and the height up, scaled to fit as the set grows, a frame off the horizon drawn wider so that its row
  has no gaps, and cut where nothing was taken: a panorama taken from its left end to its right reads from left to
  right, whatever it began at. The pictures are those that float in the camera's, unmerged, and are drawn again only
  when there is one more. An outline says what the camera sees now, held at the side when it looks past the frames:
  it alone follows the phone, at most 30 times a second. That part was not asked for. It stands over the last 55
  points or so of the camera's picture on an iPhone 17 Pro.
- **How they are drawn.** The points are one drawing (a `Canvas`), made again at each refresh of the screen while
  the motion is read, and the frames' transforms are set with it, for the same moment: where the camera looked in the
  frame the picture shows (`PanoramaModel.shown`): the motion kept, at the middle of the exposure of the newest frame the
  camera handed over (`StillCamera.newest`, `MotionTrack.shownMoment`; the motion and the frames are on one clock),
  or 70 ms before now when no frame came in the last quarter of a second. The preview is taken to show a frame
  about when the camera hands it over: that is not measured, and `-photo.panorama.pointsLater <seconds>` given at
  launch moves the moment, to settle by eye whether the points lead or trail the picture. Nothing else on the
  screen follows the motion: every third sample the model says which point is next and whether Auto has a
  direction due, and the screen is laid out again only when one of those changes.
  Until 2026-12-23 the points were views, laid out with the whole camera screen and the map at every third motion
  sample (33 times a second, in step with neither the screen nor the picture's 30 frames), from the motion's newest
  reading, which is ahead of the picture by the camera's delay: they ran ahead of the picture as the phone turned
  and fell back as it stopped, and the owner found the guide much less smooth than the map alone had been.
  Just after a direction they still trailed the picture for some seconds (the owner, 2026-12-24: "just after taking a
  picture, the preview at the bottom merges the shots and its causing a processing spike"). The direction's merge runs
  on every core, and ran at the priority of the queues the motion and the camera's frames come on: those waited their
  turn, and the points were drawn for an older frame than the picture's. The merges now run behind them
  (`.utility`); pressing Done, which waits for them, brings them forward again. Not measured on a phone.
- **Done** ends the panorama: the exposure is the camera's own again, the last directions finish being written,
  and the panorama is the last shot; **Merge the panorama** over the shutter merges it, and the thumbnail then opens
  the merge in the editor.

The points (`Still/PanoramaGuide.swift`) are on the inside of a sphere around the phone: rings around the world's
vertical, the first at the first frame's height (or the middle of what was surveyed), the next a frame's height less
the overlap above and below, ring after ring while they stay off the poles, and one frame straight at a pole the
last ring leaves open. Around a ring, a frame's width less the overlap **at the frame's edge nearest the horizon**,
where a frame spans the least yaw: spaced by their middles (until 2026-12-22), the rings off the horizon left gaps
there, 7 % of the sphere in no frame for the main lens. The lens's focal length sets the frame's width and height,
and so how many points there are: 3 times more for the telephoto than for the main lens, and more. After a survey
only the points in what was looked at. The next point is the nearest to where the camera looks of those not taken
(no frame within a fifth of a frame's width of it) and beside a frame taken (within a frame and a half).

The overlap, the share of a frame its neighbours see too, is the lens's (`PanoramaModel.overlap`, 2026-12-19): 50 %
for the telephoto, 35 % for the main lens, 30 % for the ultra wide; a survey that measured near and far things 8
pixels of parallax apart or more asks for a tenth more (at most half). **With no survey the first photo's focus says how far the
subject is** (`PanoramaSurvey.focused`; the owner, 2027-01-02: "since there is a feature close to the camera, there should be more frames
required to properly scan it. The focus distance could be used as a marker"): over 8 pixels of parallax between frames, the phone
turning 8 cm from its lens, a tenth more; over 40, two tenths (55 % at most), and "Close: turn the phone, don’t move it" under the ring.
The owner's two panoramas of that day, focused at about 1.2 m, had their matches 43 and 58 px apart after the turns were found.
What is that far apart no turn can bring together: more frames give the seams more room to go round it, and no more than that.

Each direction is a burst: as many of the sensor's frames in a row as the survey asked for (1 to 8), or with no
survey 4, more where its exposure was split ("Hold" above; `StillCamera.burst`). The shutter is free again as soon as they have come; they are merged and written
behind it (`PanoramaCapture.write`), one direction after the other, and the shutter waits when two are still to be
merged, or four while the app may still take a gigabyte and a half (each holds its frames in memory: 26 MB a frame).
No other merge works meanwhile (`MergeGate`, from the first photo to the last one's write; 2027-01-02): beside the merge of the photos
before, a direction took 12 to 23 s where it takes 2.2 by itself, and the phone was held still for it.

The simulator has no camera and no motion: its stand-in phone turns a step to the left after each frame, and each
frame is a made-up world all around (`Still/TestWorld.swift`), so that dev/crawl takes three frames, merges them and
opens the merge in the editor.

## The survey

`Still/PanoramaSurvey.swift`. While the phone is swept, a frame is looked at several times a second
(`PanoramaCapture.sample`): where the camera looked (the motion at the middle of its exposure), how it was exposed,
where its lens focused, and from its sensels above black: the level a thousandth of them are over (its highlights),
the share at the sensor's white, and the level a twentieth are under (its shadows). From all of them
(`PanoramaSurvey.plan`):

- **The exposure**: the brightest thing any look saw, per unit of exposure, is put a third of a stop under the
  sensor's white; a look that clipped is taken a stop brighter than it read, and the notes say so. At the lowest
  ISO while the exposure is no longer than a pixel of blur from a hand held still (0.02 rad/s × the focal length in
  pixels) and than the camera's frames allow; then the ISO rises.
  **Where the light is short** even at the highest ISO, the frame lengthens: as far as the camera's own exposure
  of the scene (`metered`: its looks' exposures during the sweep, their middle one), and no further than four
  pixels of that hand's blur (`loosest`). The plan says which: "little light: frames of 3.8 pixels of blur…", and,
  where it still ends darker than the camera's own, by how many stops. Where it is darker than the camera's own on
  purpose (a window in a room), it says that too ("… stops under the camera's own exposure, to keep the brightest
  parts"): the screen goes that much darker when the survey ends.
  Until 2026-12-23 it stopped at one pixel of blur whatever the light. The owner's dark room that night (the
  brightest thing in fifteen frames under 5 % of the sensor's white): held at 1/55 s and ISO 5184, "7.1 stops
  darker than wanted" in the plan's own words, about two stops darker than the camera had shown it during the
  sweep ("the survey is a bit too dark"), and so dark that the merge found 112 matches in fifteen frames and left
  them where the motion had put them. Frames that are merged, and the matches that place them, need the light more
  than the last pixels of sharpness. Four pixels is a choice made without a picture to judge it by: to be looked
  at on that capture's frames and on the next taken.
- **The frames a direction**: enough for the shadows' signal to be 10 times their noise once merged (the sensor's
  noise a · x + b, taken as a phone's main sensor's, binned: about 6 000 electrons at white, 2 of read-out, until a
  burst of the phone's own has been measured), 1 to 8.
- **The focus**: half way, in what the lens moves by, between where it focused nearest and farthest (the 5th and
  95th of a hundred looks). A lens moves by the difference of the reciprocals of the distances, so half way holds
  the nearest and the farthest equally. More than a quarter of its travel apart: "one focus cannot hold both sharp".
  Since 2026-12-24 it is only written down (`survey.lensPosition`): the autofocus goes on after the survey, and what
  the first photo is focused on is held ("Taking one").
- **The part of the sphere**: the smallest arc of yaw that holds every look, and their pitches, a frame around each.
- **Parallax**, when the looks say how far things are (`near`, `far`: nothing fills them yet; an ARKit survey
  would): the formula above with the phone turning 8 cm from its lens; over 8 pixels, more overlap and the advice
  to turn the phone about its camera.

The plan is kept in `panorama.json` (`survey`), and what the camera then held (`held`).

## Each direction exposed on its own

The owner, 2026-12-24: the iPhone's own panorama camera "exposes the photos for a different amount of time depending on
the darkness of the scene, but it matches the overall brightness very well". Asked, the owner chose to have it behind a
switch, one exposure staying the default until the same scene taken both ways has been compared. **Vary** is that
switch (`Still/PanoramaExposures.swift`, `StillCamera.meter`, `metered` and `burst(_:seconds:iso:)`).

- **Between directions the camera meters** by itself, by the whole of what it sees; its white and its focus stay the
  first photo's. A survey's exposure is then not used (its part of the sphere, overlap and points are).
- **At the shutter** the light it settled on (seconds × ISO, with what it says it is short of) is the direction's, but
  no more than **two stops** (`apart`) from what each neighbour was given: the directions already taken that look
  within a frame of it. What two frames share has to be there in both, under white in the one and over the noise in the
  other, for the merge to match them and to pass from one to the other without a step. Where the neighbours are too far
  apart for both to be kept to, half way between the two limits. Two stops is a choice made without a picture to
  judge it by.
- **The light is split** as the first photo's is with one exposure ("Taking one", Hold): a pixel of a hand's blur, the
  ISO for the rest, longer only where the ISO ends, and 4 to 8 frames.
- **A frame is taken only once its own metadata shows the exposure asked for**, as a bracket's.
- **In the package**, `exposureHeld` is false, `held` has the focus and the white alone, each frame its
  `exposureSeconds` and `iso`, and `notes` a line that says how it was taken.

What it can give: highlights kept in the bright directions and more light in the dark ones. What it can't: where
the frames are already as long as a hand allows, more light is a higher ISO, which takes little noise out.

**The merge** (method 5) brings them to the first photo's exposure ("The merge", steps 1 and 4; "Seams", step 3):

- A frame begins from what its record says its sensor recorded (`Frame.exposure`: seconds × ISO over the gain its DNG
  states, against the first frame's), and what the fits find is added to it. A frame that shares nothing with another still has its own.
- Where a frame given more light than the first lost it in all three colours, what is left is a white, and brought down
  it would be a grey: it is made the first's white instead (`Picture.whiten`).
- Where one of two frames was given more light and lost it there, and the other has it, the seam takes the other
  (`Seams.lost`).

The tests (`StitchTests/ExposedTests`, `StillTests/PanoramaExposuresTests`): four directions given 1, 4, 2 and 0.5
times the light merge as the same four of one exposure do, within 0.001 of a value at the middle place and 0.007 at 95
in a hundred; of 14 402 of the seams' cells lost in one frame and whole in another, one is taken from the frame that
lost it. Captures of one exposure, their sensels multiplied and clipped as if each direction had had its own, merged on
the server with this method, look as they did with one.

**Not verified**: none of it has run on a phone, and no capture exists whose directions truly had different exposures.
**The raw's values follow seconds × ISO over the gain the DNG states** (`BaselineExposure`), not seconds × ISO alone, as
was assumed until later on 2026-12-24: an iPhone gives a frame's sensor a part of its ISO and leaves the rest to that
number, another part from one exposure to the next. Seen on the owner's first two brackets, the only real frames given
each its own exposure: by seconds × ISO alone 0.6 to 1.5 stops from what was recorded, with the gain counted 0.07 to
0.16. The two brackets merged as panoramas of three frames looking one way: the fits found the same steps between the
frames either way, and the picture came out half a stop from its first frame's brightness without the gain, 0.07 and
0.09 with it. The overview's frames are shown by the same light (`ShotWriter.Frame.recorded`). What a direction is
given is still counted in seconds × ISO, which is what the camera is asked for. The fits take up what is left, as they
do the light's own changes. To be looked at on the first panorama taken so: the gains the merge finds against the exposures (`merge.json`),
Auto's pace with the camera metering between directions, and the same scene both ways, by the owner.

## Each direction's frames

`Still/BurstMerge.swift`: the temporal noise reduction, on the sensor's own values before any demosaic, white
balance or curve. Written from the papers.

1. **The reference**: the sharpest frame of the burst, the one the hand shook least in.
2. **Alignment** (HDR+, as Monod et al. give its sizes): on a grey picture of half the mosaic's size (each 2 × 2
   block's mean), four levels (factors 2, 4, 4), tiles of 16, 16, 16 and 8, each tile's move searched ±4 by squared
   differences and ±1 by absolute differences on the finest, from the best of three coarser tiles' moves. A tile
   moves by whole 2 × 2 blocks only, so every sensel stays on its own colour and nothing is resampled. A move is
   taken only when it is better than noise alone would make it: taken freely, each tile of a plain wall went where
   its noise was most like the reference's, and eight frames held a quarter less than eight frames' light.
3. **The noise**: a sensel's variance is a · x + b at level x. The phone's frames state none, so it is measured from
   the burst itself: the lower quartile of the differences between the reference and each aligned frame, by
   brightness (what moved is in the upper part).
4. **The merge** (Wronski et al., §5.2, in place of HDR+'s Wiener filter): each frame counts at each place by how
   its local difference from the reference compares with what the noise alone would give, 1 where they agree, 0
   where they do not, the least of the 5 × 5 around. Where nothing moved a frame counts fully; where something did,
   not at all, and the reference alone is kept there: no ghost, and no blur from a frame that fell between sensels.
5. **Written** as one mosaic DNG whose levels are 16 times the sensor's (the bits under the sensor's own are what
   the merge adds; a long exposure is written the same way), with how many frames went in, which was the reference,
   and the frames' worth of light held on average (`merged` in `panorama.json`).

The tests (`StillTests/BurstMergeTests`): eight frames of a still scene hold more than 7.6 frames' light, their
variance an eighth of one frame's within 12 %; frames moved by whole blocks are brought back exactly; a frame that
fell between blocks leaves the reference as sharp as it was (within 15 %); a thing that moved leaves no ghost over
90 levels of 4095.

## The motion

`Capture/Motion.swift` (`MotionLog`) and `Still/MotionTrack.swift`. Core Motion's device motion in the reference
frame `xArbitraryZVertical`: z against gravity, x and y level wherever they were when it started, no compass (a
compass indoors jumps; the gyroscope's own drift is slow, and the merge takes it out). While the panorama is open
the samples go to the screen (where the camera looks, how fast it turns) and into the last half minute kept in
memory; from the first frame, with the second before it, to `motion.csv` in the panorama's folder: comment lines,
then `t,qw,qx,qy,qz,roll,pitch,yaw,rot_x,rot_y,rot_z,grav_x,grav_y,grav_z,acc_x,acc_y,acc_z` (t in seconds on the
frames' clock; the attitude's quaternion; the rotation rate in radians a second about the phone's axes; gravity and
the user's acceleration in g).

A frame's rotation is the motion's at the middle of its exposure, between the two samples around it
(`MotionTrack.rotation(at:)`; nil more than a tenth of a second from any sample). Each frame of a burst has its own
(`burst[].rotation`), with how fast the phone turned over its exposure (`angularSpeed`) and the blur that makes in
pixels (`blurPixels`, on the direction). The server reads the same file and need not trust the phone's arithmetic.

## The package

`Shots/pano-<yyyyMMdd-HHmmss>/`, beside the shots ("The folder" until 2026-12-22):

- `001-main.dng`, `002-main.dng`, …: each direction a mosaic DNG as photo mode writes them (docs/PHOTO-MODE.md, "The
  DNG"), the lens in its name; merged from its burst, its levels then 16 times the sensor's.
- `001-main-b01.dng`, …: the sensor's frames of a direction, with Keep frames.
- `motion.csv`: "The motion".
- `panorama.json` (`Still/Panorama.swift`, version 2), rewritten after each direction. `contract/phone/panorama.json`
  is one with every field, made by `StillTests` (`thePanoramasPackageIsTheOneInTheContract`):
  - `version`, `taken`, `lens`, `device`, `exposureHeld`, `notes`;
  - `held`: what the camera held (`exposureSeconds`, `iso`, `lensPosition` 0 nearest to 1 farthest,
    `whiteBalanceGains`) and `from` what (`survey`, `first`);
  - `survey`: the plan (`exposureSeconds`, `iso`, `lensPosition`, `burst`, `overlap`, `extent` in radians,
    `sceneStops`, `metered` (the camera's own exposure of the scene, seconds × ISO; from 2026-12-23), `blurPixels`,
    `parallaxPixels`, `notes`);
  - `guide`: what the points were spaced by (`across`, `up` in degrees, `overlap`, the part of the sphere) and the
    points' yaw and pitch (`targets`);
  - `motion`: the file, its clock (`host`: the frames'), its reference frame, the samples and their rate;
  - `frames`: for each direction its `file`, `width`, `height`, `time`, `exposureSeconds`, `iso`, `focalLength35`,
    `intrinsics` (row-major 3 × 3), `fieldOfView`, `lensPosition`, `rotation` ("Directions"; nine numbers,
    row-major), `yaw` and `pitch` in degrees for reading, `angularSpeed`, `blurPixels`, the guide's point it was
    taken for (`target`), `merged` (`frames`, `reference`, `effective`, `noise` a and b in the sensor's levels) and
    `burst` (each frame's `file` when kept, `time`, `exposureSeconds`, `iso`, `rotation`, `angularSpeed`).
  A version 1 file reads as before: everything added is optional.
- `merged_<the folder's name>.dng`, once merged (`Shot.mergedName`; `merged.dng` until 2026-12-18).
- `merge.json`, once merged (`Merge.Decided`): what the merge decided, which goes with the package
  (`Panorama.files(in:)`, `finished(in:)`, `frames(in:)`): "The same merge on the server", "Sent to your server".

## Directions

`Still/Rotation.swift`. The world: z up, against gravity; x and y level, Core Motion's `xArbitraryZVertical` (its x
is wherever the motion started: a panorama's frames share it, and the merge needs no more; until 2026-12-22 the
panorama read `xArbitraryCorrectedZVertical`, the compass with it). A camera: x along the sensor's rows, y down its
columns, z out of the lens, the frame as the sensor reads it. A frame's rotation takes a world direction to the
camera's, v_c = R v_w; the direction falls on pixel K R v_w, K the frame's intrinsics.

From the phone's motion: CoreMotion's attitude matrix, read whichever way round takes the world's down to where the
phone measures gravity (`PanoramaGuide.worldToPhone`; the documentation does not say, and a check costs nothing),
then the back camera's axes against the phone's (`Rotation.phoneToBackCamera`: the camera's x is the phone's −y, its
y the phone's −x, its z the phone's −z; held upright, a frame turns a quarter clockwise, TIFF orientation 6, which
the shots' DNGs confirm).

## The merge

`Packages/TonaliteKit/Sources/Stitch`, plain Swift, tested on Linux (`Tests/StitchTests`): `Merge.panorama(folder)`
and `Merge.shot(folder)`.

1. **Develop** (`Picture.swift`): each DNG through the editor's own ingest (`RawDecode/Ingest.swift`, the server's:
   highlights rebuilt, RCD demosaic; in the app the same kernels on the GPU, `RawIngest/MosaicIngest.swift`, and
   the processor's when the GPU refuses, as it may off the screen), through its own matrix to XYZ and linear
   Rec. 2020 (D65). A frame is kept as its own exposure made it, 1 the sensor's white, where the record says every
   frame's seconds and ISO (method 5; its gain begins from them, step 4); else it is scaled by its `BaselineExposure`
   against the first frame's, as all were until 2026-12-24. That is what the camera would brighten the frame by for a
   normal picture; the light a frame recorded is its seconds × ISO over that. Bilinear until 2026-12-22, soft
   beside the editor's; kept for a mosaic the ingest refuses. The editor's demosaic stays (the owner's choice,
   2026-12-23, asked whether to keep it: "Keep it"). Every frame's sensels count as clipped from the same
   level (98.5 % of white): a level measured on each frame would have the ingest rebuild the brightest things of a
   frame that clipped nothing, and not its neighbour's. Kept as 16-bit codes of the square root (up to 8, four stops
   over white): finer than the sensor near black, half a float's memory. And its luminance at full size (or halved
   until 1 600 pixels on the long side; at full size smoothed by [1, 2, 1] / 4 each way, which halved a lean the
   demosaic's own pattern gave the alignment), then halves down to 64 pixels. A direction whose burst was kept and
   not merged is merged here first.
2. **Alignment** (`Align.swift`): the phone's motion (or a three-camera shot's calibration) says roughly where each
   frame looked; each frame is turned until its luminance matches the frames already placed where they overlap, by
   their normalised correlation in tiles of 8 × 8 samples (a frame's brightness and the fall-off of its corners
   barely change across a tile). From the frame the others overlap most, outwards. A grid over ±5° on small pictures,
   then a climb on larger ones: the 27 points of a cube around the best so far fitted with a quadratic, whose top is
   tried with all three axes together (a turn about the line of sight and a tilt trade off where the overlap is to
   one side; one axis at a time stalls there), the cube halved when its middle is best. A frame whose best match
   correlates under 0.5 (a plain wall, the dark) stays where the motion or the calibration said. Both frames are compared at
   pixels of the same size: a sharp level against a blurred one leans (0.2° on the tests). A panorama taken here is
   searched over ±0.5° and no more (`Merge.panoramaRange`): the phone's motion is right between neighbours to a small
   part of that, and a wider search has more places to be wrong in than right ("On real captures", below). What the
   motion leaves, the matches find: they look much farther on their own.
3. **Matches**, **the lens** and **adjusting them together** (`Match.swift`, `Lens.swift`, `Adjust.swift`): below.
4. **Exposure and colour** (`Photometric.swift`, `Colours.swift`): each frame a gain, each lens its corners' fall-off
   (log: a r² + b r⁴, r from the middle to the half diagonal), fitted together by least squares on the logs of the
   luminance two frames see at the same places. The places are read on small pictures of the frames (`Colours`:
   halved until 200 pixels on the long side, 32 × 32 pixels to one for the phone's frames, which two frames a few
   pixels apart still share and whose noise is a thirtieth of a pixel's), about 2 500 a pair. Each place is believed
   by its light (`Sight.weight`): l² / (l² + 0.0008²), l² the product of what the two frames have there, white 1. No
   place is left out for being dark, and never for being dark in one of the two: a limit each must pass keeps, of the
   places near it, those that chance made bright in both. Until 2026-12-24 (method 3) a place counted from a
   hundredth of white and not below ("In a dark scene", below). The least squares are twelve times over, each place
   weighed too by how near the fit before it is (Cauchy's weight, the middle error's size as its scale, held between
   0.04 and 0.15): a thing that moved, or an edge misplaced, pulls it little. A shot's main camera keeps a gain of 1.
   A panorama's frames, and photos taken before, are **levelled on the middle one of their gains** (the median; of
   the frames that share a place with another): no frame is the right one more than its neighbours. Until
   2026-12-24 the frame the others are placed from kept 1, and the picture was as bright as that frame alone. Frames
   that say how they were exposed begin from that (`Frame.exposure`, method 5): the fit is of what is left, and so is
   the levelling, and the picture is as bright as the first photo's exposure made it.

   Then **each frame a colour**: one more gain for each of red, green and blue (`Photometric.coloured`), fitted on
   what the gains and the fall-off leave at the same places, each colour believed by its own light, in the same way.
   The middle one of each colour keeps none. The exposure is held through a panorama, and so is
   the white balance; the light is not. A screen that lights a room, the sun going behind a cloud: the frames taken
   then are darker or brighter, and of another colour, for the same things. A gain brings their brightness back and
   leaves them a patch of another colour in the picture ("On real captures", 2026-12-24). Photos taken before each
   have their own white balance, and gain from the same. (A gain an image, no image the reference: M. Brown and
   D. Lowe, "Automatic Panoramic Image Stitching using Invariant Features", IJCV 74, 2007, §6. The reweighting:
   P. Holland and R. Welsch, "Robust regression using iteratively reweighted least-squares", Communications in
   Statistics 6, 1977.)

   A lens's fall-off can only be told from the scene's own light where the lens sees one place at different
   distances from its middle: two frames of it overlapping, a panorama. A shot of three cameras has one frame a lens,
   all sharing their middles, and a room lit from where they look fits every lens's fall-off at once: only how the
   lenses differ is known. There the main camera's lens keeps none and the others are fitted to agree with it. Each
   lens's correction is held beyond the farthest point the overlap measured, never extrapolated; and a fall-off of
   more than 3 stops down or half a stop up there is not believed: gains alone instead.

   Last, **each frame's tones** (`Photometric.smoothed`, `Tones.swift`; "From photos taken before"): what is left,
   where it is smooth over a frame, on the same places. The phone's own frames need it: their raw is not one
   exposure's all over, whatever is held ("In a dark scene").
5. **The picture** (`Stitcher.swift`): a projection, flat for a view within 55° of its middle every way (seen from
   the middle, so a view straight down or up is flat too), and for a wider one as long as a flat picture that ends 65°
   from its middle leaves out under a third of what the frames saw; else a cylinder around the vertical, or a sphere
   where some of it is more than 60° up or down from level ("Which projection", below). It is chosen before the frames are
   aligned. The picture's pixels are as fine as the frames' at their middle
   (the finest lens's, for a shot of three), at most 150 million. Each pixel is a direction; each frame that sees it
   (through its lens's distortion and its own warp) gives its colour by a cubic through its own pixels
   (`Picture.sampleCubic`, Catmull-Rom's weights, held within the four nearest pixels' values so an edge does not
   ring), its red, green and blue each divided by its gain, fall-off, colour and tones, weighed by its distance from
   its own edges, squared, so that seams fade,
   and by its priority (a shot's finer lens counts more, as the square of its focal length). Where the panorama's
   pixels are half the frames' size or less (the 150 million reached), the frames are first reduced by whole pixels.
   The picture's rows are level, so the horizon is; but a flat picture of a view more than 60° down or up has no
   horizon in it and no heading worth the name (straight down, the mean direction's yaw turns with the slightest
   lean, and the picture with it, askew to its frames): its rows are the frames' own, by the quarter turn nearest
   the level picture (`Merge.panoramaShape`). A frame's outermost 2 pixels are not drawn (`Frame.edge`): the
   demosaic has no neighbours there.

   The loop over the picture's pixels reads each frame as plain numbers held for the loop (`Frame.eyes`,
   `Picture.view`, `Photometric.curves`, `Seams.shares`), never the frames themselves: read as Swift values, every
   pixel took and gave back a count on each frame's arrays and looked its lens up by name in a dictionary, and that
   was nearly all of the drawing (two 12-megapixel frames: 10.6 s of drawing, then 0.2 s; `LoopTests` holds the two
   ways to the same numbers).
6. **The merged DNG** (`Still/LinearDNG.swift`): written band by band as the picture is made, too large to hold.
   Linear Rec. 2020 (LinearRaw, the colour matrix Rec. 2020's, AsShotNeutral 1 1 1) as Tonalité writes its own
   linear DNGs (tonality-editor, `crates/raw/src/dng_write.rs`): 16-bit floats in 256² tiles, Deflate with the
   floating-point predictor (`Still/FloatTiles.swift`; Apple's Deflate, stored blocks on Linux), white 1.0 at the
   brightest value the merge holds; `BaselineExposure` brings the first frame's white back. Tonalité's server and this
   app's editor decode that layout themselves and keep its `BaselineExposure` (`Decode/LinearDNG.swift`); a 16-bit
   integer DNG they read as any other RAW, at the stand-in exposure, 1.15 stops. A small sRGB preview in its SubIFD.
   Its notes (ImageDescription) say what the merge found: the frames merged in each direction, what the adjustment
   moved, the lens it found.

   Until 13 December the merge wrote 16-bit integers: the editor opened them at the stand-in, as many stops dark as
   the merge had headroom, and black where a fit had gone wrong (the owner's three lamp-lit shots: +18 to +21 stops,
   black but for the ultra wide's corners). The floats also keep the shadows: the old merges rounded them to 1/65 535
   of the brightest value. Deflate makes the merge about 40 % smaller (the 18:08 shot: 131 MB, 223 MB before). Core
   Image opens no DNG under about 100 kB: no merge is that small.

   **As bright as Tonalité shows its frames** (the owner's choice, 2026-12-13: "They should match Tonalité"). Since
   2026-12-25 the editor opens the camera's own mosaic DNGs at the gain each states, as the preview showed them
   (docs/DESIGN.md, "As the preview showed it"), and a merge follows (method 7, `Merge.opens`): a panorama opens as
   bright as the middle one of its frames does by itself, a shot as its main frame. The picture's values are of the
   first frame's exposure, so another frame's opens at what its file states and the light it had beside the first's,
   in stops; the middle one of those is what the file states, plus its headroom. Frames of one exposure all open
   alike; where each has its own, the picture does not hang on where the first one looked. Whoever draws a merge from what it decided finds the same number from the same frames.
   The owner's captures so far state 0.7 to 5.7 stops: those of dark rooms opened up to 4.6 stops darker
   than their previews, one in full light 0.5 brighter. Two of them merged again: at their photos' middles the
   panorama opens 0.1 stop from the photo, where it was 1.1 and 3.2 darker. Until method 7 a merge stated the stand-in, 1.15 stops, which is
   what the editor then showed the frames at; it stays for a file that states nothing believable. In another DNG
   reader, too, the merge and its frames are now alike. The values themselves are method 6's.
   A merge of photos taken before keeps 0: its photos were decoded as the editor shows them.

   **Where the picture is whole** (the owner, 2026-12-23: a crop that can be undone, on the phone and the server).
   A panorama's frames rarely fill a rectangle: its rim is black where no frame looked. Nothing is cut from the
   file. While the picture is drawn, the merge finds the largest rectangle every pixel of which some frame saw
   (`Stitch/Whole.swift`: a row at a time, the largest rectangle under the heights of the seen columns, the first
   met of two as large), and the DNG says it as `DefaultUserCrop` (tag 51125: top, left, bottom, right as shares
   of the picture, written as exact fractions of its pixels), a tag of the DNG specification for the crop a file
   asks an editor to start with. `Stitcher.Result.whole` has it; nothing where frames saw all of the picture, or
   none of it.

   The editor opens such a file cropped to it (`EditRecipe.starting`, `App/Tonalite/FileCrop.swift`): the crop is
   the photo's first version in its history (`PhotoEdit.start`), an edit like any other. The crop tool shows all of
   the picture with the crop drawn on it, its Reset gives the rest back, and History's Original is the whole
   picture. A photo opened before, or edited, is left as the person left it. Tonalité's server writes the same tag
   in its merges and tells the phone of it for a photo it holds (`ServerPhotoMeta.Info.userCrop`), and its editor
   opens a merge the same way (docs/PEER.md, P-53 and its S-52). For such a photo the crop tool's Reset keeps
   "all of the picture" said outright in the edit (`Geometry.kept`), where it leaves nothing for any other photo:
   with nothing said, a server would take the photo for never edited and crop it again.

   Checked on Linux: the rectangle against every rectangle of 400 made-up pictures, and by one checksum that the
   server's loop keeps the same one; the tag in a merge's own file, read back; a file turned each of the eight
   ways; the contract's two panoramas (`whole` in `contract/phone/panorama-merge.json`, which the server's merge
   is held to within 2 pixels and meets exactly). On the Mac (2026-12-23): the app builds for a device with this
   in it; the rectangle's checksum is the same; and Core Image does not apply the tag (a 1024 × 768 file asking
   for a crop decodes at 1024 × 768 through `CIRAWFilter`, and ImageIO says the same size), so the crop is the
   editor's and History's Original is all of the picture. The app still takes the crop only when the picture
   decoded is as large as the file says, so nothing would be cropped twice. **Not checked**: any of it on a
   phone or in the simulator (the crop tool with such a file, a merge opened from a server). Thumbnails of a merge
   never opened show all of it.

Colour and tone are untouched by all of this: the merge is still linear Rec. 2020 from each frame's own matrix, and
how it looks is the editor's.

A shot of three cameras: the main camera's frame in the middle, the others placed by their calibration
(`fromMain`), then aligned on the pictures (the calibration is a degree out or so); a flat view at the finest lens's
pixels, turned as the shot was. Written as `<shot>-merged.dng` beside the frames.

### Which projection

The owner, 2026-12-24, of panoramas that came out bowed: "I couldn't find an option to decide for which type of
projection I wanted before merging, and after they had merged I couldn't seem to find a way to ask for a different
projection." The four they meant were spheres: 9 and 10 frames of the main lens, their middles 75° apart across and 98°
up and down, corners up to 117° from the middle. By itself a merge was flat only while every corner was within 55°,
and nothing on the screen said so. `Stitch/Projections.swift`:

- **By itself** (`Merge.own`; method 6, the owner's choice of 2026-12-24, of a flat picture that cuts off the far edges
  against a sphere that keeps them): flat while every corner is within 55° of the middle, as before; and beyond that too,
  where a flat picture leaves out under a third of what the frames saw. The owner's four leave out 27 % and are now flat;
  their captures that leave out 41 % and more stay spheres. Else a cylinder while all of the view is within 60° of level,
  else a sphere. How high a view goes is read from its frames' outlines: until method 6 from their corners alone, and a frame
  that looks up has the middle of its top edge far above its corners (one at 55° up, 64° tall and 80° wide, reaches 87°,
  its corners 54°), so that a dome could come out a cylinder. It is chosen from where the motion had the frames, as the
  screen's choices are, so that what was said is what is made. The merge's notes say what is left out ("beyond its edges:
  27 % of what the frames saw").
- **A single wide row** of frames drawn flat bows in at the top and the bottom toward its middle, with nothing in its
  corners: it opens cropped to where it is whole, as every merge does.
- **Before a merge**: Merge as… beside the camera's Merge the panorama, Merge in the library's tile, and Projection in
  Merge photos offer Automatic (that rule, and what plain Merge does), Flat, Cylinder and
  Sphere. In the first two each says what it does to this panorama, worked out from `panorama.json` alone in some
  milliseconds (`Merge.choices`): how much of what the frames saw it cuts off, and how much less fine it is where the
  150 million pixels do not hold it whole.
- **Flat, of a view too wide for it**: a flat picture ends 65° from its middle, across and up, and so does a
  cylinder up and down (`Merge.widest`). At 65° a flat picture draws a thing 2.4 times larger across its way out than in
  the middle and 5.6 times along it, and it grows without end from there. What is beyond is left out: about 27 % of what
  the frames saw, for each of the owner's four. On a capture like them of 12 frames the flat picture was seen by some
  frame at every pixel, where the sphere was 26 % unseen and opens cropped to 54 % of itself. The 65° is the owner's
  choice, 2026-12-24, with the same picture at 60°, 65° and 70° side by side.
- **Refused, and why said** (`Merge.Unfit`), where it would leave out more than half: before anything is developed (for
  photos, once they are placed). It is never drawn as another. The share is of the frames as the motion had them;
  where the merge then finds that the camera moved near a wall it may be another (41 % said and 54 % in the end, for one
  capture), and that no longer stops it: the notes say what it was.
- **After a merge**: Merge again as… on the library's tile (`Merge.again`), from the frames, beside the first merge and
  never in its place: `merged_<folder>-flat.dng`, with `merge-flat.json`. The editor keeps an edit by its file's path, and
  one made on a sphere would fall elsewhere on a flat picture put in its place. The tile shows the one made last, and
  its menu opens the others. Where the frames look, their lens, exposures, colours and tones hang on no projection and
  are the first merge's; the seams are cut again and the frames made to meet along them. The file is, to the byte, the
  one a merge asked for as that from the beginning makes (`ProjectionTests`). On Linux it took 26 s where the first
  took 29: developing the frames and drawing the picture are most of a merge.
- **Written down**: `merge.json` has two more fields, both optional. `asked`: the projection asked for, left out where the
  merge chose. `unmet`: each frame's warp before the frames were made to meet, which a merge again begins from. One merged
  before this has no `unmet`, and is merged again from the beginning.
- **Your server** is sent the first merge and its `merge.json`, as before: a merge again stays on the phone.

**All the way round** (method 6; "fix the 16 degree loss", the owner, 2026-12-24). A picture ended 3 radians from its
middle, so that a panorama all the way round lost the 16° opposite it. A cylinder's and a sphere's picture now goes to
180° either side, and a sphere's to straight up and straight down. How far a frame reaches is no longer read from its
outline's points alone (`Plan.bounds`): a frame that lies across the direction opposite the middle is at both ends of the
picture, and one with straight up or down in it has every heading. The picture's size, the rows each frame is drawn in
and the cells it may have between the seams all come from there. The picture's two ends meet, but no seam is cut across them:
the frames on either side of the join are placed and matched in brightness together like any others, and are not made to
meet there. On a real capture that reaches all the way round (21 frames, Linux, 48 s) the one frame that lies across the
join, whose part beyond 3 radians was left out before, is drawn on both sides of it, its lines running on from one end
of the picture to the other.

The contract (`contract/phone/panorama-merge.json`) has eight views without pictures, `views`: what each takes by itself,
and the size, the origin and the share left out of each projection's picture, which the server's merge is held to.

### Matches

`Stitch/Match.swift`. The alignment brings whole frames together to a fraction of a pixel on average; what the
frames, their lens and their warps are then fitted to is the same things found in both, each to a fraction of a
pixel. In each pair of frames that overlap, **places** of one: in each cell of a grid (24 along the long side), a
corner where the cell has one (Shi and Tomasi's measure), else the strongest **edge** of the cell, and nothing
where nothing changes. A room has more edges than corners (a shelf, a door frame, the rim of a round thing), and an
edge that breaks at a seam is what the eye finds first; with corners alone such frames had nothing to hold them.

Each place is looked for in the other frame near where the rotations say it is, by the normalised correlation of a
small patch **drawn as the other frame would see it** (turned, scaled and bent by the lens as the two frames
differ), on small pictures first (pixels four times those of the frames' matching level, which only say where to
look), then that level's, and the full picture last when it is finer; the place refined twice by a parabola through
the correlations around the best, along the patch's own two directions. A match needs a correlation of 0.8.

**How surely** a match is known comes from its own patch: near its top the correlation falls by half of δᵀ M δ for
a shift δ, M the spread of the patch's gradients about their mean, less what the patch's own values explain of it,
over the patch's variance (the structure tensor of Lucas and Kanade's and Shi and Tomasi's trackers, taken for a
correlation, which sees neither a patch made brighter everywhere nor one lit more: a plain ramp of shading says
nothing of where it is). So a shift is known to about √((2 (1 − ρ) + 0.02) / m) pixels along each of M's own
directions, ρ the correlation at the top and m M's size that way: a corner both ways, an edge across itself alone
(along itself the best place is anywhere, and where it fell says nothing), a soft shadow to a few pixels of a small
picture. Each match carries that (`Match.axis`, `Match.sure`) and the size of the pixels it was found on; a way
known to no better than 3 pixels of its picture does not count; a place the full picture says nothing sure of (a
frame the hand shook) keeps what the smaller picture found, known that much less surely.

**Looking far.** The first look reaches 16 pixels of the matching level each way (64 of a telephoto frame). Frames
come in farther than that from where they are: a gyroscope's drift, and above all the phone's own move between
frames before something near, which no rotation says (the owner's indoor capture: frames the adjustment then turned
4°). So where the frames have pictures small enough (a phone's do), each place is also looked for four times as
far, on pictures four times smaller again, and followed down from there. Found both near and far, it is where its
**surroundings are more alike** on the small pictures, the nearer unless the farther's clearly are (0.05 of
correlation): a patch of the full picture finds something like itself near anywhere, and of a made-up frame 40
pixels from where it was said, three matches in ten were of the wrong thing nearby while the far look was only
tried where nothing was found near; three in a hundred so.

### The lens

`Stitch/Lens.swift`. A frame's picture is a pinhole's bent by its lens: a point at (x, y) from the middle (in focal
lengths, r its distance) is drawn at (x, y) · (1 + k1 r² + k2 r⁴), Brown's first two radial terms; inverted by
Newton's steps, and refused beyond where the curve folds back. One k1, k2 and focal length for each lens of a merge
(all the frames of a panorama; each camera of a shot), found by the adjustment when it has enough to find them from:
three frames of the lens and 60 matches. And each frame's **warp**: a grid of 8 × 8 moves over the frame, bilinear
between, for what is left when one point of view cannot explain the frames (the phone moved as it turned).

### Adjusting them together

`Stitch/Adjust.swift`. Every frame's rotation (the root's held), each lens's focal length (as a log), k1 and k2,
fitted to all the matches at once: a match's point, sent through its frame to a direction and through the other
frame back to a pixel, should fall on the other's. How far it falls counts **each way by how surely the match is
known that way** (`Match.weighed`): in pixels for a corner known to a pixel, less for one found on a small picture,
across itself alone for an edge. Levenberg and Marquardt's steps on Huber's loss (a match more than 2 such pixels
off counts less and less), the Jacobian by differences, the normal equations by Cholesky. Held by what is known
besides:

- each frame near where it came in looking (1°);
- two frames taken one after the other near the turn **the phone's motion** measured between them (0.3°): a
  gyroscope drifts over a minute, not over a second, so a frame with nothing to match in it (a sky, a plain wall,
  the dark) stays where the motion puts it against its neighbours, and a ring that closes does not open;
- the focal length near what the frame's intrinsics said (2 %; 5 % for photos taken before, whose files say less),
  k1 and k2 near none (0.3, 0.15).

Matches more than max(4 pixels, 4 times the median) off after a first fit are left out (things that moved, a wrong
match) and the fit made again; when the lens found moves a frame's corner by more than 1.5 pixels, or the frames
came in more than 8 pixels from where they are (things were looked for at the end of the matcher's reach, drawn as
a frame turned otherwise would see them), the matches are looked for again from where the frames now are and the
fit made a third time. Then the warps: half of what each match is still off by, to
each of its two frames, spread over the frame's grid by a membrane (each node held to its neighbours and a little to
nothing, the matches' pull re-weighted the same robust way), at most 1.5 % of the frame's short side. An edge pulls
its frames across itself and no way else (the grid's two displacements are solved together for that). The merge's
notes say all of it: "adjusted on 768 of 769 matches in 15 pairs: 1.39 px apart, then 0.06; main focal × 1.0109,
distortion -0.1484, 0.0238". The pixels it states are the median of the matches known both ways on the finest
pictures any was found on.

**Where the camera stood.** A phone turns about a hand, not about its lens, and a turn alone cannot say what a
camera that moved saw of something near. When the phone's motion says how the frames were turned and a turn alone
still leaves them apart (their median weighed distance over 1), each frame is also given a place the camera stood,
before **one surface** for the whole panorama (`Surface`, `Stand` in `Lens.swift`): its nearness (one over its
distance) in a direction a constant plus the direction's share along a line, so a sphere around the camera (a
room), a flat wall, or anything between; all in the surface's own unit, since pictures give a move as a share of
how far things are and never in metres. The plane of a "plane plus parallax" mosaic (Irani and Anandan 1998;
Szeliski 2006), widened so a whole turn has a surface too. The frames go back to where the motion said they
looked and stand where the alignment showed them looking from. A model with more to move always brings the
matches it was fitted to closer, so it is fitted to three matches in four and **kept only if it brings the
fourth, which it never saw, within 0.7** of where the turn alone left them; and tried only where every frame's
own matches say where it stood (60 things: two for a corner, one for an edge), since a frame of plain wall stands
wherever its neighbours leave it. The notes say what was tried and what was kept. The distance it states is the
model's, not a measure of the hand: before a far landscape the same terms take up what else a turn does not say.

### Checked, and not (2026-12-22)

On Linux (`dev/test`, the tests of Still, Stitch and MultiFrame: 101, all passing), against a made-up world whose
truth is known (`Still/TestWorld.swift`, which now draws through a lens, from a camera that moved, with things at
their distances):

- **The lens found with the frames**: six frames of a lens drawn with k1 −0.15, k2 0.03 and a focal length 1.5 %
  off what the frames say: found −0.148, 0.024 and 1.1 % (the three trade against each other at the frame's edge);
  matched things 1.39 pixels apart before, 0.06 after; every frame within 0.2° of the truth.
- **A frame with nothing in it** (black) stays where the motion put it against its neighbours.
- **A camera that moved as it turned** (25 cm about a pivot, a floor 1.2 m away): 1.28 pixels apart, 0.55 adjusted,
  0.25 with the warps.
- **A package with its bursts kept** (three directions of six frames) merges them itself, the notes saying "5.2
  frames' light each": 0.46 of single frames' noise (1/√5.2 is 0.44). Measured in the merge itself, each pixel
  against its neighbours two to each side, less the same from a merge with no noise. (Measured against the made-up
  world until the real captures: a merge a row larger than another is a pixel off the world somewhere, and that was
  most of what the test saw: it said a third less noise where there was more than half less.)
- **An edge** alone between two frames (a wall of two tones) is matched across itself to a quarter of a pixel and
  said to be known no way else; adjusted on it, the frames meet across it (0.03 pixels) and are moved along it no
  farther than the motion allows. A warp follows edges across themselves and stays where it is along them.
- **A frame 40 pixels from where it was said to look** (1280 × 960) is matched all the same: 229 matches of the
  272 found from where it truly is, six of them wrong.
- **A camera that moved along a near wall** (six frames, 15 cm a column and 10 cm a row before a wall 2 m away):
  a turn alone leaves the matches 0.77 pixels apart and bends the lens to do it (focal × 1.066); with where the
  camera stood, 0.02, the matches kept aside 1.32 then 0.07, the wall found flat. The same moves before a wall
  200 m away: no surface is looked for.
- **A view from straight above**: the picture has its frames' rows whatever the heading and the lean, and is no
  larger than what they saw; steeply down in an upright hand, it stands as the level picture would.
- **The loop's plain views** of a frame (lens, warp, where the camera stood) and of the exposures say what the
  frames and the fit say, to the last bit.
- **Memory**: a merge over its budget of pixels gives the same picture from frames kept in mapped files.
- **The guide**: every direction of the sphere in a frame for the three lenses' shapes, under 1 % of them at a
  frame's very edge; the survey's plan for a bright room, a night and a clipped survey; the package's record and
  motion file as the contract's examples.
- **Against the server** (tonality-editor pull request 57; its `docs/PEER.md`, S-36): a package written here (five
  directions of four noisy frames, kept, the motion drifting) was read and merged by its `tonality-dev pano-package`.
  The server's burst merge, written again from the same papers, differs from this one by 1 level of 65,520 at most;
  a package placed by the motion alone lays out right there, so both sides read the rotations the same way; its own
  merge of the five directions shows no seam. Its corner detector finds nothing to hold in `TestWorld`'s soft blobs:
  the check used a copy of the world with hard-edged squares added.
- One tolerance was loosened: three frames aligned within 0.083° where the test asked 0.05° (`MergeTests`). The
  editor's demosaic gives the made-up world's fine pattern a lean of a tenth of a pixel that bilinear's blur hid;
  the adjustment after it brings the same frames to 0.17 pixels.

**Not checked**: anything that needs Xcode or a phone. The camera's part (`StillCamera.burst`, `hold(seconds:…)`,
`letGo`, `limits`, `held`), the motion's watcher (`MotionLog.watch`), the screen (`PhotoPanorama.swift`,
`PhotoCamera.swift`) and the merge's background task and GPU develop were written against the frameworks'
documentation and the code beside them, and only parsed (`swiftc -parse`): they have never been compiled, and the
first build may well stop on them. No frame of a real sensor has gone through the burst merge or the adjustment:
the noise measured from a real burst, the motion's and the frames' clocks agreeing to a few milliseconds, the
rolling shutter over a frame's rows, how far the lens's focus moves its focal length and the time a direction takes
to merge on the phone are all still to be measured there.

The guide's drawing of 2026-12-23 ("Taking one", "How they are drawn"): the moment it draws for is tested on Linux
(`whatIsDrawnOverThePreviewIsForTheFrameItShows`); the screen's code builds on the Mac under Swift 6 with no error,
and the crawl's camera part (`CameraCrawl`: the camera step and the panorama step, three frames taken, merged and
opened) passes in the simulator, where the drawing stands still between frames (the Mac session's report,
2026-12-23). On a phone (the owner, TestFlight 0.2.5, 2026-12-23): "The panorama capture and guidance is much better,
they are in the right place and move in line with the phone for the most part." The moment drawn for stays as
estimated: nothing is given to `-photo.panorama.pointsLater`. What "for the most part" leaves is not known: a fast
turn, the moment after a direction is taken (its merge still runs on every core while the phone moves on), or the
phone moved rather than turned, which points on a sphere do not follow, are the places to look. What was wrong
before was read from the code, not measured, and nothing of the new drawing is measured either: it is the owner's
eye that says it holds.

### On real captures (2026-12-22)

The owner's seven panoramas taken with the app's first panorama code on an iPhone 17 Pro (version 1 packages: one
frame a direction, no bursts, no motion file; 4224 × 3024, 12 bits): three of two frames straight down in the dark,
and three with the telephoto lens (a focal length of about 12 200 pixels) of 10, 17 and 44 frames; one a copy.
Merged on Linux by a small command-line harness kept outside the repository (24 cores), each result developed by
the server's `tonality-dev linear-dng` and looked at; and measured by something that is not the merge's own matcher
(patches of each frame looked for in each frame it overlaps, from where the merge put them: how many places are
found within about 7 pixels, and how far those are). The captures stay with the owner: nothing of them is in the
repository.

What they showed, none of which the made-up world had:

- **The 17 frames, indoors, something near before plain walls, a large round thing behind it**: merged broken
  (frames misplaced by hundreds of pixels). Two causes. The alignment's search over ±5° turned frames 4° to 9° to
  a better score: a plain wall or the arc of a round rim correlates well in many places. And with corners alone the
  adjustment had 95 matches for 17 frames, 76 of them kept. Now ±0.5°, edges matched as well as corners, each match
  weighed by how surely it is known, and looked for far: 1163 matches, 960 kept, and a whole picture. The measure
  finds 927 places in agreement where it found 582 (their median the same 3.6 pixels: it only finds what is within
  its reach).
- **The 44 frames, a landscape under a sky**: fine before, finer now. Where the camera stood is kept (the matches
  kept aside 1.74, then 0.89): 0.60 pixels left between matches (1.00), the measured places a median 0.87 pixels
  apart (1.17) before the warps and 0.79 (0.91) after, the largest warp 3.5 pixels (11.2).
- **The 10 frames, outdoors**: as before to the eye and the measure (a median 2.24 pixels apart, 2.27 before), on
  1180 matches of 1264 where it had 313 of 350.
- **Straight down**: the pictures came out 27 % to 89 % unseen, the frames askew in them (one laid out as a
  cylinder): the mean direction's heading is anyone's guess at the pole. Now the frames' own rows: 0.5 % unseen.
- **Time**: drawing was most of it, and nearly all of that was Swift's counting of who holds each frame's arrays
  ("The picture"). The 10 frames: 55 s, now 25 s (17 s of it developing the frames); the 44: 206 s, now 131 s (73 s
  developing, 37 s adjusting, 5 s drawing and writing). On a phone the develop is the GPU's.
- **The burst test** measured the wrong thing ("Checked", above).

What they still show:

- **Something near, a camera that moved.** In the 17 frames a table a forearm from the lens steps by about 90
  pixels where two frames meet, and its cloth is sharp on one side of the seam and soft on the other: no one
  point of view, and no one surface, has both the table and the wall. The frames were taken by the earlier
  capture, turning about the wrist; the adjustment turned them up to 4° from where the motion said to take the
  move up. Where the camera stood was tried there and not kept (the matches kept aside 2.86, then 2.16: not the
  0.7 asked).
- **A pair of frames with nothing between them** but a plain wall and one curved edge is held by a handful of
  matches (eight found, one to three kept after the fit): where they meet, a rim came out whole or doubled by 60
  pixels as other things in the matcher changed. The seams make it worse: their cost is the frames' difference in
  luminance, a pale rim against a pale wall has little, and the cut ran along the rim between its two places
  where it should have crossed it once.
- Not seen yet: any package of the new capture (bursts, the motion file, the survey's held exposure and focus), so
  nothing of the burst merge on a real sensor, nor of the temporal noise reduction.

### On real captures (2026-12-24)

Two panoramas the owner took with v0.2.5 on an iPhone 17 Pro, the first packages of the new capture seen whole
(version 2: each direction a burst merged on the phone, the motion file, one with a survey): 21 frames indoors at
night with no survey (1/15 s at ISO 640, held from the first frame) and 15 frames after a survey in a scene nearly
dark (1/55 s at ISO 5184). Merged on Linux by the same harness as above, the merged files read by a small script
kept outside the repository. The captures stay with the owner.

What they showed:

- **Light that changed between frames.** One of the 21 frames reads 1.0 lower in log (1.4 stops) than every frame
  it overlaps, for the same things, and its blue 0.3 to 0.5 lower again against its green: over 150 to 500 places a
  pair, half of them within 0.08 of the pair's middle, with the same exposure and the same gain in its record as
  its neighbours. The light itself had changed for that frame. It was the frame the others are placed from, and
  every other frame was divided down to it: the picture came out 1.41 stops darker than its frames, with that
  frame a patch of another colour, hard-edged (its seams 0.3 to 0.55 apart in blue; the others within 0.02). With
  the gains levelled, a colour a frame and the tones of each colour ("The merge", step 4): the picture as bright
  as its frames, the patch gone to the eye; the frames 0.020, 0.020 and 0.026 apart in red, green and blue at the
  middle place they share, where gains alone left 0.031, 0.031 and 0.045. The merge takes the time it took (47.0 s
  for 46.9; drawing 3.5 s for 3.2). The frames of the row looking down are also about 0.2 under the row above.
- **The earlier captures** ("On real captures (2026-12-22)": 10, 17 and 44 frames by daylight) merged again: no
  frame's colour over 0.04 stops, the frames as far apart as before (0.013 to 0.018), the same time.
- **A scene too dark for a frame held by hand.** The 15 frames are within a few of the sensor's levels of black
  (the camera's own gain for them, in each DNG's `BaselineExposure`, is 5.3 stops); the merge found 107 matches
  and no place to compare exposures at, and its picture is black at the editor's exposure. Not the merge's to
  mend: the survey's plan is what chose 1/55 s there ("The survey").
- **How steady a hand is**, from the motion files, the turn over each frame's exposure times the focal length: at
  1/15 s a median 4.3 pixels, nine in ten under 7.9, the worst 14.9; at 1/55 s 1.3, 2.8 and 4.2. The phone turned
  at a median 0.023 to 0.025 rad/s while a frame was exposed (nine in ten under 0.042 to 0.056): the survey's
  0.02 rad/s for a hand held still is the middle hand, not a careful bound. A record's `blurPixels` (a median 9.5
  for the first capture) is the fastest turn in a window padded about the exposure: more than the frame got.
- **A frame's time may be its exposure's end.** In the first capture (frames 1/15 s long, one after the other
  with no gap) the frame each burst's merge picked as sharpest is the one the gyroscope says turned least in 12 to
  14 of the 21 bursts when each frame's exposure is taken to end at its time, and in 2 of 21 when it is taken to
  start there, as `PanoramaCapture` and the guide take it. One capture, and the second (short exposures, black
  frames) says nothing either way: to be settled with a burst kept whole (Keep frames), where the shift between
  frames can be measured against the motion.

What they still show:

- **Near things, a camera at arm's length.** The first capture was placed by where the camera stood too (up to
  0.28 of the surface's distance), with 7.7 pixels left between matches: where two frames meet across something
  near, its edge steps by about twenty pixels. (Most of it since closed where the seams run: "Frames made to
  meet", below.)
- Frames 1/15 s long are soft beside what the lens can do (the hand's 4 pixels above).

Not run here: the tests of photos taken before (`RenderTests`, which decode with Core Image) and anything on a
phone. The engine's own tests pass on Linux, with a new one (`MergeTests`,
`aFrameTakenWhenTheLightHadChangedIsBroughtToTheOthers`: five frames, the one the others are placed from 0.4 as
bright, redder and less blue; merged with and without the change, the two pictures are 0.001 to 0.003 apart in log
in each colour, where the merge before came out 0.9 lower).

### Frames made to meet (2026-12-24)

The same day, of the first capture above (21 frames, merged at its frames' own size, 16 942 × 8 558): sixteen
places along its seams looked at one by one showed things twice (one of them 45 pixels apart), a straight edge as
two lines, another stepped. Measured along every seam as `Meet` measures ("Seams", step 5): at the 1 128 places of
16 291 with something to tell the frames by, the two frames were 9.8 pixels apart at the middle place, 33 at one in
ten, and over 15 at four in ten; the vectors run alike along each seam, largest across what is nearest the camera
and at the picture's sides, small where the scene is far: near things against far ones, a camera at arm's length.

With the frames made to meet (method 3), the five captures kept here, each merged whole with and without:

| Capture | Places told, of those looked at | Apart before: middle (nine in ten) | After | Largest warp | Time |
|---|---|---|---|---|---|
| 21 frames (2026-12-23) | 1 128 of 16 291 | 9.8 px (33.0) | 0.7 (4.3) | 38.9 px | 1.2 s of 49 |
| 17 frames (2026-12-19) | 673 of 9 167 | 4.7 (19.4) | 0.3 (4.5) | 32.5 | 0.6 s of 36 |
| 10 frames (2026-12-18) | 823 of 6 241 | 1.5 (4.1) | 0.6 (2.3) | 12.0 | 0.5 s of 24 |
| 44 frames (2026-12-22) | 2 155 of 9 472 | 0.3 (1.2) | 0.1 (0.4) | 22.2 | 1.0 s of 105 |
| The scene too dark, 15 frames | 36 of 32 018 | 32.1 (52.2) | 32.1 (52.2) | none | 1.8 s of 35 |

In the first, what showed twice is one thing again and the edges are whole, at the same sixteen places and at the
twelve where the frames were furthest apart; no straight edge looked at bends for it. What is left there is what
the step cannot do: where a seam crosses the edge of a thing that stands in front of something far, the edge
still steps, or follows the seam's cells. In the capture of 44 frames the largest moves are where the scene itself
drifted between frames; what stands near moved up to 7 pixels with it, with nothing bent that shows. The dark
capture's frames are not placed at all (107 matches), and nothing is moved: its frames have too few places each to
say anything. The memory at its most is the same.

How the settings were chosen, on the first: with the warp's points held together eight times as much, each fit went
half of the way and three left 1.9 pixels (19.8); a grid of 43 points a side did no better than 29, and 15 worse
(2.4); a search of 96 pixels no better than 48; cutting the seams again after the frames met changed almost
nothing (their cost 61 164, then 60 787). Places far off the fit counting as two over how far (Huber's weight)
left one wrong place among right ones a pull of two pixels in the tests; Cauchy's leaves under half of one. Its
scale at 2 pixels left out places that were right (9.0 at nine in ten), at 4 it does not (4.3).

Not run: any of it on a phone, where the step should take a few seconds (it reads patches of the frames, mapped
from files for a large panorama, at some 2 000 places four times).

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

### In a dark scene (2026-12-24)

Three captures the owner took with the engine of "Frames made to meet": something bright in a dark place, 12 frames of
the main camera and 25 and 37 of the telephoto, one exposure held through each. The owner: "the guided panorama's end
result got worse … there are a lot of different colour patches". The two of the telephoto are exposed for what is
bright (the owner opened them 4 and 5 stops), and most of what they hold is under a hundredth of white. What was found:

- **The fits did not read the dark.** The gains came from places over a hundredth of white, the colours and tones
  from places over four thousandths: of 300 to 700 places two frames of the dark part share, none to four. A frame
  with none kept a gain of 1; one with a few was given what chance made of them: gains from −2.08 to +0.52 stops, of
  frames of one exposure. Those were the patches.
- **The raw's own shading changes from frame to frame.** What two frames differ by there is neither a gain nor an
  amount added: it runs along the sensor's rows, the same in the raw sensels as in the developed picture. Over the
  frames of a capture it is one shape (two thirds of the variation, the same shape in both captures): the middle rows
  brightest, the first and last darker by up to a stop, and stronger the darker the direction (−0.77 with the log of
  a frame's light, 0.88 with the first number of its `ColorMatrix1`, which the camera also changes by what it sees
  with the white balance held). The noise at the first and last rows is 2 to 4 times the middle's. All of it is what
  a correction of the lens's fall-off, made before the app has the frame and by less where there is less light, would
  do; Apple says nothing of one that was found. So a held exposure is not enough for a telephoto's frames to agree,
  and the tones must be fitted in the dark as elsewhere. Lamps' flicker was looked for and is not it: the shape does
  not move from one frame to the next.
- **The seams took the noise for detail.** Each cell prefers the frame with more fine detail (a shaken photo gives
  way to a sharp one). In the dark what is fine is noise, and the cut ran along the frames' very ends, where it is
  most: strips of coarse noise along every seam. Now the preference counts by the light ("Seams", step 3).

Measured along the seams of the merged files by a script kept outside the repository: over each stretch of a seam, the
step in brightness at the middle stretch, in stops, less the scene's own slope; inside, the same measured 12 cells
into the frames, which is what the scene and the noise make of it.

| Capture | Method 3 | Method 4 | Inside |
|---|---|---|---|
| 37 frames, telephoto | 0.221 | 0.044 | 0.034 to 0.045 |
| 25 frames, telephoto | 0.187 | 0.055 | 0.046 |
| 12 frames, main | 0.019 | 0.014 | 0.007 |
| 21 frames (2026-12-23) | 0.018 | 0.015 | 0.010 |
| 17 frames (2026-12-19) | 0.017 | 0.015 | 0.010 |
| 10 frames (2026-12-18) | 0.029 | 0.025 | 0.015 |
| 44 frames (2026-12-22) | 0.024 | 0.023 | 0.014 |

By eye, opened five stops, the patches and the strips are gone from the telephoto's two. The three fits take two
seconds of the 37 frames' merge on Linux (145 000 places where there were 10 000), and the memory at its most is the
same. How the tones' settings were chosen, on the 37 frames: held as before (a tenth, a hundredth), 0.084; as they are
now, 0.066, and a grid of 10 × 10 points 0.065 (all three with the seams as they were); places believed by half at
0.0003 of white and not 0.0008, the same 0.066. The light at which detail is believed by half: 0.003 of white left
0.057, 0.01 0.044, 0.03 0.046.

Not run: any of it on a phone. What is left: a frame's darkest places are lifted a little by its noise (a developed
value under black is kept as black), and more in a noisier frame.

## The same merge on the server

The owner, 2026-12-22: "get the server and phone to agree completely in how they merge images … I would like to get
the phone and server renders to be the same, or have both versions coexist in peace." Three things make it so.

**One method, written twice.** Tonalité's server has this merge written again in Rust, file for file
(tonality-editor, `crates/merge/src/stitch`: `Align`, `Match`, `Adjust`, `Lens`, `Photometric`, `Seams`, `MaxFlow`,
`Stitcher`, `Picture` and `Merge.panorama`), in the same order and at the same precision: `f32` where this has
`Float`, sums added in the same sequence, the first of equals where this takes the first. `Merge.method`
("Tonalité stitch 5") names it: it is the last of a merge's notes before the picture's size, so in the merged file's
description, on both sides. A change to what the merge computes is a new number: 2, on 2026-12-24, is the gains
levelled on their middle one, a colour a frame and the tones of red, green and blue each ("The merge", step 4); 3,
the same day, the frames made to meet along the seams ("Seams", step 5), with a frame's warp a grid of 8 × 8 points
or of 29 × 29; 4, the same day, the fits and the seams in the dark ("In a dark scene"); 5, the same day, frames each exposed on its
own ("Each direction exposed on its own"). What
a merge of another number decided is not drawn (`Merge.panorama(_:as:)` refuses it; the server decides for itself). The server's own solve (its `pano`) stays beside it for any camera's frames and says
`method: Tonalité pano 1` in what it makes. Two things here hung on the order a set or a dictionary gives its members
in, which changes from one run to the next, and were fixed for it: which of two frames that overlap the placed ones
alike is placed first (`Align.refine`: the first), and which four of five frames about a seam's cell are kept (`Seams`:
of frames with as many cells, the first).

**One arithmetic.** A machine's maths library is not the next one's: glibc answers with one routine on a processor
that has fused multiply-add and with another on one that hasn't, Apple's library is a third, and a few of their
results differ in the last bit. The solve turns such a bit into a focal length that differs in the sixth figure and
into other seams: on 2026-12-23 the contract below, written on one Linux machine, failed in its second case on a Mac
and on the server's older processor. So the merge asks no library for a sine, an arctangent, an exponential or a
logarithm. `Still/Steady.swift` has its own, from additions, multiplications, divisions and square roots alone, which
every IEEE machine rounds alike, always in the same order: Cody and Waite's reduction, then each function's series,
within a few units in the last place of the true value. `Rotation` and every file of `Stitch` use them; the server's
`steady.rs` is the same file in Rust. `contract/phone/steady.json` (made by `StillTests`,
`steadyFunctionsAreTheOnesInTheContract`) holds 533 values of them to the bit, which the server's test reproduces,
and a third writing in Python did. With them this engine writes the same `panorama-merge.json` whichever routines
glibc picks (`GLIBC_TUNABLES=glibc.cpu.hwcaps=-AVX2,-FMA` chooses the others), and the server's test passes with
both, every number 0.0 apart. A rotation's angle is read from its sine and its cosine both (`Rotation.angle`): the
cosine alone cannot tell a small turn from none, one step of rounding in the trace reading as 2e-8 radians. The
merge costs the same time (20.6 s for a 10-frame capture here, 20.8 s before).

**A contract.** `contract/phone/panorama-merge.json`, made by `StitchTests`
(`theMergeIsTheOneInTheContract`; `TONALITE_CONTRACT_WRITE=1` writes it), holds what the merge decides of three made-up
panoramas: every frame's rotation, focal length, lens, stand and warp (in one line a frame: 1 682 numbers for one
moved to meet its neighbours), its gain, colour and tones, the lens's fall-off, the
plan, how many cells the seams gave each frame and which (in one line), the headroom, and the merged picture at 48
places. The pictures are a painted wall seen by pinhole cameras (`ContractWorld`), drawn with additions,
multiplications, divisions and square roots alone, which every machine rounds alike: the server's test draws the
same pictures to the bit, merges them with its own writing of the method, and is held to the file. The first case
(four frames of a camera that only turned, the lens a hundredth longer than the frames say, the third taken in a
light half as bright, redder and less blue) has the lens found, the exposures levelled and that frame's colour
brought to the others'; the second (five frames of a camera that stepped along the wall) is placed by where the camera
stood, with two frames warped; both have their frames made to meet along the seams (0.3 pixels apart at the middle
place of the second's, 1.7 at one in ten, then 0.0 and 0.1); the third (four frames in a row, given 1, 4, 2 and 0.5
times the light and clipped at the sensor's white) has the exposures its record says, and what they lost. A change in what the merge decides fails the test here: give `Merge.method` a new
number, write the file again and add a line to docs/PEER.md, and the server's test fails until its merge follows.

**What was decided goes with the package.** A merge writes `merge.json` beside its picture (`Merge.Decided`:
`version`, `method`, the notes, and the `solution`: all of the above with the seams' cells as runs, `Seams.runs`).
Whoever has it and the frames draws the picture without searching or fitting anything: `Merge.panorama(_:as:)` here
(the same file to the byte from the same frames, `aMergeDrawnAsDecidedIsTheSameFile`), `stitch::drawn` on the
server, which does so by itself when a package's folder has the file. This is needed because two merges that each
decide for themselves need not agree even with one method: each side develops the frames on its own graphics
hardware, the results differ in a few values in a hundred thousand, and a search (which corners, which matches pass,
whether a turn alone explains the frames) can land elsewhere for less.

Measured on Linux, 2026-12-22, this engine (`panorama-merge`, below) against the server's (`tonality-dev
pano-package`), on six of the owner's captures from the app's first panorama code (2 frames of each lens, then 10,
17 and 44 telephoto frames; nothing of them is in either repository):

| | The two pictures |
|---|---|
| The same developed frames, each side deciding | the same, every value, on all six (38 to 450 million values); what was decided the same to the last digit |
| The same developed frames, the server drawing as the phone decided | the same, every value, on all six |
| Each side developing, the server drawing as the phone decided | the same size; 0.004 to 0.010 % of the values differ (an NVIDIA card; 0.001 to 0.003 % on a software renderer), those that do by 0.00001 to 0.0002 of white on average and by 0.003 at the farthest |
| Each side developing and deciding | the 2-frame captures as the line above; the 10-frame one 6 pixels narrower and 8 lower (1167 of 1261 matches kept, not 1180 of 1264); the 17-frame one, indoors with things at several distances, 18 narrower and 14 higher on the card, and on a software renderer another outcome altogether (it kept where the camera stood, which the phone tried and left: 13 588 × 11 038 against 13 846 × 10 832); the 44-frame one 28 narrower and 16 higher (10 166 of 12 213 matches, not 9 564 of 11 613) |

The develops themselves (this engine's on the processor, the server's on its card) differ in 0.001 to 0.016 % of a
capture's codes, a third to a half of them by one of 65 535 and nearly all the rest by two to eight. Not measured: the phone's own GPU develop against either (the app merges
with `PanoramaIngest`, Metal; it is the same kernels and should differ as little, but no phone has run this), and a
phone's run of `StitchTests` and `StillTests` with `Steady` in ("One arithmetic", above). A Mac's has been: on
2026-12-23 the Mac's session reported both contracts held there (`steadyFunctionsAreTheOnesInTheContract` and
`theMergeIsTheOneInTheContract`, in the release run of `release-0.2.4` at abcdb71, Xcode, an Intel Mac), and no
failure in either suite: the file written on Linux is the Mac's too.

`panorama-merge <folder>` (`Sources/panorama-merge`, built on Linux too) is the merge from a command line, with the
engine's own develop: it writes the merged DNG and `merge.json` in the folder as the app does. `--decided <file>`
draws as that file says a merge decided (the server's `--solution` writes one), `--solution <file>` writes what this
merge decided laid out to be read, `--pictures <directory>` each frame as it was developed, which the server's
command merges in place of its own (`--pictures` there), so that the two can be compared from the same pictures on.
A folder that must stay as it is is copied first.

## Sent to your server, and three ways

The owner, 2026-12-23: "I want the best quality possible, so if the phone is limited to what was done tonight, that's
fine, if the server can do better, then by all means it should", and "Offer a choice to the user after they received
their render from the server to either have the same, but higher resolution, or the server's better render, at the
cost of compute that not everyone can afford."

**Where.** From your server → Panoramas (`ServerPanoramas.swift`, the web editor's "Panoramas here" and its Send
page's sending; `Server/Panoramas.swift` in the engine), shown where the paired server says it merges panoramas or
takes them finished (`panoramas.merge`, `panoramas.finished` in its capabilities). Two lists: the panoramas in this
phone's Shots that are not whole on the server yet or not merged here, and those the server holds, newest first, six
shown. The camera's screen offers this phone's own merge alone: it had a button for the server for a day
(2026-12-23), until the owner, 2026-12-24: "Sending the panorama to the server is much much slower than processing it
on the phone. So the option does not need to show on the camera screen."

**Merged here from there.** The owner, the same day: "The panorama page shows only "send to server", it should also
show "merge locally" if it has not been done yet." A panorama whose folder has no `merged_<package>.dng` has **Merge
on this phone** (`panorama.<package>.merge`), whether or not the server has it: the same merge as the camera's
(`ShotMerge.swift`, which both use), on the working screen over the page, with Open the merged photo and Back to the
panoramas when it ends.

**What is sent.** The owner, the same day: "I would send the finished panorama and its seam map instead of the
original files." To a server that takes it (its S-59), a panorama goes as `merged_<package>.dng`, `merge.json` (what
the merge decided, the seams included) and `panorama.json` (how each frame was taken, and the noise each burst's merge
measured): `Panorama.finished(in:)`. The button says how much that is. One not merged here yet has **Merge and send**
(`panorama.<package>.mergeAndSend`): the merge above, then the sending. The server files the picture as the package's
first merge, as it is.

**Its frames, where they would give another picture.** Asked whether to keep a way to send the frames, the owner, the
same day: "Yes, but only for panoramas that would get a different result on the computer than the phone, I.e.
panoramas that are larger than the phone's resolution limit." This phone writes 150 million pixels at most
(`maxPixels`), and what a merge decided says when that held it: `Merge.Decided.larger`, the first frame's pixels a
radian over the picture's, from a fiftieth more, the rule by which the server offers its larger picture. Under such a
panorama, once it is sent, **Send its frames** (`panorama.<package>.frames`) says how many times larger the server can
draw it, and sends the motion and each direction's own DNG (`Panorama.frames(in:)`), never a burst's kept frames: each
direction's DNG was merged from them already. The ways below are on offer once the frames are there. Of six of the
owner's captures, three were drawn at their frames' size (1.00, 1.00 and 1.01 times) and three smaller than it (1.03,
1.11 and 1.22 times).

A server before its S-59 waits for every file the record names, so it is sent every file as before
(`Panorama.files(in:)`), merged here or not, and its panoramas have none of this.

Of the owner's captures, packed as the phone packs them (lossless): the merged pictures 166 to 470 MB, the frames
without the bursts' 311 to 959 MB, the packages with every burst's kept frames 6.0 to 6.7 GB. So the kept frames were
most of the wait; the finished picture is about a third smaller again than the frames.

**Sending.** Send to your server sends those files (`ServerClient.sendPanorama`), planned with the server
(`POST /api/device/push/plan`, each file as `Shots/<package>/<name>` with its size, time and day, `panoramaMerge:
arrival`), then each in pieces of the plan's size from where the server has it (`push/uploads`, `Upload-Offset`).
What is there already is not sent again, so Pause and a lost connection cost nothing: sending again carries on. A
plan the server no longer has (it restarted, or a day passed) is made again, twice at most. The screen stays on while
something goes. **The record goes last** (`sendingOrder`): the server takes a package for whole, and files or merges
it, once every file its first merge needs is there, and `merge.json` is not one of them; sent after the record it
would arrive at a merge already decided without it.

**The first merge is this phone's picture**, sent, or drawn there. From the frames with `merge.json` the server
searches nothing and draws what this phone decided ("The same merge on the server", above), within its own limits;
without it (a package not merged here, sent whole to a server before its S-59) it decides by the same method. The
picture is filed as a photo of the server's library (`merged_<package>.dng`), and Open opens it as any photo there.

*Checked on Linux (2026-12-24): the client, the package's lists and how much larger a merge's frames allow it
(`ServerTests`, `StillTests`, `StitchTests`, the server's example `contract/server/panorama-finished.json`). The app
is parsed only: not compiled, `ServerPanoramasCrawl` not run since, nothing sent from a phone.*

**Then more can be asked for**, once the frames are there, each another photo beside the first (`_server`,
`_cylinder`, `_larger`), never in its place. The server's own comes first on the screen, then the same on a cylinder where the server offers it
(`PanoramaWay.shownOrder`, the web page's order too; the server's answer lists `larger` first and `cylinder`
last). The owner, 2026-12-23, having looked at three captures merged both ways: "I prefer the server's
implementation with the crop already done. I wonder if it keeps lines straight? If so, that's the clear winner for
me."

| Way | What it is | What it costs |
|---|---|---|
| As this phone merges it (`phone`) | the first merge | the least: a few gigabytes |
| Your server's own merge (`server`) | the frames matched again by the server's own solve (its `pano`), its seams cut around what moved and blended across in bands: another picture, not this one made finer. Flat, its straight lines straight, wherever this merge's picture is ("Straight lines", below), and all of its picture kept, its file saying where it is whole as this merge's does | two to four times the memory and the time; for a capture 100° across drawn flat, 24.5 GB and a file of 717 MB |
| Your server's own merge, on a cylinder (`cylinder`) | the server's own merge on a cylinder, where it draws a wide capture flat: lines other than verticals bow toward the picture's edges. Offered only where that is another picture: where this phone decided a flat picture 90° or more across or up | less memory than the server's own, and a smaller file: 15 GB and 509 MB for that capture |
| The same picture, larger (`larger`) | the same decisions (rotations, lens, seams, tones) drawn from the frames at their own size. This phone writes 150 million pixels at most (`maxPixels`) and draws smaller when the frames hold more; the server draws them all, up to 600 million pixels and 65,535 a side (what its file holds), or as large as its free memory allows. Offered only where this phone merged the package and the picture can be larger | about as much as the first |

Before a way is asked for, its line says what it would be (the size, how many times this phone's) and the memory it
takes, with what the server has free for its own merge; where that may not be enough, a caution, and the server
itself refuses with a sentence before it starts, so nothing is lost by asking. A way under way shows its stage and
can be stopped; one that failed says why and can be tried again. The words are the web's (`PanoramaWords`), with
"this phone" and "your server" where the web says "your phone" and "this server".

Measured on the server (tonality-editor `panorama-agree`, an NVIDIA card, 2026-12-23), on three of the captures of
"The same merge on the server":

| Frames | As the phone merges it | Larger | The server's own |
|---|---|---|---|
| 10 | 12,828 × 8,260, 5 s, 2.3 GB | none: already at the frames' size | 12,248 × 7,208, 12 s, 6.4 GB |
| 17 | 13,846 × 10,832, 7 s, 3.4 GB | 15,987 × 12,507 (1.15 times), 8 s, 4.0 GB | 12,200 × 11,072, 19 s, 11.2 GB |
| 44 | 15,354 × 9,770, 14 s, 5.5 GB | 16,384 × 10,425 (1.07 times), 14 s, 5.8 GB | 16,384 × 10,296, 48 s, 13.3 GB |

**What limited "larger", and no longer does** (the owner, 2026-12-23: lift it; tonality-editor's branch
`full-size`, its PEER S-47). The table's 44-frame row was measured while the server's editor read a picture longer
than 16,384 pixels averaged down by a whole factor, and every way was held to that side. Its editor now shows and
exports such a picture at its own pixels, in tiles, and the same package's larger picture is 25,629 × 16,308 (1.67
times this phone's; 21 s, 8.7 GB, a file of 699 MB), its server's own 17,912 × 11,192 (55 s, 15.1 GB). What holds a
picture now is what its file holds (600 million pixels, 65,535 a side) and the server's free memory: where that is
short, the larger picture and the server's own are offered and made as large as it allows, so the size a line shows
can change from one reading to the next. This phone shows what the answer says and works out no size of its own.

**Straight lines.** This merge draws a flat picture, its straight lines straight, while every frame's corner is
within 55° of the middle across and up ("The merge", step 5; since method 6 also of a wider view, its far edges cut).
The server's own solve by itself draws a flat picture
under 100° each way and a cylinder beyond (verticals straight, other lines bowed toward the picture's edges), so of
the three captures above the 10- and the 17-frame ones keep their lines there and the 44-frame one, about 100°
across, would not. Drawn flat by the server's own merge, that capture's whole part is 22,464 × 11,736 (62 s,
24.5 GB held) where its cylinder's is 17,912 × 11,192 (52 s, 15 GB): a flat picture's canvas grows with the
tangent. The owner, 2026-12-23, shown both and what each takes: "I much prefer flat, but the memory budget is quite
significant. I would once again give the option to the user. Keep straight lines, more memory, more storage."; and
later that day, of which of the two is the rule: "I did choose flat as the default". So the server's own merge is
flat wherever this merge is, and the cylinder is a way of its own, `cylinder` (tonality-editor's branch
`flat-by-default`, its PEER S-53). For a few hours it was the other way round, a cylinder by default and a way
`straight` for the flat picture (its S-51, this file's P-52): no build of either side was released with that. The
server offers `cylinder` only where it would differ from its own merge: where this phone's `merge.json` decided a
flat picture 90° or more across or up. Of the six captures of "The same merge on the server", two are offered it:
the 44-frame one, and a pair of ultra-wide frames 105° up and down. Where the server's solve finds a capture narrow
enough to be flat by itself, the way ends with a sentence ("This server's own merge of it is flat without being
asked, its view narrow enough: on a cylinder it would save nothing.") and nothing is written.

**The server's own merge is another picture, not this one made finer.** Its frames are matched and placed again
(other framing, by a few pixels to a few tens), and its seams are hidden by a blend across
them in every band where this merge's are softened over a cell. On the 17-frame capture, where something moved
between frames, it first left a piece of it apart where this merge kept it whole: its seams then went by the
nearest frame. Since the same day they are cut around what moved by this merge's own cut ("Seams"; the server's
`Tonalité pano 2`, its S-46), and the piece is gone. Where the camera moved between frames it still has neither
this merge's place for where the camera stood nor its warps, so something near can step against something far at
a seam. Which to keep is the owner's call by eye, picture by picture, and each is there to compare: the reason they
are a choice and not a replacement. Of the three captures looked at, the owner's was the server's own (above).

**Checked, and not (2026-12-23).** On Linux: `PanoramasTests` reads the server's own examples
(`contract/server/panorama.json`, `panorama-ways.json`, `capabilities-panoramas.json`, `push-plan-panorama.json`),
holds what the phone sends to `contract/phone/push-plan-panorama.json` and `panorama-merge-way.json`, and sends a
package to a stand-in that keeps the server's rules (pieces at an offset, a file there already, a plan lost midway,
a file refused, the record last, a way asked for and stopped, no larger picture of a package not merged here). The server's side ran end to end with two real packages through its
Send page. **Not run:** the screen (`ServerPanoramas.swift` and its row in `ServerPhotos.swift` were written without
a Mac: not compiled), this phone against a real server, and a send over a phone's connection going to sleep
(the sends are plain requests while the screen is open, not a background session).

**A test of the screen (2026-12-23, later).** `ServerPanoramasCrawl` opens the page in the simulator against the
crawl's stand-in server, which now has the panoramas' routes (docs/CRAWL.md, "The stand-in server"): a package sent
and merged, and each way asked for, stopped, failing and opened. The routes were run on Linux with the phone's own
client before the test was written into the app; the test itself was written on Linux, and both of its tests passed
on the Mac the same day (the iPhone 17 Pro simulator, 59 s and 74 s, from the first run). So the screen has now been
compiled and walked in the simulator against a stand-in; what the paragraph above lists after it is still not run:
this phone against a real server, and a send over a phone's connection going to sleep.

## Looking around

The owner, 2026-12-24, of panoramas too wide to lie flat: "is it possible to visualize those images that are not flat in a way
that deforms them less?", then: "a crop mode that allows me to place a rectangle between the camera and the scene and crop the
outside non-destructively. The "rectangle" would have to arc in the same way as the projection, but closer to camera, so it keeps
lines straight once the crop area has been selected".

A cylinder or a sphere is a picture on the inside of one, with the camera at its middle. Laid flat on a screen it bends every
straight line that is not upright (or, on a cylinder, at eye level). The editor can stand where the camera stood instead: **Look
around**, a button on the photo, shows a flat view, up to 110° of it, of wherever the person turns to. A drag turns, a pinch looks
closer, a double tap goes between 75° and 35°, and every tool works in it. It is a way of seeing the photo and no part of its edit.
It is offered for a cylinder, a sphere, and a flat picture more than 100° across.

**The frame** (Crop, while looking around: *Place a frame*) is a pane of glass between the camera and the scene
(`Develop/Pane.swift`). What is seen through it is the photo from then on; nothing outside it is lost, and Reset or undo gives it all
back. It is a step of `Geometry` before the others, so the ordinary crop, Straighten, the keystone, the turns and the mirror go on
working on what it shows.

- **Its curve.** Through a flat pane every straight line stays straight, but it stretches its
  sides: three times as wide as its middle at 110° across, eight at 140°.
  Up to 110° across the frame is flat. From there to 190° it curves around the camera by itself, as the panorama does but nearer, as
  the Pannini projection does (Sharpless, Postle and German, "Pannini: A New Projection for Rendering Wide Angle Perspective Images",
  2010): uprights and lines toward its middle stay straight at any width, and level lines above and below eye level bow a
  little. No picture as wide as that keeps every line straight. The owner, 2026-12-24, on seeing both: "I think both
  should make it into the editor since they can both be a desired behaviour". So **Flat** and **Curved** are each a choice at any
  width (a flat frame ends at 140° across; asked of a wider one, it is narrowed to that), **Automatic**, which a new frame starts
  with, is what is described here, and **Arc** sets anything between. All of its curve is still gentler than a cylinder's: a cylinder
  bows every line but uprights and eye level.
- **Its curve up and down.** The owner, 2026-12-24: "The curvature should apply to the horizontal axis for cylindrical projections and
  to both axes for spherical projection". So before a cylinder (and a flat picture) the frame curves from side to side only, as above,
  and before a sphere as much up and down. The first is a cylinder around the camera drawn as seen from a little behind it; the second is
  the same of a sphere: flat at 0, and at 100 the stereographic projection, in which every small thing keeps its shape, so that what is
  round stays round out to the corners, and uprights away from the middle bow as level lines do. Such a frame covers up to 210° up and
  down too, where a flat one ends at 140°; Automatic goes by the longer of its two sides; and as it curves it stands upright up to 90°
  above or below level before it leans, not 50°.
- **Upright.** It stands upright, so that uprights stay parallel, for as long as its edges are within 50° of level, and leans by
  as little as it has to past that.
- **Sizing it.** An edge or a corner goes where the finger takes it, and the one across stays where it is in the scene. The
  handle in its middle moves it; a finger held at the canvas's edge turns the view on. It stops at the picture's edge and slides along
  it; on a panorama that goes all the way round there is no side to stop at. Proportions hold it to a shape.
- **Its pixels.** As many to a degree at its middle as the merge has, but never more in all than the merge, nor a side past the
  16,384 a texture holds. (An export of a merge wider than that, 17,610 for a whole turn, is now made at 16,384.)

The screen's decode of a panorama is the screen's size for all of it, of which a view shows a fifth: looking around, or with a frame,
it is decoded again larger, up to 8192 across on a phone with 12 GB of memory, 6144 with 8, else 4096. For finer than that there is
the loupe.

**What the editor has to know** is how the picture lies around the camera: its projection, and where its edges are in the projection's
units. A merge now writes that in its file, after the notes in ImageDescription ("lies around the camera as sphere, left −3.14…":
`PanoramaPlace`); the notes in `merge.json` are as they were. For a panorama merged before, it is worked out from the `merge.json` in the
shot's folder, found by the picture's name (`Merge.place`); one whose folder is gone is below.

**A panorama that does not say.** The owner, 2026-12-24: "can you figure out a way to offer that type of editing even for panoramas that
have already been merged and that don't have the original picture folder anymore? It could be a tag in the image metadata or a line in the
shot.json file?" The tag is in the file of every merge from now on; a line in `shot.json` goes with the folder. A picture merged already is
not written to: an edit is kept under what the file holds, and would be lost with the first byte changed. For those:

1. **Noted while the folder is there.** As the app starts, how every panorama merged on this phone lies is noted from its `merge.json`,
   in one small file of the app's own (`PanoramaPlaces.json`; Still's `PlaceBook`), by its picture's name and size. Deleting the folder
   later loses nothing.
2. **Kept with the frame.** A frame holds how the panorama it was placed in lies.
3. **Worked out from the picture** (`Develop/SurroundFinder.swift`), when it is first looked around in, for a merge whose notes say it is
   a panorama and any picture twice as wide as high (another app's, or the camera's own). A cylinder or a sphere bends the scene's
   straight lines, and only the right one, at the right width and with level at the right height, bends them back. The picture's long
   smooth edges are traced, and each guess is judged by how far, in the picture's pixels, each edge is from a plane through the
   camera. The lens named in the notes says the likely width (2815 pixels to a radian for the main one, 11,750 for the telephoto),
   unless the merge was made smaller to keep to 150 million pixels; sides that meet say a whole turn.
4. **Set by hand.** For these the crop tool has, while looking around, the panorama's projection, its width in degrees and its horizon,
   to be moved until straight things look straight; a frame follows. It is kept for the photo.

On the owner's five merges known to be round ones (three spheres, two cylinders; from the pictures alone, then compared): the projection
right in all five, at the size the editor looks at (1350 pixels across). Level was within 2 % of the picture's height. The width was
exact for the whole turn, and 3 % and 6 % off in the two others with more than 140 edges. Two are dark, with 22 and 24 edges: 1 % off,
and said to be guesses. That was on the merges' linear values, on Linux: the app gives it the picture as developed. A flat
picture's lines are straight whatever its width, so of one whose lens is not known the width is a guess too (100°), and said to be.

The shaders do in single precision what `Pane.Map` does in double: compiled as C++ on Linux and run beside it, within 0.00003 of the
picture's width on 720 points of all three projections (of those in the picture; a frame curved both ways too). On a real sphere all the way round (the owner's, drawn on Linux through the
same maps): a frame 100° across and one 170° across came out as described above. The shaders themselves, the editor's screen and
its gestures are written and parsed on Linux, and wait for the Mac.

Not yet: the server and the web have no frame, and are sent none (PEER.md, P-68); a server's photo is not looked around in; a
brush's size is measured on the picture, so far from the view's middle its mark is not a circle.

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
3. **Placing, with no motion**: by the details the photos share (`Stitch/Details.swift`; "Placed by the details they
   share" below), in whatever order they were taken and however each was held. A photo that shares none with the others
   is left out, and the app names it before the panorama opens (`Merge.Outcome.leftOut`).
4. Then as a panorama's frames, from the matches on (`Adjust`; the search by correlation, `Align.refine`, has nothing
   left to find): exposures matched, flat, cylinder or sphere, seams cut, one linear DNG with the
   camera named where all came from one (DNG's `Make`, `Model`), its notes saying how the photos were placed.

Two options, on the sheet (the owner's request, 2026-12-13):

- **Ignore each photo's rotation** (off unless chosen): each photo as its sensor read it, whatever its EXIF
  `Orientation` says, and the result shown the way most of the photos said (the first of them on a tie). Pointed up
  at trees or down at the ground, a phone can't tell which way it is held, and the way it says can turn between two
  photos of one panorama while the phone did not: the owner's 39 photos of trees overhead (13 December) were decoded
  upright, so half of them were turned a quarter against the rest, and placing searches rolls of ±4° only. One
  photo was found nowhere, several kept where they were put, and the merge came out in pieces. Placed by their
  details (2026-12-24), photos a quarter turned against each other are found all the same, and the option decides which
  way the result is shown. The test (`RenderTests`, `photosWhoseRotationTurnedMidwayArePlacedIgnoringIt`): four DNGs,
  the last two saying 6 (turned a quarter): all are placed, rotation ignored or not.
- **Smooth tones** (on unless turned off): after the gains, the fall-off and the colours, what is left of the photos'
  differences where they overlap (a phone's own tone curve and local adjustments in a HEIC or JPEG, a fall-off not of
  the form a r² + b r⁴, light that changed between photos in one part of the view more than another) is taken out by
  each photo's own smooth correction, for red, green and blue each: three 6 × 6 grids of log gains over the photo,
  bilinear between, fitted by least squares on the same places as the colours ("The merge", step 4), each grid point
  held to its neighbours and a little towards none, by its own photo's light, at most two stops either way
  (`Photometric.smoothed`, `Tones`: conjugate gradients, eight times over with the places far off the fit counting
  less). Until 2026-12-24 a place more than 0.5 apart in log was taken for something that moved and left out. The test: three
  frames, the middle one 0.5 brighter in log on its right than its left: where they overlap they differ by 0.085 on
  average with gains alone, 0.019 smoothed. A camera panorama is smoothed too; a shot of three cameras is not (its
  lenses' differences are fitted as fall-off). One grid for the luminance until 2026-12-24.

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
   photo gives way to a sharp one where the seam allows. That counts by the light there, l² / (l² + 0.01²) of the
   darker of the two photos (`Look.light`, method 4): in the dark what is fine is noise. What a photo was given beyond
   the reference's exposure is not counted as light there: it may be the sensor's gain, which brightens the noise too.
   Within an eighth of a frame of its ends, a photo's claim to more detail counts for less, by how near they are
   (`claimed`, method 5): the sensor's first and last rows have two to four times the noise of its middle ones. And a
   photo given more light than the other, whose light is lost where the other's is not, pays for the cell: 1 where all
   of it is lost and it was given twice as much or more, in proportion below (`lost`; nothing between photos of one
   exposure). Cells beside the laid photo alone, or this photo alone,
   pay the seam cost to leave them.
4. **Softened**: each cell's share of each photo, the mean over the cells one around it of those given to that photo
   (where it sees), up to four photos a cell; the render (`Stitcher.render`) takes a place from the photos the seams
   give it, bilinear between cells, and from the old blend only where they give it to none that sees it.

5. **Made to meet** (`Stitch/Meet.swift`; method 3, 2026-12-24; `Merge.panorama`'s and `Merge.photos`'s `meet`, on
   by default). The adjustment brings the frames together as wholes, and a phone turned at arm's length before
   things near and far leaves the two frames of a seam some pixels apart right where it runs ("Frames made to
   meet", below: ten pixels at the middle place of one capture's seams, thirty-three at one in ten). Whatever the seam
   cannot go around then shows twice, or broken across it. So the frames are compared where it counts. About every
   18 pixels along each seam, a patch of one frame (25 × 25 of the frames' own pixels) is looked for in the other
   up to 48 pixels away, both drawn through all the merge knows of them (turn, lens, where the camera stood, warp,
   exposure and colour): by their correlation about their own means, four times smaller over the whole search,
   then at full size about the best place, to a fraction of a pixel. A place counts by how well it is told: how
   much there is in the patch, how alike the two frames are there, how far ahead of the next best place it is (a
   fold among folds is left out); nothing is taken or left at a threshold outright, so that two machines a last
   digit apart do not differ by a whole place. A patch that is an edge alone says where it is across the edge and
   nothing of where along. Each of the two frames is asked for half of what is between them, on a warp of 29 × 29
   points (which holds the adjustment's 8 × 8 exactly): a membrane as smooth as its places allow and held a
   little to nothing, solved by conjugate gradients, five times over with the places far off the fit counting less
   (Cauchy's weight, 4 pixels its scale: a thing that moved, a patch found where it is not). Then the seams are
   measured again, three times in all. The seams' cells stay where they were cut, and are softened again for the
   frames as they now are (as whoever draws the merge from what it decided softens them). The idea is Lin, Jiang,
   Cheong, Do and Lu's ("SEAGULL: seam-guided local alignment for parallax-tolerant image stitching", ECCV 2016):
   align for the seam, not for the whole overlap.

   What it does not mend: a thing in front of something far (its edge sits elsewhere against what is behind it in
   each frame, and no smooth move of a frame serves both: the seam has to go around it, "Next"); frames the
   adjustment left further apart than the search looks; a scene with nothing to tell the frames by. What drifted
   between two frames (clouds, smoke) is brought together like anything else, and what stands near it moves a few
   pixels with it.

The tests (`StitchTests/SeamsTests`): a moved thing between two photos, blended, shows at 0.28 and 0.59 of its
strength in the two places; cut, at 0.00 and 1.00 (no ghost). Two photos overlapping, one shaken (a 9-pixel smear):
without the detail term, the sharp one is taken in about half the overlap (0.46, 0.54 the two ways round); with it,
about 0.8 (the seam runs near the sharp photo's edge). `StitchTests/MeetTests`: two frames whose pictures sit 3 to
8 pixels apart along their seam (5.4 at the middle place) meet to 0.0 (0.1 at nine in ten), each moved by part of
it; frames already together are not moved; a warp goes most of the way to its places at once, leaves the frame's
sides alone, and is moved by under half a pixel by one place that asks for something else altogether; a warp of
8 × 8 points read on 29 × 29 is the same warp.

### Placed by the details they share (2026-12-24)

Until now each photo was looked for beside the last three placed, by how alike they look as a whole (`Align.chain`),
and only if that failed among all of them. A panorama taken in rows, back and forth, breaks that: one photo of a plain
part, found nowhere, was put beside the one before, the next ones were placed against it, and what they saw was drawn
twice. The owner's merge of 45 photos did this, on the phone and again here.

`Stitch/Details.swift`, written from the papers (NOTICE):

- **The details**: the corners (Shi and Tomasi) of the log of each photo's luminance, spread over the photo, each
  described by the gradients around it, turned to the way most of them point (Lowe's descriptor, 128 numbers). All
  photos are read at one angle a pixel, at most 1000 pixels long, and at a half and a quarter of that for what was
  shaken. So nothing hangs on the exposure, the order or how the phone was held.
- **The pairs**: every photo against every other: a detail's nearest, both ways, and clearly nearer than the next one
  (0.8). The lens is known, so two details give the turn between two photos; the turn that most agree on, of 600 tried,
  is believed when more than 8 + 0.22 of the matched details both photos would see agree with it (Brown and Lowe's
  test).
- **The places**: from the photo that shares the most, outwards, each against all of its neighbours placed so far, then
  each again against all of them, 20 times over: a wrong pair is outvoted.

A photo that shares nothing is **left out** rather than looked for by how it looks as a whole. 28 photos of somewhere
else were put among those of the two sets below: by correlation one of them fitted somewhere at 0.78, better than two
photos of the set blurred until they shared no detail (0.65, 0.70). By details, none of the 28 was placed, and the
merges came out the same with them as without.

Only photos of which no two share a detail are still placed by `chain`.

Placed so, photos are within the reach of the matching (`Match.pair`), and refining them by correlation first changed
nothing (the 45: 14913 matches kept of 16147 and 1.31 px left with it, 14896 of 16124 and 1.31 px without), so it is
left out. On a Linux machine of 24 threads, the photos at a quarter of their size:

| | Placed | Placing and aligning | Unseen |
|---|---|---|---|
| 45 photos in rows, before | 44, some in the wrong place | 45.6 s | 25.3 % |
| after | all 45 | 1.1 s | 15.9 % |
| `pano-trees`, 39 photos, as their sensor read them, before | 38, some in the wrong place | 31.8 s | 70.4 % |
| after | all 39 | 0.9 s | 28.4 % |

The tests (`StitchTests/DetailsTests`): two rows of four in no order, exposed over three stops, one turned a quarter,
each placed within 0.2°, and one of elsewhere left out; a merge with a photo of elsewhere is the merge without it, and
names it. Not run on a phone yet.

### Placing photos read large (fixed 2026-12-13)

(How `Align.chain` was mended; since 2026-12-24 photos are placed by their details, above, and `chain` is what is left
when they share none.)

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

- **Parallax**: frames are merged as if taken from one point, or from places before one surface when a turn alone
  leaves them apart ("Where the camera stood"), and what that leaves is taken up by each frame's warp
  (at most 1.5 % of its short side), then by the seams, then by the frames made to meet where the seams run
  ("Seams", step 5: up to 48 pixels). Things at several distances have no one surface ("On
  real captures"). A thing much nearer than what is behind it still steps where a seam crosses its edge: turn the
  phone about its lens, not the wrist. For three cameras the lenses are a centimetre or
  two apart: things nearer than a few metres step at the seams. The depth could place them; later.
- **No depth in the survey**: ARKit cannot run with the capture ("What the research says"), so the plan knows how
  far things are only from where the lens focused. A survey with ARKit before the camera opens would measure the
  parallax to expect; the plan already takes it (`near`, `far`).
- **The rolling shutter**: a frame's rows are read one after the other, and a phone still turning bends it by a
  fraction of a pixel at the gate's speed. Not modelled: the warp takes what it can.
- **Memory**: frames are developed one at a time and kept as 16-bit codes (6 bytes a pixel: 77 MB for 12.8 million
  pixels); past 120 million pixels in all (more than nine main frames) they are kept in files mapped into memory,
  which the system can put away and bring back, and the merge is written band by band. The develop of one frame
  needs its half floats (about 100 MB) and the ingest's working pictures besides, let go before the next. While
  taking, at most two directions' bursts wait to be merged, four where the phone has the room.
- **Movement** between frames (people, water, leaves): within a direction's burst, what moved is taken from one
  frame; between directions, cut around where the photos agree ("Seams"); where they disagree everywhere (a whole
  tree swaying across the overlap), the cut takes the cheapest path through it and a branch can still step at the
  seam. Within one photo, a shaken photo stays shaken where no other sees it.
- **Twelve million sensels a frame**: the sensor's full count comes only as ProRAW. The panorama's resolution comes
  from the lens chosen and the number of frames instead.

## Next

- A build in Xcode and a panorama on the phone: what the first build stops on, then the measurements "Checked, and
  not" lists.
- The server's merge of the same package (tonality-editor, `crates/merge`), and Send to server for a panorama's
  folder.
- A survey with ARKit's depth before the camera opens, for the parallax.
- The seams' costs on gradients as well as luminance (a cut should cross an edge the frames disagree on, not run
  along it: "On real captures"), and a multi-band blend across them. And the seams told what the frames could not
  be made to meet on ("Seams", step 5: an edge in front of something far), to go around it.
- A real package of the new capture through the merge: the burst merge and the survey's held exposure on a sensor.
- Depth for a scene at several distances: where the camera stood before one surface is as far as the pictures
  alone go.
- Depth for parallax on three-camera shots.
