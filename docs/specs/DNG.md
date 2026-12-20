# DNG

*Tonalité for iPhone. A format's file in `docs/specs/` (README.md there). DNG is a public specification, so this page
holds no description of the format: the implementation reads Adobe's Digital Negative (DNG) Specification 1.7.1.0,
TIFF 6.0, ISO 12234-2 (TIFF/EP) and ITU-T T.81 directly, and cites their sections beside each field
(`Packages/TonaliteKit/Sources/RawDecode/Unpack/`). What is here: what the phone reads of a DNG today, and the
questions the documents leave open.*

## What the phone unpacks (2026-12-20)

A DNG whose raw image (NewSubFileType 0) is a colour filter array (PhotometricInterpretation 32803) of red, green
and blue in a 2 × 2 repeat, 8 to 16 bits a sample, in strips or tiles, uncompressed (Compression 1: 16 bits in the
file's byte order, other depths packed most significant bit first) or lossless JPEG (Compression 7: T.81's lossless
mode, one scan, any of the seven predictors, restart intervals of whole lines), with ColorMatrix1 (and 2) under a
calibration illuminant the server knows and an AsShotNeutral. Read and applied: LinearizationTable, ActiveArea,
BlackLevelRepeatDim, BlackLevel, BlackLevelDeltaH and DeltaV, WhiteLevel, DefaultCropOrigin and Size, Orientation,
CameraCalibration1 and 2, AnalogBalance.

Not read: linear raw images (34892: ProRAW, merges), Deflate (8), lossy JPEG (34892) and JPEG XL (52546) mosaics,
filter arrays of other colours or layouts (CFALayout other than 1, CFAPlaneColor other than red, green, blue),
a 6 × 6 repeat on the GPU, AsShotWhiteXY in place of AsShotNeutral, OpcodeList1, 2 and 3, the embedded camera
profile (the server reads that one itself, for `cameraProfile: "file"`). Such a file stays on Core Image.

## Open questions

Each is a question about what the server's mosaic holds for such a file, since "as the server decodes it" is the
aim; the specification answers what the file means. The oracle's dumps (docs/CLEAN-ROOM.md) answer them.

1. **WhiteLevel.** The phone takes the DNG's WhiteLevel as the mosaic's white. Is the server's white (LibRaw's
   `maximum`) that number for every DNG?
2. **LinearizationTable.** The phone applies it to the stored samples before anything else (chapter 5). Does the
   server's mosaic hold the samples after the table, or before it?
3. **An ActiveArea with an odd corner.** The phone's visible area is the ActiveArea exactly. The server's shim says
   LibRaw may make an odd margin even. When it does, the two mosaics are one sensel apart and the crop with them.
4. **Where the CFAPattern starts.** The phone reads the pattern from the ActiveArea's corner (as BlackLevel's repeat
   is defined, chapter 4). The files at hand have their ActiveArea at the image's corner, where it makes no
   difference. Which does the specification mean for a corner that is odd, and what does the server's mosaic show?
5. **AsShotNeutral to multipliers.** The phone takes the reciprocal of each neutral, in single precision, green at
   1. Are the server's as-shot multipliers (LibRaw's `cam_mul`) those numbers, to the last bit?
6. **Mirrored orientations** (TIFF Orientation 2, 4, 5, 7). The phone maps them as the server maps a developed
   file's (`flip_from_orientation`). Does LibRaw's `flip` say the same for a DNG?
7. **Opcode lists.** A phone's own Bayer DNG carries a gain map (OpcodeList2: lens shading). Does the server's
   mosaic have it applied? The phone applies none.
8. **CameraCalibration and its signature.** The phone applies CameraCalibration1 and 2 whenever present, as the
   server's colour code does with what LibRaw read. Does LibRaw hand them over when CameraCalibrationSignature and
   ProfileCalibrationSignature differ (chapter 6 says they then don't apply)?
