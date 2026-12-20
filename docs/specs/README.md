# RAW format specifications

*Tonalité for iPhone. Written by the specification side (docs/CLEAN-ROOM.md); read by the implementation side.*

One file a format (`DNG.md`, `NEF.md`, …): what the bytes mean, each fact with its source, and a section "Open
questions" where the implementation side asks what the public documents don't say.

## Log

### 2026-12-20, the implementation side in the room (branch `raw-room`; the brief `/room/specs/BRIEF.md`)

**Checked.** The unpackers' citations against TIFF 6.0, DNG 1.7.1, ITU-T T.81 and Exif 3.1 (CIPA DC-008-2026).
Wrong, and corrected: three clauses of T.81 in `LosslessJPEG.swift` (the first prediction and the first line's
predictor are H.1.2.1, not H.1.1; the point transform's undoing is H.2.2), three of TIFF 6.0 in `DNG.swift` (rows on
byte boundaries: section 8, "Compression"; SampleFormat: section 19), and Exif 2.32 where the document at hand is
Exif 3.1 (LightSource: 4.6.6.7.20; its codes are as the code had them). Not checkable in the room: ISO 12234-2
(TIFF/EP) and TIFF Technical Note 1, which are not there; the files now say so.

**Agreed** (docs/TESTING.md, "The oracle's answers"): for the three DNGs and the two NEFs, everything `raw-identify -v`
prints that the phone unpacks (size, margins, pattern, flip, black level, as-shot multipliers to six digits, the D65
matrix to four decimals; for the DNGs the white level, the crop and both colour matrices too). Each NEF's mosaic
equals the same shot's DNG's sample for sample (the phone's two unpackers). The three DNGs agree on the D5's
calibration: the table's entry. A NEF's colour is the DNG's under ColorMatrix2 alone (mean ΔE2000 0.00002), and the
plain Swift ingest of the NEF is the server's of the DNG's mosaic but for the demosaic's ties.

**Did not agree, or could not be checked.**
- The samples against LibRaw's: the five `mosaic.pgm` could not be opened in the room (they alone carry the SELinux
  category `c750,c982`; the files beside them have none). Nothing was done to get around that. `dev/raw-oracle
  /room/oracle` runs the comparison as it is, once they can be read.
- A NEF's white level: `raw-identify` prints "Highlight linearity limits: 15311" and no `maximum`; the phone takes
  the table's 15520 (docs/specs/NEF.md, question 1).
- A NEF's crop: LibRaw prints the DNG's inset for it; the phone crops nothing, as the server (question 4).
- Seven of DNG.md's eight questions stay open: the five files are too alike to answer them.

**Needed.**
1. The `mosaic.pgm` files readable (their label made that of the files beside them), or the comparison run where
   they are.
2. From the oracle or the server: LibRaw's `maximum` and its as-shot multipliers in full, for one D5 NEF and its DNG.
3. For DNG.md's questions, files the five are not: a DNG with a LinearizationTable, one with an ActiveArea inside
   its image, a mirrored one, a phone's own Bayer DNG (OpcodeList2 in the raw IFD), one whose calibration signatures
   differ.
4. From the specification side: MakerNote 0x0045 (docs/specs/NEF.md, question 8), and the order of 0x003d's four.
5. On a Mac: `MosaicDecode` to ask `RawFile` instead of `DNGFile` (the Metal path, not the room's), so that the
   editor opens a D5 NEF this way; until then the unpack is reached by `raw-unpack` and the tests alone.
6. The owner's eye, perhaps: with one matrix for a NEF (the server's rule), a NEF and the same shot's DNG are a mean
   ΔE2000 of 0.24 and 0.38 apart under tungsten, 1.7 at most.
