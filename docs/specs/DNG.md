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

**What the dumps of 2026-12-20 say** (LibRaw 0.21.2 on three of the owner's Lightroom DNGs of a Nikon D5;
docs/TESTING.md, "The oracle's answers"). The three files are alike in what the questions turn on (no
LinearizationTable, an ActiveArea that is the whole image, upright or a quarter turn, no opcode list in the raw IFD,
identity CameraCalibrations with equal signatures), so they answer little: each question says what they show and
whether it stays open. The sample-by-sample comparison could not be run in the room (the `mosaic.pgm` files could
not be opened there): the questions that need the samples are marked.

1. **WhiteLevel.** The phone takes the DNG's WhiteLevel as the mosaic's white. Is the server's white (LibRaw's
   `maximum`) that number for every DNG?
   *The dumps:* `raw-identify -v` has no line for `maximum`. Its "Highlight linearity limits" are 15520 four times
   in all three files, the files' WhiteLevel. Consistent, not an answer. **Still open**: the oracle needs to print
   `maximum`.
2. **LinearizationTable.** The phone applies it to the stored samples before anything else (chapter 5). Does the
   server's mosaic hold the samples after the table, or before it?
   *The dumps:* none of the three files has a LinearizationTable. **Still open**: a DNG with one is needed (a
   camera's own DNG, or a converter's of a compressed NEF), and the samples.
3. **An ActiveArea with an odd corner.** The phone's visible area is the ActiveArea exactly. The server's shim says
   LibRaw may make an odd margin even. When it does, the two mosaics are one sensel apart and the crop with them.
   *The dumps:* all three have ActiveArea 0, 0, 3728, 5584, and LibRaw reports margins of 0 and an image of
   5584 × 3728: the phone's size. **Still open** for a corner that is not the image's.
4. **Where the CFAPattern starts.** The phone reads the pattern from the ActiveArea's corner (as BlackLevel's repeat
   is defined, chapter 4). The files at hand have their ActiveArea at the image's corner, where it makes no
   difference. Which does the specification mean for a corner that is odd, and what does the server's mosaic show?
   *The specification:* answered. DNG 1.7.1, chapter 3, "PhotometricInterpretation": "The origin of the repeating
   CFA pattern is the top-left corner of the ActiveArea rectangle", which is what the phone does. *The dumps:* the
   pattern is RGGB in all three, as the phone reads it. What the server's mosaic shows for an odd corner is
   **still open**, with question 3.
5. **AsShotNeutral to multipliers.** The phone takes the reciprocal of each neutral, in single precision, green at
   1. Are the server's as-shot multipliers (LibRaw's `cam_mul`) those numbers, to the last bit?
   *The dumps:* the "As shot" coefficients equal the phone's in all three files to the six digits printed (1.36035
   and 2.04443; 1.72656 and 1.89258; 1.63184 and 2.06104). **Answered to six digits; the last bit still open**: it
   needs the numbers in full (the server's metadata prints them). The fourth coefficient is printed as 0 for a DNG
   and as 1 for the same shot's NEF: the phone has no fourth multiplier, and what the server makes of a 0 there is
   the server's to say.
6. **Mirrored orientations** (TIFF Orientation 2, 4, 5, 7). The phone maps them as the server maps a developed
   file's (`flip_from_orientation`). Does LibRaw's `flip` say the same for a DNG?
   *The dumps:* Orientation 8 is flip 5 (two files) and Orientation 1 is flip 0 (one), as the phone has them. None
   is mirrored. **Still open** for 2, 4, 5 and 7 (and unseen: 3 and 6).
7. **Opcode lists.** A phone's own Bayer DNG carries a gain map (OpcodeList2: lens shading). Does the server's
   mosaic have it applied? The phone applies none.
   *The dumps:* the raw IFDs of the three files have no opcode list (their previews have an OpcodeList2, which is
   not the mosaic's). **Still open**: a phone's own Bayer DNG is needed, and the samples.
8. **CameraCalibration and its signature.** The phone applies CameraCalibration1 and 2 whenever present, as the
   server's colour code does with what LibRaw read. Does LibRaw hand them over when CameraCalibrationSignature and
   ProfileCalibrationSignature differ (chapter 6 says they then don't apply)?
   *The dumps:* in all three both signatures are "com.adobe" and both calibrations are the identity, which LibRaw
   prints as such. **Still open**: a DNG whose signatures differ is needed.

**What agreed, beyond the questions**, in all three files: the image's size, the black level (400 for each sensel of
the 2 × 2 repeat), the crop (LibRaw's "Raw inset": 5568 × 3712 at 8, 8, the DNG's DefaultCrop), ColorMatrix1 and 2
with their illuminants (A and D65) to the four decimals printed. **Not checked**: the samples (above).
