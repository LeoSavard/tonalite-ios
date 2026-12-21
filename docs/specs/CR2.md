# CR2 (Canon)

*Tonalité for iPhone. A format's file in `docs/specs/` (README.md there). Canon publishes no specification of CR2,
and no public document of it is at hand in the room (2026-12-21). So no unpacker is written: this page holds what the
owner's own files show in their TIFF directories, beside what the server's LibRaw held for them, and what the
specification side would have to bring. Nothing here comes from another decoder's code, and nothing is inferred
from LibRaw's outputs alone (the brief of 2026-12-20, "The owner's library").*

## In the owner's library

4,644 files (the census): 4,599 of an EOS M3, 28 of an EOS Rebel T5i, 17 of an EOS Rebel SL2. No CR3.

## What the files show (`raw-unpack directories`, 2026-12-21)

The three samples (`IMG_1003.CR2`, `IMG_8799.CR2`, `IMG_1933.CR2`) open as TIFF files (TIFF 6.0, section 2) with
four directories in a chain, not under SubIFDs:

- Directory 0: a JPEG of the picture's size (Compression 6, three samples of 8 bits), with Make, Model, Orientation
  and the Exif IFD, whose MakerNote (37500) is 39,644 bytes in the EOS M3's file.
- Directory 1: a JPEG by its tags 513 and 514.
- Directory 2: a small uncompressed RGB image of 16-bit samples, with private tags 50649, 50885 and 50908.
- Directory 3: Compression 6 with one strip of some 25 MB (EOS M3) and no size of its own; private tags 50648,
  50656, 50752 (three SHORTs: 0 0 6096 in the EOS M3's file, 1 2640 2640 in the T5i's) and 50885. By its length this
  is the raw image. It has no PhotometricInterpretation, no CFAPattern, no BitsPerSample.

No directory has a colour filter array's tags, a black or white level, or a crop.

What the server's LibRaw (0.22.2) held (`server.libraw.json`):

| | EOS M3 | EOS Rebel T5i (LibRaw: EOS 700D) | EOS Rebel SL2 (LibRaw: EOS 200D) |
|---|---|---|---|
| Raw image | 6096 × 4056 | 5280 × 3528 | 6288 × 4056 |
| Visible image, its margins (left, top) | 6024 × 4022; 72, 34 | 5208 × 3476; 72, 52 | 6024 × 4020; 264, 36 |
| Inset | 6000 × 4000 at 84, 46 | 5184 × 3456 at 84, 64 | 6000 × 4000 at 276, 48 |
| `black` before the unpack, after it; `maximum` | 0, 2048; 16383 | 0, 2047; 15360 | 0, 2048; 16383 |
| `cam_mul` | 1757, 891, 1784, 891 | 2032, 1024, 1686, 1024 | 1591, 1024, 2341, 1024 |

The black level is one LibRaw has only after unpacking (`changed_by_unpack`, taken as what the fields were before):
it is not a number read from a tag when the file is opened.
The EOS M3's own DNG (`IMG_3491.DNG`, 1,086 in the library, no Software tag) has the same geometry stated in DNG's
terms: an image of 6096 × 4056, an ActiveArea of 34, 72, 4056, 6096, a crop of 6000 × 4000 at 12, 12, a BlackLevel
of 2048 and a WhiteLevel of 16000 (where LibRaw's `maximum` for the CR2 is 16383). The phone unpacks that DNG.

## Why nothing is unpacked

Everything the mosaic needs is outside the standards at hand: Compression 6 in directory 3 is TIFF 6.0's old JPEG
(section 22), which does not say what Canon stores there (a lossless JPEG of ITU-T T.81 would be read by
`LosslessJPEG.swift`, but its frame's components and sizes against the sensor's columns, and what tag 50752 says
of them, are Canon's); the margins and the levels are in no standard tag; the white balance is somewhere in the
MakerNote.

## Open questions (for the specification side)

1. **Directory 3's data**: a public description of what the strip holds (a lossless JPEG? of how many components,
   and how its columns map to the sensor's) and of tags 50648, 50656 and 50752.
2. **The margins, the black level and the white level**: where the file states them, if it does. LibRaw's black is
   measured or computed at unpacking; from what?
3. **The as-shot white balance**: which MakerNote entry, in a public tag list.
4. **The matrix**: an entry needs Adobe's DNG of each body's file (two EOS M3 DNGs from Lightroom 6.12 are in the
   library) and LibRaw's "XYZ->CamRGB" for the CR2 beside it.
