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

## What the phone reads (2026-12-21)

An uncompressed 14-bit NEF laid out as above, of any body whose camera has an entry that completes it (the owner,
2026-12-21: every uncompressed NEF, not only the D5's). Today that is the D5 (`Resources/Cameras/Nikon/D5.json`: the
owner's three Lightroom DNGs and Adobe DNG Converter's of one of the shots) and the D3 (`Nikon/D3.json`: the
converter's DNG of `LSP_4925.NEF`): the 26,421 uncompressed NEFs of the owner's library.

- From the file: the samples (16-bit words of the file's order, which the strip's length must show), the pattern,
  the orientation, the black level where the body writes it (0x003d), the as-shot white balance (0x000c), and the
  white level as the 14 bits all set, 16383 ("The white level", below).
- From the entry: the matrix under D65, used alone at 6504 K as the server uses LibRaw's for a file that is not a
  DNG; the black level where the file has none (the D3: 0, its DNG's BlackLevel and the server's); and the visible
  image within the raw image ("The visible image", below).
- No crop within the visible image, as the server's picture of a NEF has none.

Refused, and left on Apple's decode: a compressed NEF (Compression 34713), another bit depth, a strip that is not
whole words, a MakerNote that names a compression (0x0093: absent from every uncompressed file of the library; the
values the tag lists give for other uncompressed and packed layouts were never seen), black levels that differ
between the four sensels, a white balance of another shape, a camera without an entry, and a raw image of a size
the entry has no visible image for.

## The visible image (2026-12-21)

A NEF's directory states its raw image's size and nothing of which part of it the picture is made of. The server's
LibRaw holds a visible image, and the server's mosaic is that: the whole raw image for a D5 (5584 × 3728), and
**4284 of the 4288 columns, from column 2, for a D3** (`server.libraw.json` of `LSP_4925.NEF`: `raw_width` 4288,
`left_margin` 2, `width` 4284). No field of the file read here says so (question 12).

The phone renders as the server does, so it takes the same image, and the number is kept where the camera's other
numbers are: in the entry, as a *frame* (`CameraEntry.Frame`: the raw image's size, the visible image within it, the
file the reading was of and what read it). It is the one value of an entry that is not a DNG's tag; the tool makes
it from the server's reading beside a raw file (`raw-unpack camera-table … <file.NEF>`), and a NEF whose raw image
is of a size no frame of its camera was read at is refused. A camera learned on the device from a DNG alone
therefore has its matrix and no frame: its NEFs stay on Apple's decode until the app carries a frame for it.

For the D3 the frame is not the reading's word alone. Adobe DNG Converter's DNG of the same shot
(`LSP_4925-converter.dng`) stores 4284 × 2844, and its samples are the NEF's columns 2 to 4285, sample for sample,
all 12,183,696 (`NEFFileTests`); LibRaw's mosaic of the NEF agrees with the phone's too (`raw-unpack oracle`).

## The white level (2026-12-21)

The server's own LibRaw build (0.22.2) was run on one NEF of each Nikon body in the owner's library, and what it
held is beside each file (`server.libraw.json`; docs/PEER.md, S-22; `raw-unpack readings`). With what the files'
own directories state:

| Body | BitsPerSample | Compression (TIFF; MakerNote 0x0093) | The server's `maximum` | The server's `black` | MakerNote 0x003d |
|---|---|---|---|---|---|
| D3 | 14 | 1; absent | 16383 | 0 | absent |
| D5 | 14 | 1; absent | 16383 | 400 | 400 four times |
| D7000 | 14 | 34713; 3 | 16383 | 0 | absent |
| D5300 | 14 | 34713; 4 | 16383 | 600 | 600 four times |
| D3000 | 12 | 34713; 1 | 4095 | 0 | absent |
| D3200 | 12 | 34713; 4 | 4095 | 0 | absent |
| D3400 | 12 | 34713; 4 | 4095 | 150 | 600 four times |

**The server's white level of a NEF is the sample's bits all set**: 16383 at 14 bits and 4095 at 12, in all seven,
whatever the body and the compression. It is not the white level of the same camera's DNG (15520 for the D5, 15892
for the D3 and the D7000, 3880 for the D3200: Adobe's numbers). The phone renders as the server does (the brief of
2026-12-20, "The owner's library"), so for a NEF it takes the bits all set, from the file's BitsPerSample; a camera's
entry keeps its WhiteLevel for what it is, a DNG's.

What that does to the picture: a D5's NEF and the same shot's DNG are the same samples, divided by 16383 − 400 for
the one and 15520 − 400 for the other. The NEF comes out 0.08 EV darker, and its highlights clip later
(docs/TESTING.md, "The server's readings"). That is the server's difference between the two formats, and the phone's
now.

## What the seven bodies' files show (2026-12-21)

Each line is what the file states beside what the server's LibRaw held for it; none is used by the phone beyond the
D5's, which was verified before.

- **The as-shot white balance** (MakerNote 0x000c) equals the server's `cam_mul`, red and blue against green, to
  the last bit in all seven (the D3's 1.828125 and 1.34375 are its 468/256 and 344/256).
- **The black level.** Where 0x003d is present in a 14-bit file (D5, D5300) the server's black is its number. Where
  it is absent (D3, D7000, D3000, D3200) the server's black is 0. In the D3400's 12-bit file 0x003d holds 600 and
  the server's black is 150, a quarter of it: one file, so no rule (question 11).
- **The visible image.** LibRaw's is the whole raw image for the D5, the D5300 and the D3400. It is narrower for the
  D3 (4284 of 4288 columns, from column 2), the D7000 (4948 of 4992), the D3200 (6034 of 6080) and the D3000
  (3900 × 2613 of 3904 × 2616). No standard tag of the file says so. The DNGs at hand of a D3, a D7000 and a D3200
  store that narrower image as their whole (4284, 4948 and 6034 columns).
- **The inset.** The D5's and the D3400's MakerNotes have entry 0x0045 (8 8 5568 3712; 8 8 6000 4000) and the
  server's LibRaw holds the same rectangle as its inset. The other five have no 0x0045 and LibRaw no inset.
- **The pattern** is red, green / green, blue in six; the D3000's CFAPattern is 1 2 0 1 (green, blue / red, green),
  and LibRaw's pattern for it is the same.
- **Orientation** 6 is LibRaw's flip 6 (D7000, D3000), as the phone maps it.
- **The compressed files** (Compression 34713) have MakerNote 0x0093 at 1, 3 or 4 and an entry 0x0096 of 1412, 46
  or 624 bytes (D3000; D7000; D3200, D5300 and D3400).

## Open questions

1. **The white level the server uses for a NEF**: answered (2026-12-21, "The white level", above): the sample's
   bits all set. The phone took the entry's 15520 before; it takes 16383 for a D5's NEF now.
   Also open: which of 0x003d's four levels belongs to which sensel of the repeat. All four are equal in the owner's
   files, so nothing shows the order; the phone refuses a NEF whose four differ.
2. **The as-shot white balance**: answered. MakerNote 0x000c (`specs/nikon-makernote.md`), stored in the clear in a
   D5's files, equal to the oracle's "As shot" coefficients in both files. Entry 0x0097 is not used.
3. **The camera's matrix**: decided by the owner (2026-12-20): the camera's entry, from Adobe's DNGs of its
   files; the D65 matrix alone. The oracle's "XYZ->CamRGB matrix" for both NEFs equals the entry's ColorMatrix2.
   Since the second run of the same day LibRaw's mosaic of each NEF is also known to be the phone's, sample for
   sample. **For the D3 the two are not the same nine numbers** (2026-12-21): LibRaw prints 0.8139 −0.2171 −0.0663 /
   −0.8747 1.6541 0.2295 / −0.1925 0.2008 0.8093, and the ColorMatrix2 of Adobe DNG Converter's DNG (and of Camera
   Raw's) is 0.8139 −0.2171 −0.0664 / −0.8748 1.6541 0.2296 / −0.1924 0.2008 0.8093: four numbers differ by 0.0001.
   The entry holds Adobe's, by the owner's rule, so the phone's matrix for a D3's NEF is 0.0001 from the server's
   in those four; what that does to a picture was not measured (the numbers differ by one part in 660 to 8,700).
   The owner's and the server's to say whether that stands (docs/PEER.md, P-41).
4. **The visible area**: answered for the oracle, open for the server. LibRaw's image of both NEFs is the whole raw
   image, 5584 × 3728, margins 0. Its output also has "Raw inset, width x height: 5568 x 3712 left: 8 top: 8", the
   DNG's default crop (and MakerNote 0x0045's numbers). The server's picture of a D5 NEF was seen at 5584 × 3728
   ("What the files show"), so the phone crops nothing; its NEF picture is then 16 pixels wider and taller than the
   same shot's DNG's. Whether the server should take the inset for a NEF is the server's and the owner's to say
   (docs/PEER.md, P-24).
5. **Compressed NEFs** (Compression 34713; MakerNote 0x0093 at 1, 3 or 4): the scheme, its linearisation curve and
   where the curve is stored (MakerNote 0x0096, by its name in the tag lists, whose layout neither gives). **No
   public document of the scheme is at hand, so no unpacker is written** (the brief of 2026-12-20: not inferred from
   LibRaw's outputs). It is 38,398 of the 64,821 NEFs of the owner's library (every D7000, D3200, D3000, D5300, D3400
   and D80 file, and 18,167 of the D3's); the D5's 10,351 are all uncompressed and read. The specification side's to
   find: a public description of Nikon's compressed raw data.
6. **12-bit files** (the D3000, D3200, D3400 and D80: 7,568 of the library, all compressed, so behind question 5),
   and the small and medium RAW sizes, which are not among the owner's files.
7. **Other Nikon bodies**: the container is the same in the seven bodies sampled (the raw image in a SubIFD, found
   and read by the same code up to its samples); what differs is in "What the seven bodies' files show".
8. **MakerNote entry 0x0045** (8 8 5568 3712 in both files): is it the camera's own crop, in what order (left, top,
   width, height?), and does every body write it? Not used until a public source names it.
9. **A white level in the file**: answered as far as the server goes ("The white level"): it uses none of the file's,
   and the phone follows it.
10. **A Nikon D3's uncompressed NEF**: **answered, and read** (2026-12-21). The converter's DNG of `LSP_4925.NEF`
    gave the entry; the visible columns are the server's reading's and the DNG's ("The visible image"); the black
    level is 0 in the DNG and on the server, and the file has no 0x003d. The NEF's mosaic is the DNG's, sample for
    sample, and LibRaw's. What was asked, as it stood: its raw image is laid
    out as the D5's (Compression 1, BitsPerSample 14, a strip of 16-bit words), and the phone refused it: there was no
    entry for the camera, and three things were not known from a public document or from the owner's files.
A
rep(<<'A', <<'B');
12. **Where LibRaw's narrower image comes from** for the D3, D7000, D3200 and D3000: a table of its own, or a field
    of the file? Not used until a public source says.
A
12. **Where LibRaw's narrower image comes from** for the D3, D7000, D3200 and D3000: a table of its own, or a field
    of the file? Still not known. Since 2026-12-21 the phone does not need to know for a body the server read a
    file of: the reading's numbers are kept in the camera's entry ("The visible image"). A raw image of another
    size (a body's crop modes, its small sizes) has no frame and is refused; a public source for the rule would
    read them all.
13. **0x0093 in an uncompressed NEF.** ExifTool's page gives 2 as "Uncompressed" and other values for packed
    layouts; no file of the library has the tag with TIFF's Compression 1. Refused until one is seen beside the
    oracle.
    (a) *The matrix*: an entry needs a DNG of a D3's NEF written by Adobe Lightroom or Adobe DNG Converter. The one
    D3 DNG at hand that Adobe wrote is Camera Raw's (`LSP_6630_1.dng`, "Adobe Photoshop Camera Raw 12.0"), which the
    owner's rule for a source does not name: the owner's to say whether it counts. (b) *The visible columns*: LibRaw
    shows 4284 of the 4288, from column 2. For the D5 the mosaic was verified against the same shot's DNG; for the
    D3 that needs a NEF and Adobe's DNG of the same shot, to see where the DNG's 4284 columns lie in the NEF's 4288.
    (c) *The black level*: the file has no 0x003d and the server's is 0, as the Camera Raw DNG's BlackLevel is.
11. **MakerNote 0x003d in a 12-bit file.** The D3400's holds 600 where the server's black is 150. Is the entry
    stated at 14 bits whatever the file's depth? One file does not say.
12. **Where LibRaw's narrower image comes from** for the D3, D7000, D3200 and D3000: a table of its own, or a field
    of the file? Not used until a public source says.
