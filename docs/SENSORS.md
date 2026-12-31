# Sensors: one layout at the door

The camera's own frames ('btp2') come with a Bayer pattern, `ProResRAW_BayerPattern`, numbered as CoreVideo numbers
them (`kCVVersatileBayer_BayerPattern_…`): 0 RGGB, 1 GRBG, 2 GBRG, 3 BGGR. On an iPhone 17 Pro the main camera gives 3,
the ultra wide and the telephoto 0 (measured, docs/PHOTO-MODE.md). Another phone, or the front camera, may give any.

## Stills

A still keeps the sensor's pattern: its DNG says it (`ShotWriter.pattern`, all four), and the photo ingest finds the
phase from the DNG as it does for any camera's file. Nothing else to do.

## Video

The video's kernels are Tonalité's WGSL, translated; they, the take's mosaic and the server that develops it know one
layout, BGGR. So a video frame is described as BGGR as it comes in (`Btp2Frame.readAsBGGR`, applied by the
initialiser unless `stills`), and nothing after that knows what the sensor was:

| The sensor's | Its block | Read from | Red and blue |
| --- | --- | --- | --- |
| 3 BGGR | B G / G R | the first row | as they are |
| 0 RGGB | R G / G B | the first row | changed over |
| 1 GRBG | G R / B G | the second row | as they are |
| 2 GBRG | G B / R G | the second row | changed over |

- **Changed over**: the kernel's "red" sensels are the sensor's blue and the other way round, so the frame's matrix
  takes its first and third columns in that order. Exact: the kernels treat the two alike until the matrix, and a
  take's `grey.json` is by place in the block, not by name.
- **The second row**: the first row and the last are left out (the height stays even), `Btp2Frame.firstRow` says so,
  and whoever hands the buffer to a kernel starts there (`Recorder.wordsTexture`, `StillMonitor.words`,
  `take-develop`). Such a frame is copied to a texture rather than bound from its surface: a few milliseconds a frame
  on a sensor nobody has yet.
- The take's `mosaic.json` says pattern 3 and carries the matrix as read, so the phone's develop and the server's need
  no change. The run's events say what the sensor was (`sensor`), and `Btp2Frame.sensorPattern` keeps it.
- A number that is none of the four is refused, and the camera's screen says why (`frameRefused` in the events).

Checked by `LensOrderTests` (each of the four, sensel by sensel) on the Mac. On the phone: the telephoto and the ultra
wide in video, which were refused until 2026-12-27. Patterns 1 and 2 have no camera to try them on.

`cameras.json`, written beside each camera run (`CameraFacts`), lists every camera of the phone, back and front, and
each format: size, pixel format, rates, Center Stage, smart framing, aspect ratios. It is what to read first on a phone
we have not held.

## Slow rates (2026-12-29)

A take may be of 1 to 10 frames a second. Until 29 December the camera itself was run at that rate. On the owner's iPhone 17 Pro, from
three problem reports of builds 20 and 21:

- **A change of exposure shows about five frames after it is asked**, at any rate: at 1 frame a second 5.2, 5.1, 5.5 and 5.2 s for four
  changes of the shutter, with other changes asked meanwhile; at 30, under two tenths.
- **An exposure held by hand as the camera opens was never taken at 1 frame a second** (three openings, 14 to 22 s each, main lens and
  telephoto), asked 24 times a second or once in four; at 2 it was after 5 s, at 4 after 3.5, at 30 after 1.7. With the camera opened at
  its own exposure and its frames coming, the same settings were taken. Why is not known.
- The picture on the screen is a frame a second.

So the camera of a take under 12 frames a second is run at the least whole multiple of the take's rate from 24 up (1 at 24, 5 at 25, 10
at 30), or as fast as a longer shutter lets it (1/8 s: 8; 180° at 1 frame a second, half a second: 2), and the take keeps the frame
nearest each of its steps (`SlowRate`, `FramePicker`). The camera's own exposure may still take as long as the take's frame, as in the
dark. A hand's exposure is asked once frames come. The picture, the waveform and the controls are at the camera's rate, between takes and
during one. `SlowRateTests` hold the rates and the picking; **none of it has been tried on a phone.** The sensor runs more than it did:
a long take of 1 frame a second costs what standby does.

## The front camera: open gate with the framing kept for later (research, 2026-12-27)

The question: record the front camera's whole sensor, and keep the path Center Stage would have taken, to turn on or
off when editing. From the iOS 26.5 SDK's headers:

- **Center Stage** (`AVCaptureDevice.isCenterStageEnabled`, `isCenterStageActive`, `Format.isCenterStageSupported`)
  crops and pans inside the system: the frames arrive already framed. Nothing says where its window is. What an app
  may set is the area it may use (`centerStageRectOfInterest`), not read where it went. It is tied to particular
  formats and stops with depth. So its own path cannot be recorded, with or without it applied.
- **Smart framing** (iOS 26, `AVCaptureDevice.smartFramingMonitor`, on an ultra wide camera with dynamic aspect
  ratios) only *recommends*: an aspect ratio and a zoom factor (`AVCaptureFraming`), which the app may apply or not.
  Recommendations can be written down without being applied. But it is upright or sideways and a zoom, not a window
  that follows a person; and it speaks only on formats where `isSmartFramingSupported`.
- **Our own path**: keep the whole frame, and beside the take write where the people are, frame by frame (faces and
  bodies: `AVCaptureMetadataOutput`'s face and human body objects, or Vision on the monitor's small picture). The
  editor then makes the window from that: on or off, tighter or wider, slower or quicker, after the fact. It is not
  Apple's path, but it is the same idea with every choice left open, and it works on the back cameras too.

What the phone said (its `cameras.json`, an iPhone 17 Pro on iOS 26, 2026-12-27):

- The front **ultra wide** camera gives 'btp2': 4224 × 3024 and, standing, 3024 × 4224 (and 4224 × 2240 / 2240 × 4224),
  at 30 and 60 frames a second. The front "wide" camera and the TrueDepth camera give none.
- That is not the whole square sensor: 4032 × 4032 exists only as processed video (420v/420f) at 30 frames a second,
  and it is the only format with smart framing (4:3 and 3:4, zoom 1 and 1.59).
- No 'btp2' format has Center Stage or smart framing. So Apple's framing cannot ride beside the sensor's frames: the
  path is ours.

## The front camera in the app (2026-12-28, first cut)

`CaptureCamera.front` is that ultra wide camera. It stands last in both lens rows, under Apple's glyph for the camera
turned round. Video records its lying 4224 × 3024 frames, as every other camera's are, turned as the phone is held; the
screen's picture is mirrored, the movie is not. No LiDAR on that side, no light, no flash. Photo: one lens, no depth.

**Its frames are not of its format's shape (found 2026-12-28, from a report of v0.2.8b).** That first cut started in
neither camera: with the 4224 × 3024 format active the frames came 3024 × 4224, in rows of 4608 bytes (3024 sensels
fill 4536), Bayer pattern 0, and `Btp2Frame` refused rows longer than their sensels. Why they come standing is not
known. The sensor is square (its processed formats go to 4032 × 4032, 84° across, and are cut to a "dynamic aspect
ratio" the app may choose, iOS 26), but by the report's `cameras.json` its 'btp2' formats offer no such choice, and
none is square: 'btp2' is 4224 × 3024 or 3024 × 4224 (and × 2240), 75.8° across the 4224, so a part of the square.
Now: a frame with padded rows is read (the texture is `wordsPerRow` wide; every reader already took its rows from
their start); a camera that does offer a ratio is asked for its format's (`askForFramesOfItsFormat`,
Capture/FrameShape.swift); and the first frame's facts are said in the run's notes (`frameFacts`: its size, the format
then active, the angle iOS says makes it level, the connection's angle and mirroring, Center Stage). Not yet seen on
the phone: which way up the picture is, and that its colours are right.

**Its frames stand, upright (the owner's reports of v0.2.8c, 2026-12-28).** The first frame's facts: 3024 × 4224 with
the 4224 × 3024 format active, no ratio offered, the connection takes no angle but 0, and iOS's own answer for a level
picture is 0° with the phone upright, where every back camera's is 90°. So this camera's frames are already upright
when the phone is: nothing turns them, and a take's or a photo's turn (asked of iOS, as before) is right as it was.
What was wrong on the screen: the video camera turned them a quarter as it does lying frames (now a quarter less,
`framesStand`), and the photo camera fitted them in a lying box (now the box is the frames' own shape, from the colour
layer). Two more from the same reports: the photo camera's colour picture stayed covered while the scene was nearly
black (now shown after a second of such frames); and the video camera, opened from the photo camera on the same lens,
waited 9.0 s each time before its controls were set (now it waits for the photo camera's session to have stopped,
Capture/CameraHandover.swift, 3 s at most, and says how long). Not yet seen on the phone: any of these fixes.

**Its first opening after each start failed in the photo camera (found 2026-12-30, from the owner's report of 22:12).** iOS
raised "ProRes Raw format only supports rotation angle of 0" as the session took the 'btp2' format: the connection had an
angle of its own by then, which only the video camera put at 0. In four starts of the app in the diaries the front lens's first
photo opening gave nothing (only the last of them names this reason: the app could not say it before); later ones worked, most
likely because the camera had kept the format from the try that failed. Now
the angle is put at 0 as the output is added and again before the format is taken (`StillCamera.asRead`, which says in the
diary what it was), and what the framework raises there gets one second try. A camera that does not open also lets go of its
`CameraHandover.Hold`: until then each camera opened after it waited the 3 s out. Not yet seen on the phone.

## Where the people are: `people.csv` (2026-12-28)

The first half of our own framing path. Beside a take, `PeopleLog` (Capture/People.swift) writes what the camera's own
detector finds while it records (`AVCaptureMetadataOutput`: faces, bodies, whole bodies, cats and dogs), each with its
box in the sensor's frame and the detector's number for it. A time with nobody has a row saying so. The run's events
say which kinds the detector offers on these frames (`people`); the take's `stats.json` counts the rows.
The second half is the editor's: the clip's page makes a window that follows them, on or off after the fact
(docs/VIDEO-EDITOR.md, "Framed on its people").

