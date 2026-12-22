# RAF (Fujifilm)

*Tonalité for iPhone. A format's file in `docs/specs/` (README.md there). Fujifilm publishes no specification of
RAF, and no public document of it is at hand in the room (2026-12-21). So no unpacker is written, and nothing of
the format is inferred from LibRaw's outputs (the brief of 2026-12-20, "The owner's library"). This page holds
what is known without one.*

## In the owner's library

13,194 files (the census): 13,191 of an X100F (an X-Trans sensor: a 6 × 6 filter array) and 3 of an X10.

## What is known

- **The container is not a TIFF**: neither sample (`DSCF6631.RAF`, `DSCF7831.RAF`) begins with a TIFF header (TIFF
  6.0, section 2), so none of the standards at hand reads a byte of it. It was not looked at further.
- **What the server's LibRaw (0.22.2) held** (`server.libraw.json`):

| | X100F | X10 |
|---|---|---|
| Raw image | 6048 × 4038 | 2944 × 2144 |
| Visible image, its margins (left, top) | 6032 × 4028; 0, 6 | 2848 × 2144; 48, 0 |
| Inset | 5998 × 3997 at 18, 24 | 2816 × 2116 at 64, 14 |
| Filter array | 6 × 6 (`xtrans`) | 2 × 2: blue, green / green, red |
| Black level, `maximum` | 1022 for each of the 36 sensels; 16383 | 257 for each of the 4; 4095 |
| `cam_mul` | 607, 302, 540 | 589, 321, 585 |

- **The X100F's DNGs** (6,042 with the 6 × 6 array in the library: 4,913 with the camera's firmware string, the
  rest from Lightroom and DNG Converter) are the same sensor's mosaic in a format the phone unpacks: 6048 × 4038, a 6 × 6 CFAPattern, a
  BlackLevel of 1022 or 1023 on a 6 × 6 repeat, WhiteLevel 16383, a crop of 6000 × 4000 at 16, 21. The phone's
  unpack of three of them equals LibRaw's, sample for sample (docs/TESTING.md, "The server's readings"). Their
  picture is not made on the phone: the ingest's X-Trans kernel is not there (docs/DESIGN.md).

## Open questions (for the specification side)

1. **The container**: a public description of a RAF's header and of where the raw data and its tags are.
2. **The raw data**: a public description of how the samples are stored, compressed or not.
3. **The visible image**: LibRaw's starts at row 6 of the raw image (4028 of 4038 rows, 6032 of 6048 columns),
   where the DNG keeps all 6048 × 4038. Where the 6 × 6 pattern starts follows from it.
4. **The levels and the white balance**: where the file states them.
5. **The matrix**: an entry needs Adobe's DNG of a RAF (43 X100F DNGs from Adobe DNG Converter 9.10 and 1,096 from
   Lightroom are in the library) and LibRaw's "XYZ->CamRGB" for the RAF beside it (docs/specs/DNG.md, question 11).
