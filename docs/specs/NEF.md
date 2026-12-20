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
- **The MakerNote** (Exif tag 37500, whose content Exif leaves to the maker). What is known of it is in
  `specs/nikon-makernote.md` (the specification side's, from the public tag lists of Exiv2 and ExifTool, each fact
  checked there against the oracle on the owner's two files). Read by the phone (2026-12-20,
  `RawDecode/Unpack/NEF.swift`): its container ("Nikon\0", four bytes, then a TIFF header its offsets count from);
  entry 0x000c, four RATIONALs, the as-shot red and blue levels then 1 and 1 (`_D5N8587`: 1.6318359375 and
  2.06103515625; `_D5N8479`: 1.3603515625 and 2.04443359375; each a whole number of 2048ths); entry 0x003d, four SHORTs, the black level (400 four times in both).
- **Seen in the MakerNote and not used** (`raw-unpack directories`, both files): entry 0x0045, four SHORTs, 8 8 5568
  3712, which are the numbers of the same shot's DNG's DefaultCropOrigin and DefaultCropSize and of the oracle's "Raw
  inset" line; entry 0x001b, seven SHORTs, 11 5584 3728 5584 3728 0 0. Neither tag list at hand names 0x0045.
- **The oracle (LibRaw 0.21.2 as a program, 2026-12-20) on the two NEFs**: image size 5584 × 3728 with no margins,
  flip 5 (Orientation 8), pattern RGGB, black 400, as-shot coefficients equal to entry 0x000c, and an XYZ to camera
  matrix equal to the DNG's ColorMatrix2 to the four decimals printed (docs/TESTING.md, "The oracle's answers").

## What the phone reads (2026-12-20)

An uncompressed 14-bit NEF laid out as above, of a camera that has an entry (`Resources/Cameras/Nikon/D5.json`, `RawDecode/Unpack/CameraEntry.swift`:
today the D5, from the owner's three Lightroom DNGs and Adobe DNG Converter's of one of the shots). From the file: the samples, the pattern, the orientation, the
black level (0x003d), the as-shot white balance (0x000c). From the entry: the white level and the matrix under D65,
used alone at 6504 K as the server uses LibRaw's for a file that is not a DNG. No crop: the whole raw image, as the
server's picture of a NEF is. Anything else (below) is refused and stays on Apple's decode.

## Open questions

1. **The white level the server uses for a D5 NEF** (LibRaw's `maximum`). The black level is answered: 400, in
   MakerNote 0x003d, and the oracle says 400. For the white, `raw-identify -v` prints no `maximum` for a NEF; it prints
   "Highlight linearity limits: 15311" four times (for the DNG of the same shot that line says 15520, the DNG's
   WhiteLevel). The phone takes the entry's 15520 (the owner's decision of 2026-12-20). If the server's `maximum` for
   the NEF is another number, the two normalise apart (the divisor is white − black, and the clip level is a fraction
   of it): the oracle needs to print `maximum` (the server's own metadata of the file has it), and the owner to
   decide which the phone follows. **Still open.**
   Also open: which of 0x003d's four levels belongs to which sensel of the repeat. All four are equal in the owner's
   files, so nothing shows the order; the phone refuses a NEF whose four differ.
2. **The as-shot white balance**: answered. MakerNote 0x000c (`specs/nikon-makernote.md`), stored in the clear in a
   D5's files, equal to the oracle's "As shot" coefficients in both files. Entry 0x0097 is not used.
3. **The camera's matrix**: decided by the owner (2026-12-20): the camera's entry, from Adobe's DNGs of its
   files; the D65 matrix alone. The oracle's "XYZ->CamRGB matrix" for both NEFs equals the entry's ColorMatrix2.
   Since the second run of the same day LibRaw's mosaic of each NEF is also known to be the phone's, sample for
   sample.
4. **The visible area**: answered for the oracle, open for the server. LibRaw's image of both NEFs is the whole raw
   image, 5584 × 3728, margins 0. Its output also has "Raw inset, width x height: 5568 x 3712 left: 8 top: 8", the
   DNG's default crop (and MakerNote 0x0045's numbers). The server's picture of a D5 NEF was seen at 5584 × 3728
   ("What the files show"), so the phone crops nothing; its NEF picture is then 16 pixels wider and taller than the
   same shot's DNG's. Whether the server should take the inset for a NEF is the server's and the owner's to say
   (docs/PEER.md, P-24).
5. **Compressed NEFs** (the camera's "lossless compressed" and "compressed" settings: Compression 34713 in files of
   other cameras at hand): the scheme, its linearisation curve and where the curve is stored. None of the owner's
   files use it; not needed for the D5 as the owner shoots it.
6. **12-bit and small/medium RAW sizes** of the same camera: not among the owner's files.
7. **Other Nikon bodies**: whether the container is the same (the raw image in a SubIFD, its tags) and what differs.
8. **MakerNote entry 0x0045** (8 8 5568 3712 in both files): is it the camera's own crop, in what order (left, top,
   width, height?), and does every body write it? Not used until a public source names it.
9. **A white level in the file.** Neither tag list gives one for a NEF. Does the file state where its samples
   saturate (the highest sample in both files is 16383, the 14 bits' top), or is a table the only source?
