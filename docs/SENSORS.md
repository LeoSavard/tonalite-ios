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

What only the phone can say, and `cameras.json` will: whether the front camera offers 'btp2' at all, at which sizes
and rates; whether smart framing is offered on those formats; its Bayer pattern (the first frame's `sensor` event).
