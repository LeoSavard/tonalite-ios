# ARW (Sony)

*Tonalité for iPhone. A format's file in `docs/specs/` (README.md there). Sony publishes no specification of ARW,
and no public document of it is at hand in the room (2026-12-21). So no unpacker is written: this page holds what the
owner's own files show in their TIFF directories, beside what the server's LibRaw held for them, and what the
specification side would have to bring. Nothing here comes from another decoder's code, and nothing is inferred
from LibRaw's outputs alone (the brief of 2026-12-20, "The owner's library").*

## In the owner's library

6,858 files (docs/specs/README.md, the census): 6,404 of a ZV-1 (Compression 32767, 12 bits) and 454 of an ILCE-7RM4
(Compression 1; 449 at 14 bits, 5 at 12).

## What the files show (`raw-unpack directories`, 2026-12-21)

Both samples (`CRF00150.ARW`, an ILCE-7RM4; `DSC03194.ARW`, a ZV-1) are TIFF files (TIFF 6.0, section 2). IFD 0 is
a JPEG preview and has one SubIFD (330), which is the raw image: NewSubFileType 0, PhotometricInterpretation 32803,
SamplesPerPixel 1, one strip.

| | ILCE-7RM4 | ZV-1 |
|---|---|---|
| Size, BitsPerSample, Compression | 9600 × 6376, 14, 1 | 5504 × 3672, 12, 32767 |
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
numbers, not a specification: no public document at hand names these tags.

## Why nothing is unpacked

- **The ILCE-7RM4's uncompressed file** would read as the D5's NEF does, if three things were known from a public
  source: what 0x7310 and 0x7313 are (questions 1 and 2), how the 14-bit samples lie in the strip (the strip's
  length against 9600 × 6376 says whether they are 16-bit words; not looked at further without the rest), and why
  LibRaw's visible image is 32 columns narrower than the raw image (question 3).
- **The ZV-1's file** is compressed by a scheme of Sony's (Compression 32767): 12 bits a sample in the file, and
  levels of 800 and 16380 in LibRaw, which are a 14-bit scale's. No public document of it is at hand (question 4).

## Open questions (for the specification side)

1. **Private tags 0x7310 and 0x7313** of the raw image: does a public tag list (Exiv2's or ExifTool's pages, as
   `specs/nikon-makernote.md` was made from) name them the black level and the white balance levels, with their
   order?
2. **Private tags 0x74c7 and 0x74c8**, and why the ILCE-7RM4's 0x74c7 says 0, 20 where its DefaultCropOrigin says
   32, 20. The server's LibRaw has the inset at 0, 20.
3. **The visible width**: 9568 of 9600 and 5496 of 5504 in LibRaw. From a field of the file, or a table of
   LibRaw's? The server's picture is of the visible image.
4. **Compression 32767**: a public description of the scheme and of what takes its 12 bits to the levels above. It
   is 6,404 of the 6,858 files.
5. **The matrix**: an entry of the cameras' needs a DNG of each body's file by Adobe Lightroom or Adobe DNG
   Converter (two ZV-1 DNGs from Lightroom 7.1.2 are in the library), and LibRaw's "XYZ->CamRGB" for the ARW beside
   it, to check that it is the DNG's ColorMatrix2 as it is for the D5 (docs/specs/DNG.md, question 11).
