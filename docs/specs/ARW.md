# ARW (Sony)

*Tonalité for iPhone. A format's file in `docs/specs/` (README.md there). Sony publishes no specification of ARW,
and no public document of it is at hand in the room. This page holds what the owner's own files show in their TIFF
directories, what public standards say of those fields, what LibRaw's outputs (run as a black box, and the server's
own reading) show beside them, and the questions those leave open. Nothing here comes from another decoder's code.
Since 2026-12-21 (the owner: "uncompressed raw formats now; compressed formats not yet") the uncompressed file of an
ILCE-7RM4 is unpacked from it, up to its white balance.*

## In the owner's library

6,858 files (docs/specs/README.md, the census): 6,404 of a ZV-1 (Compression 32767, 12 bits) and 454 of an ILCE-7RM4
(Compression 1; 449 at 14 bits, 5 at 12).

## What the files show (`raw-unpack directories`, 2026-12-21)

Both samples (`CRF00150.ARW`, an ILCE-7RM4; `DSC03194.ARW`, a ZV-1) are TIFF files (TIFF 6.0, section 2). IFD 0 is
a JPEG preview and has one SubIFD (330), which is the raw image: NewSubFileType 0, PhotometricInterpretation 32803,
SamplesPerPixel 1, one strip, CFARepeatPatternDim 2 2 and CFAPattern 0 1 1 2 (red, green / green, blue). IFD 0
carries Make ("SONY"), Model, Orientation and the Exif directory.

| | ILCE-7RM4 | ZV-1 |
|---|---|---|
| Size, BitsPerSample, Compression | 9600 × 6376, 14, 1 | 5504 × 3672, 12, 32767 |
| The strip's length | 122,419,200 bytes: 9600 × 6376 × 2 | |
| DNG's tags, in a file that is no DNG: WhiteLevel (50717); DefaultCropOrigin and Size (50719, 50720) | 16383; 32, 20 and 9504 × 6336 | 16380; 12, 12 and 5472 × 3648 |
| Private tag 0x7310, four SHORTs | 512 512 512 512 | 800 800 800 800 |
| Private tag 0x7313, four SSHORTs | 2788 1024 1024 1524 | 2412 1024 1024 1864 |
| Private tags 0x74c7 and 0x74c8, two LONGs each | 0, 20 and 9504, 6336 | 12, 12 and 5472, 3648 |
| Other private tags of the raw image | 0x7000, 0x7001, 0x7010, 0x7011, 0x7020, 0x7031, 0x7032, 0x7034 to 0x7037, 0x7316 | the same |

What the server's LibRaw (0.22.2) held for the same files (`server.libraw.json`):

| | ILCE-7RM4 | ZV-1 |
|---|---|---|
| `black`, `maximum` | 512, 16383 | 800, 16380 |
| `cam_mul` | 2788, 1024, 1524, 1024 | 2412, 1024, 1864, 1024 |
| Raw image; visible image | 9600 × 6376; 9568 × 6376, no margin | 5504 × 3672; 5496 × 3672, no margin |
| Inset | 9504 × 6336 at 0, 20 | 5472 × 3648 at 12, 12 |
| Pattern, flip | red, green / green, blue; 5 (Orientation 8) | the same; 0 |

So the numbers of 0x7310 are the server's black level, those of 0x7313 its as-shot multipliers (as red, green,
green, blue), 50717 its white level, and 0x74c7 and 0x74c8 its inset, in two files. That is two coincidences of
numbers, not a specification: no public document at hand names these tags, and the phone reads none of them.

## What was verified on the ILCE-7RM4's file (2026-12-21)

- **The samples.** The strip read as 61,209,600 little-endian 16-bit words (the file's byte order), the 14 bits
  low, is LibRaw's mosaic of the file, sample for sample (`raw-unpack oracle`: the 61,005,568 of the visible image,
  0 differ). TIFF 6.0 would pack 14-bit samples; these are not packed, as the strip's length shows, and as a Nikon's
  are not (NEF.md).
- **Against Adobe's DNG of the same file** (`CRF00150-converter.dng`, Adobe DNG Converter): the DNG stores the same
  9600 × 6376 samples (LibRaw's mosaics of the two are one checksum, and the phone's unpack of each is LibRaw's).
  The DNG states BlackLevel 512 four times, WhiteLevel 16383, DefaultCrop 32, 20 and 9504 × 6336, and ColorMatrix2
  (D65) 0.7662 −0.2686 −0.0660 / −0.5240 1.2965 0.2530 / −0.0796 0.1508 0.6167.
- **The matrix.** LibRaw's "XYZ->CamRGB" for the ARW is that ColorMatrix2 to the four decimals printed.
- **The levels.** The DNG's black level, 512, is the server's `black`; the file's own tag 50717 (DNG 1.7.1,
  chapter 4, "WhiteLevel"), 16383, is the server's `maximum` (and the ZV-1's 16380 is its).
- **The orientation.** IFD 0's Orientation 8 is LibRaw's flip 5, as for a NEF.
- **The visible image.** The server's is 9568 of the 9600 columns, from column 0, all 6376 rows. No field read here
  says so, and Adobe's DNG keeps all 9600 (question 3).

## What the phone reads (`RawDecode/Unpack/ARW.swift`)

An uncompressed 14-bit ARW laid out as above, of a camera that has an entry (`Resources/Cameras/Sony/ILCE-7RM4.json`,
from the converter's DNG and the server's reading of `CRF00150.ARW`):

- From the file, by public standards alone: the raw image's directory and its samples (TIFF 6.0), the pattern
  (TIFF/EP's tags 33421 and 33422), the orientation, the sensitivity (Exif 3.1), and the white level where tag 50717
  is there (DNG 1.7.1's WhiteLevel).
- From the entry: the black level (the DNG's BlackLevel), the matrix under D65 at 6504 K, the white level where the
  file has no tag 50717, and the visible image (the server's reading, kept as a frame: NEF.md, "The visible image").
- No crop, as the server gives a file that is not a DNG none.
- **Not the white balance, so the phone does not open the file yet.** The as-shot multipliers are a photo's, not a
  camera's: no entry can hold them, and the file states them only in Sony's private data (question 1). The brief of
  2026-12-21 says never to guess there, so `RawFile.unpack` refuses an ARW ("neither the file nor the entry … has a
  white balance") and the file stays on Apple's decode. Everything else is written and compared: with the
  multipliers given from the server's reading of the same file (`RawFile.unpack(…, whiteBalance:)`, which the tool
  and the tests use and the app never does), the unpack is whole, and `raw-unpack oracle` finds every sample, the
  size, the pattern, the flip, the black level, the white level and the matrix in agreement.

Refused whatever the white balance: Compression 32767 (question 4), 12 bits a sample (question 6), a strip that is
not whole words, a camera without an entry, a raw image of a size the entry has no frame for.

## Open questions (for the specification side)

1. **The as-shot white balance: the one thing between the phone and the ILCE-7RM4's 449 files.** Private tag 0x7313
   of the raw image holds, in both samples, the numbers of the server's `cam_mul` in the order red, green, green,
   blue. Does a public tag list (Exiv2's or ExifTool's documentation pages, as `specs/nikon-makernote.md` was made
   from) name it the white balance levels, with that order? With a name and an order from a public page, reading it
   is a few lines, verified already on two files. Likewise 0x7310 (the black level): the entry has that one, so it
   is not needed, but the file's own would hold where the level varies.
2. **Private tags 0x74c7 and 0x74c8**, and why the ILCE-7RM4's 0x74c7 says 0, 20 where its DefaultCropOrigin says
   32, 20. The server's LibRaw has the inset at 0, 20. The phone uses neither: no crop for a file that is not a
   DNG, as on the server (the same question as a NEF's inset: docs/PEER.md, P-24).
3. **The visible width**: 9568 of 9600 and 5496 of 5504 in LibRaw. From a field of the file, or a table of
   LibRaw's? The phone takes the server's number for a raw image of 9600 × 6376 from the entry; a file of another
   size (an APS-C crop, say) has no frame and is refused. Note what it leaves: Adobe's DNG keeps the 32 columns and
   its default crop starts at column 32, so the server's picture of the ARW (9568 wide, uncropped) and of the DNG
   (9504 wide) are not the same rectangle. The server's and the owner's to say.
4. **Compression 32767**: not in this work (the owner, 2026-12-21). It is 6,404 of the 6,858 files; its 12 bits
   in the file become levels of 800 and 16380 in LibRaw, a 14-bit scale's.
5. **The matrix**: answered for the ILCE-7RM4 (LibRaw's is the converter's DNG's ColorMatrix2). For the ZV-1 two
   Lightroom DNGs are in the library; not needed until question 4 is.
6. **The 12-bit uncompressed file** (5 of the ILCE-7RM4's): none is in the room. Whether its samples are 16-bit
   words too, and what the server's `maximum` is for it, need one beside the oracle.
7. **The private tags 0x7010, 0x7011, 0x7032, 0x7035, 0x7037** hold tables (four SHORTs; 17 and 33 SSHORTs). The
   uncompressed file's samples are LibRaw's without any of them, so none is read.
