# ORF (Olympus)

*Tonalité for iPhone. A format's file in `docs/specs/` (README.md there). Olympus publishes no specification of
ORF, and no public document of it is at hand in the room (2026-12-21). So no unpacker is written, and nothing of
the format is inferred from LibRaw's outputs (the brief of 2026-12-20, "The owner's library"). This page holds
what is known without one.*

## In the owner's library

47 files of an E-PL5 (the census).

## What is known

- **The container is not a TIFF as TIFF 6.0 defines one**: the sample (`P6060045.ORF`) does not begin with a TIFF
  header: after the byte order it has 20306 where TIFF 6.0 (section 2) has 42, so the reader of the standards at
  hand stops there. It was not looked at further.
- **What the server's LibRaw (0.22.2) held** (`server.libraw.json`): a raw image of 4640 × 3472, all of it visible;
  an inset of 4608 × 3456 at 8, 8; a 2 × 2 array, red, green / green, blue; `maximum` 4043; `cam_mul` 1.984375, 1,
  1.6796875; flip 0. Its black level is 255, held as four levels a colour before the unpack and as one after it
  (as `changed_by_unpack` reads, taken as what the fields were before).

## Open questions (for the specification side)

1. **The container**: a public description of the header and of the directory that holds the raw image's tags.
2. **The raw data**: a public description of Olympus's packing or compression of the samples.
3. **The levels and the white balance**: where the file states them (a `maximum` of 4043 is not the 12 bits' top:
   from the file, or from a table of LibRaw's?).
4. **The matrix**: an entry needs Adobe's DNG of an E-PL5's file; none is in the library.
