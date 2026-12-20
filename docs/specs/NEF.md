# NEF (Nikon)

*Tonalité for iPhone. A format's file in `docs/specs/` (README.md there). Nikon publishes no specification of NEF.
This page holds what the owner's own files show (203 files of a Nikon D5, firmware 1.50, read with a TIFF directory
dump of the implementation side's own), what public standards say of the container, and the questions those leave
open. Nothing here comes from another decoder's code. The specification side answers the open questions; the
implementation side then writes the unpacker from this page.*

## What the files show (Nikon D5, 2026-12-20)

- **The container is a TIFF** (little-endian, "II", 42), laid out as TIFF/EP (ISO 12234-2) lays out a RAW file:
  IFD 0 is a small RGB thumbnail (NewSubFileType 1, 160 × 120, uncompressed) and carries Make ("NIKON CORPORATION"),
  Model ("NIKON D5"), Orientation (274; 1 or 8 in these files), the EXIF directory (34665) and three SubIFDs (330).
- **SubIFDs 0 and 2 are JPEG previews** (NewSubFileType 1, Compression 6, JPEGInterchangeFormat 513 and its length
  514).
- **SubIFD 1 is the raw image**: NewSubFileType 0, 5584 × 3728, PhotometricInterpretation 32803 (colour filter
  array), SamplesPerPixel 1, CFARepeatPatternDim 2 2, CFAPattern 0 1 1 2 (red, green / green, blue), one strip
  (RowsPerStrip 3728).
- **In all 203 files the raw image is uncompressed** (Compression 1) with BitsPerSample 14, and the strip is
  41,634,304 bytes: 5584 × 3728 × 2. Each sample is a 16-bit little-endian word holding the 14-bit value in its low
  bits. TIFF 6.0 would pack 14-bit samples; these are not packed, which the strip's length shows.
- **Checked against the same shot's DNG.** `_D5N8587.NEF` read so (the strip as 20,817,152 little-endian words)
  equals, sample for sample, the mosaic of Lightroom's DNG of that shot (lossless JPEG tiles, unpacked by
  `RawDecode/Unpack/DNG.swift`): lowest 374, highest 16383. So the mosaic of an uncompressed D5 NEF is known.
- That DNG states, for the same samples: BlackLevel 400 (each of the four), WhiteLevel 15520, DefaultCrop 8, 8,
  5568 × 3712, ColorMatrix2 (D65) 0.9200 −0.3522 −0.0992 / −0.5755 1.3803 0.2117 / −0.0753 0.1486 0.6338. These are
  Adobe's numbers for the camera, in the owner's own file. The server's metadata for a D5 NEF shows that same matrix
  as its one calibration (at 6504 K) and a picture of 5584 × 3728 (no crop).
- The server's metadata for one D5 NEF gives as-shot multipliers 2.0966796875, 1, 1.64111328125 (4294/2048 and
  3361/2048): the camera's own white balance, which is not in any TIFF or EXIF standard tag of the file.

## Open questions

1. **The black and white levels the server uses for a D5 NEF** (LibRaw's per-colour black and `maximum`): 400 and
   15520 as Adobe's DNG says, or other numbers? Where in the file are they, if they are in the file (the
   MakerNote, EXIF tag 37500)? The oracle's dump of one D5 NEF answers the first half.
2. **The as-shot white balance**: which MakerNote entry holds the red and blue multipliers, in what form (the
   numbers above look like 4294/2048 and 3361/2048, or ratios of two 16-bit values), and is that entry stored in
   the clear in a D5's files? A public description of the MakerNote's layout is needed (Nikon's own documents, or a
   published tag table that is not a decoder's code).
3. **The camera's matrix.** The server takes LibRaw's matrix for the model. For the D5 it equals the ColorMatrix2 of
   Adobe's DNG of the same camera. Which source may the phone carry: the owner's decision (see the report of
   2026-12-20).
4. **The visible area.** The server's picture of a D5 NEF is 5584 × 3728. Is the whole raw image LibRaw's visible
   area for this camera (no margins)? The oracle's dump answers.
5. **Compressed NEFs** (the camera's "lossless compressed" and "compressed" settings: Compression 34713 in files of
   other cameras at hand): the scheme, its linearisation curve and where the curve is stored. None of the owner's
   files use it; not needed for the D5 as the owner shoots it.
6. **12-bit and small/medium RAW sizes** of the same camera: not among the owner's files.
7. **Other Nikon bodies**: whether the container is the same (the raw image in a SubIFD, its tags) and what differs.
