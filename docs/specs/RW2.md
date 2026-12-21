# RW2 (Panasonic)

*Tonalité for iPhone. A format's file in `docs/specs/` (README.md there). Panasonic publishes no specification of
RW2, and no public document of it is at hand in the room (2026-12-21). So no unpacker is written, and nothing of
the format is inferred from LibRaw's outputs (the brief of 2026-12-20, "The owner's library"). This page holds
what is known without one.*

## In the owner's library

13 files of a DMC-GX85 (the census).

## What is known

- **The container is not a TIFF as TIFF 6.0 defines one**: the sample (`P1000361.RW2`) does not begin with a TIFF
  header: after the byte order it has 85 where TIFF 6.0 (section 2) has 42, so the reader of the standards at hand
  stops there. It was not looked at further.
- **What the server's LibRaw (0.22.2) held** (`server.libraw.json`): a raw image of 4816 × 3464 and a visible one of
  4608 × 3464 with no margin; an inset of 4592 × 3448 at 8, 8; a 2 × 2 array, blue, green / green, red; `black` 143,
  `maximum` 4095; `cam_mul` 588, 256, 403; flip 0.

## Open questions (for the specification side)

1. **The container**: a public description of the header and of the directory that holds the raw image's tags.
2. **The raw data**: a public description of Panasonic's packing of the samples.
3. **The levels, the white balance and the visible width** (4608 of 4816): where the file states them.
4. **The matrix**: an entry needs Adobe's DNG of a GX85's file; none is in the library.

With 13 files, this format is the last to ask for.
