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
- `<yyyyMMdd-HHmmss>-ultraWide.dng`, `…-telephoto.dng`: with Three cameras, the other cameras' frames of the same
  moment. The telephoto's is the detailed centre, the ultra wide's the context around it.
- `shot.json` (`Still/Shot.swift`): when, how the frames were matched in time (`single`, `synchronised` when every
  frame is within a millisecond of the main camera's, else `nearest`), and for each camera its frame's size and time,
  exposure, ISO, lens position, focal length, its intrinsic matrix for the frame, and where it sits against the main
  camera (`fromMain`, `AVCaptureDevice.extrinsicMatrix`: rotation, then translation in millimetres); the depth's size,
  time, its camera's intrinsics and their reference size; and notes: what the phone could not do, and why, and its
  thermal state.

## The DNG

Written by `Still/MosaicDNG.swift` and `Still/TIFF.swift`, plain Swift, tested on Linux. Its layout follows
Tonalité's own linear DNG writer (tonality-editor's `crates/raw/src/dng_write.rs`) and the DNG 1.7 specification:

- IFD 0 is a small RGB preview (8-bit sRGB, 512 pixels on its long side), the colour tags for the whole file
  (`ColorMatrix1` = the inverse of the frame's own camera → XYZ (D65) matrix, `ProResRAW_ColorMatrix`;
  `CalibrationIlluminant1` D65; `AsShotNeutral` 1, 1, 1, as the frames come white-balanced; `BaselineExposure` =
  log₂ of the frame's gain, what the camera would multiply by for a normal exposure) and the orientation the phone
  was held in.
- Sub-IFD 1: the mosaic, 16-bit, uncompressed, CFA BGGR, `BlackLevel` and `WhiteLevel` as the frame says.
- Sub-IFD 2 (the main camera's only): the depth map, 16-bit, `NewSubfileType` 8, `PhotometricInterpretation` Depth,
  linear, metres, `DepthNear` and `DepthFar` its nearest and furthest, measured along the optical axis.

Core Image's `CIRAWFilter` reads it (the tests decode a neutral grey and check it stays neutral), so it opens in the
editor as any RAW does.

## The camera

`Capture/StillCamera.swift`. Each camera runs its largest 'btp2' format, the same frames a take records, at the
highest rate up to 30 they all hold; where the phone says three cameras cost too much (`hardwareCost`,
`systemPressureCost`), a lower rate, then smaller formats for the ultra wide and telephoto, then the main camera alone,
with a note. The shutter keeps the first frame each camera gives after it is pressed.

The depth, the first way the phone allows:

1. **Through the LiDAR camera**: where the LiDAR camera gives 'btp2' frames itself, it is the main camera, and frames
   and depth come from one camera at once.
2. **Beside**: the LiDAR camera runs beside the cameras in the same session.
3. **Just after**: the LiDAR camera alone, the cameras' session stopped for it, a second or so after the frames
   (the scanner's fourth map is kept: the first are thin). For a still scene, the same depth.

Which way each phone allows is what the first shots on the owner's iPhone will tell: the notes in `shot.json` say
what was asked, what ran and why. The recorder found that the LiDAR camera sees through the main camera's lens
(Recorder.swift, `lidarPlan`), so the third is expected with the main camera.

The simulator has no camera: its shutter writes a made-up chart (`Still/TestChart.swift`: colour patches and a grey
ramp, mosaicked as the phone's sensor is, the ultra wide's twice as wide and the telephoto's three times closer, a depth
slope), so that dev/crawl takes a shot and opens it in the editor.

## The screen

`App/Tonalite/PhotoCamera.swift`. The picture, Three cameras and Depth (a chip lit is on; tapped again, off), the
shutter, the last shot (tapped, its main DNG opens in the editor) and Video. A tap on the picture focuses and
exposes there.

## Next

- **The first shots on the iPhone**, with the owner's go-ahead: which depth way, the formats and their cost, the
  frames' spread in time, and the DNG in the editor against the same scene from the Camera app.
- **The centre and its context**: the telephoto's frame placed in the ultra wide's with the intrinsics and `fromMain`,
  then refined on the pictures themselves; a later step, in Tonalité's engine.
- **Sending shots** to the paired server: the footage intake files into the videos folder; photos belong in the
  server's photos folder. Where they go is the owner's call, with tonality-editor (docs/ONE-SERVER.md).
- **The shader comparison** (docs/ONE-APP.md, step 5b) on these DNGs: full-sensor frames, high resolution. The
  plan: docs/SHADER-COMPARISON.md.
