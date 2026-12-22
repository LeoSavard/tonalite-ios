# DNG

*Tonalité for iPhone. A format's file in `docs/specs/` (README.md there). DNG is a public specification, so this page
holds no description of the format: the implementation reads Adobe's Digital Negative (DNG) Specification 1.7.1.0,
TIFF 6.0, ISO 12234-2 (TIFF/EP) and ITU-T T.81 directly, and cites their sections beside each field
(`Packages/TonaliteKit/Sources/RawDecode/Unpack/`). What is here: what the phone reads of a DNG today, and the
questions the documents leave open.*

## What the phone unpacks (2026-12-20)

A DNG whose raw image (NewSubFileType 0) is a colour filter array (PhotometricInterpretation 32803) of red, green
and blue in a 2 × 2 repeat, 8 to 16 bits a sample, in strips or tiles, uncompressed (Compression 1: 16 bits in the
file's byte order, other depths packed most significant bit first) or lossless JPEG (Compression 7: T.81's lossless
mode, one scan, any of the seven predictors, restart intervals of whole lines), with ColorMatrix1 (and 2) under a
calibration illuminant the server knows and an AsShotNeutral. Read and applied: LinearizationTable, ActiveArea,
BlackLevelRepeatDim, BlackLevel, BlackLevelDeltaH and DeltaV, WhiteLevel, DefaultCropOrigin and Size, Orientation,
CameraCalibration1 and 2, AnalogBalance. Of a raw image with two samples a sensel (SamplesPerPixel 2) the first
sample of each is read, with the first's levels (question 9).

Not read: linear raw images (34892: ProRAW, merges), Deflate (8), lossy JPEG (34892) and JPEG XL (52546) mosaics,
filter arrays of other colours or layouts (CFALayout other than 1, CFAPlaneColor other than red, green, blue),
a 6 × 6 repeat on the GPU, AsShotWhiteXY in place of AsShotNeutral, OpcodeList1, 2 and 3, the embedded camera
profile (the server reads that one itself, for `cameraProfile: "file"`). Such a file stays on Core Image.

## Open questions

Each is a question about what the server's mosaic holds for such a file, since "as the server decodes it" is the
aim; the specification answers what the file means. The oracle's dumps (docs/CLEAN-ROOM.md) answer them.

**What the dumps of 2026-12-20 say** (LibRaw 0.21.2 on three of the owner's Lightroom DNGs of a Nikon D5;
docs/TESTING.md, "The oracle's answers"). The three files are alike in what the questions turn on (no
LinearizationTable, an ActiveArea that is the whole image, upright or a quarter turn, no opcode list in the raw IFD,
identity CameraCalibrations with equal signatures), so they answer little: each question says what they show and
whether it stays open. The sample-by-sample comparison could not be run in the room (the `mosaic.pgm` files could
not be opened there): the questions that need the samples are marked.

**The second run, the same day** (`dev/raw-oracle /room/oracle`). The `mosaic.pgm` files were made readable, and five
files were added, written by Adobe DNG Converter 19.1 from the server's test files and from one D5 shot: a Canon EOS
5D Mark IV's (an ActiveArea inside the image, two samples a sensel), a Sony ILCE-7M3's and a Fujifilm X-T3's (an
OpcodeList3 in the raw IFD; the X-T3's a 6 × 6 array with a 6 × 6 black level repeat), the converter's DNG of
`_D5N8587`, and an iPhone's ProRAW (linear, with a LinearizationTable; LibRaw does not open it). **The phone's
mosaic equals LibRaw's, sample for sample, in all nine files LibRaw opens.** What each adds is under its question.

**The third run, 2026-12-21** (`dev/raw-oracle /room/oracle`, now against the server's own reading too). Thirty files
were added, one from each group of the owner's library (`specs/library/census.md`), each with
`server.libraw.json`: what the server's LibRaw build (0.22.2) held for it, which is the reference where it and
libraw-bin 0.21 differ. Fourteen of the thirty are DNGs; nine of those are mosaics, which the phone unpacks, and five
are linear (ProRAWs, merges), which it leaves. **In the nine, everything the server's reading has agrees with the
phone**: the samples (against `mosaic.pgm`), the size, the pattern, the flip, the black levels, the white level, the
as-shot multipliers to the last bit and the crop, the last after one change to the phone (question 12).

1. **WhiteLevel.** The phone takes the DNG's WhiteLevel as the mosaic's white. Is the server's white (LibRaw's
   `maximum`) that number for every DNG?
   *The dumps:* `raw-identify -v` has no line for `maximum`. Its "Highlight linearity limits" are 15520 four times
   in all three files, the files' WhiteLevel. Consistent, not an answer. **Still open**: the oracle needs to print
   `maximum`. *The second run:* the same in the four new files (14008, 16300, 16383, 15520).
   *The third run:* **answered.** The server's `maximum` is the file's WhiteLevel in all nine mosaics: 3880 and 15892
   (Nikon's own DNGs), 15892 (Camera Raw's), 16383 three times (X100F), 16000 (EOS M3), 1023 and 4095 (Huawei).
2. **LinearizationTable.** The phone applies it to the stored samples before anything else (chapter 5). Does the
   server's mosaic hold the samples after the table, or before it?
   *The dumps:* none of the three files has a LinearizationTable. **Still open**: a DNG with one is needed (a
   camera's own DNG, or a converter's of a compressed NEF), and the samples. *The second run:* the ProRAW has one (1024
   entries, for 10-bit samples, with a WhiteLevel of 65535: a white only the table's output reaches, which is the
   phone's order), but it is a linear DNG, which LibRaw 0.21 does not open and the server reads itself. Open still.
   *The third run:* **answered.** A Nikon D3200's DNG (`DSC_0128.dng`: a table of 772 entries, WhiteLevel 3880) is in
   the sample: LibRaw's mosaic equals the phone's after the table in all 24.2 million samples. The server's mosaic
   holds the samples after the table, as the phone's does.
3. **An ActiveArea with an odd corner.** The phone's visible area is the ActiveArea exactly. The server's shim says
   LibRaw may make an odd margin even. When it does, the two mosaics are one sensel apart and the crop with them.
   *The dumps:* all three have ActiveArea 0, 0, 3728, 5584, and LibRaw reports margins of 0 and an image of
   5584 × 3728: the phone's size. **Still open** for a corner that is not the image's.
   *The second run:* the Canon's ActiveArea is 54, 148, 4544, 6868 in an image of 6880 × 4544. LibRaw's margins are
   top 54, left 148 and its image 6720 × 4490: the ActiveArea exactly, and the samples inside it are the phone's.
   **Answered for an even corner; an odd one is still open.**
   *The third run:* the Canon EOS M3's own DNG has its ActiveArea at 34, 72: even again, the server's margins are
   those and the samples agree. The census finds an ActiveArea inside the image in the EOS M3's DNGs alone, so no
   file of the owner's library has an odd corner: **open, and of no consequence for the library.**
4. **Where the CFAPattern starts.** The phone reads the pattern from the ActiveArea's corner (as BlackLevel's repeat
   is defined, chapter 4). The files at hand have their ActiveArea at the image's corner, where it makes no
   difference. Which does the specification mean for a corner that is odd, and what does the server's mosaic show?
   *The specification:* answered. DNG 1.7.1, chapter 3, "PhotometricInterpretation": "The origin of the repeating
   CFA pattern is the top-left corner of the ActiveArea rectangle", which is what the phone does. *The dumps:* the
   pattern is RGGB in all three, as the phone reads it. What the server's mosaic shows for an odd corner is
   **still open**, with question 3. *The second run:* with the Canon's even corner the pattern from the corner is
   LibRaw's (RGGB).
5. **AsShotNeutral to multipliers.** The phone takes the reciprocal of each neutral, in single precision, green at
   1. Are the server's as-shot multipliers (LibRaw's `cam_mul`) those numbers, to the last bit?
   *The dumps:* the "As shot" coefficients equal the phone's in all three files to the six digits printed (1.36035
   and 2.04443; 1.72656 and 1.89258; 1.63184 and 2.06104). **Answered to six digits; the last bit still open**: it
   needs the numbers in full (the server's metadata prints them). The fourth coefficient is printed as 0 for a DNG
   and as 1 for the same shot's NEF: the phone has no fourth multiplier, and what the server makes of a 0 there is
   the server's to say.
   *The third run:* **answered.** The server's `cam_mul`, red and blue against green, equals the phone's multipliers
   in single precision, to the last bit, in all nine mosaics.
6. **Mirrored orientations** (TIFF Orientation 2, 4, 5, 7). The phone maps them as the server maps a developed
   file's (`flip_from_orientation`). Does LibRaw's `flip` say the same for a DNG?
   *The dumps:* Orientation 8 is flip 5 (two files) and Orientation 1 is flip 0 (one), as the phone has them. None
   is mirrored. **Still open** for 2, 4, 5 and 7 (and unseen: 3 and 6).
   *The third run:* **answered, for all eight.** The server's `flip` beside the file's Orientation: 1 is 0, 2 is 1
   (`DSCF1007.dng`), 3 is 3 (a Huawei's), 4 is 2 and 5 is 4 (two ProRAWs), 6 is 6, 7 is 7 (`DSCF1009.dng`), 8 is 5.
   Each is the phone's mapping.
7. **Opcode lists.** A phone's own Bayer DNG carries a gain map (OpcodeList2: lens shading). Does the server's
   mosaic have it applied? The phone applies none.
   *The dumps:* the raw IFDs of the three files have no opcode list (their previews have an OpcodeList2, which is
   not the mosaic's). **Still open**: a phone's own Bayer DNG is needed, and the samples.
   *The second run:* the Sony's and the Fujifilm's raw IFDs have an OpcodeList3 (which chapter 7 applies after the
   demosaic), and LibRaw's mosaic of each is the stored samples: an OpcodeList3 leaves the mosaic alone, as on the
   phone. OpcodeList2 is still open.
   *The third run:* **answered for the two opcodes the library has in a mosaic's OpcodeList2.** The Huawei phones'
   Bayer DNGs carry a GainMap there and the X100F's DNGs a FixVignetteRadial, and LibRaw's mosaic of each is the
   stored samples, as the phone's: neither is applied. The server takes that mosaic, so its picture has no gain map
   and no vignette correction either. Whether it should is the owner's question, not the unpack's. The phone's own
   Bayer DNGs are not in the library; their gain map is the same opcode.
   *The fourth run (2026-12-21): what the two Huawei files' lists hold* (`raw-unpack opcodes`, which reads a list as
   chapter 7 lays it out and applies nothing). Each OpcodeList2 is four GainMaps, one for each sensel of the 2 × 2
   repeat (RowPitch and ColPitch 2, from the four corners 0, 0 to 1, 1), each 3 × 4 points of one plane, DNG version
   1.3, flagged optional. **Every one of the 48 gains is exactly 1.0, in both files** (a VTR-L09's and an
   ELE-L04's). Applied or not, these two pictures are the same, so the server's readings of them cannot show what
   it does with a gain map: its `maximum`, `black`, `cblack` and `changed_by_unpack` (empty) say only that LibRaw's
   mosaic is the stored samples, which the comparison already found. (The first file's OpcodeList3 is an empty
   list; the X100F's OpcodeList2 is one optional FixVignetteRadial.)
   **Still unknown about the server's handling**, and nothing here can tell: (a) whether the server's own code,
   after LibRaw, reads tag 51009 at all (its readings carry no field of it); (b) what its picture would be of a
   file whose gains are not 1: none is in the room, and whether any of the library's 379 has one is not known (the
   census counts files with a GainMap, not their gains: a scan of the gains' range over the 379 would settle it,
   and is asked of the server, docs/PEER.md, P-41); (c) where the owner wants a real gain map applied, if at all.
   Chapter 7 puts OpcodeList2 "just after [the raw image] has been mapped to linear reference values", on a range
   of 0 to 1 and clipped to it after each opcode: after the black level is out and the white level divides, which
   is inside the server's ingest, not in the unpack. **Not implemented**, as the brief of 2026-12-21 orders: only
   once that is settled. If every gain of the 379 is 1, nothing is to be implemented for the library at all.
8. **CameraCalibration and its signature.** The phone applies CameraCalibration1 and 2 whenever present, as the
   server's colour code does with what LibRaw read. Does LibRaw hand them over when CameraCalibrationSignature and
   ProfileCalibrationSignature differ (chapter 6 says they then don't apply)?
   *The dumps:* in all three both signatures are "com.adobe" and both calibrations are the identity, which LibRaw
   prints as such. **Still open**: a DNG whose signatures differ is needed.
   *The second run:* the Canon's, the Sony's and the Fujifilm's CameraCalibrations are not the identity (the Sony's:
   1.0476, 1, 0.9106 on the diagonal) under equal signatures, and LibRaw prints them as the files have them, beside
   the bare ColorMatrix: the phone's matrix is the product of the two, to the decimals printed. Signatures that
   differ: still open.
   *The third run:* the census finds no signature but `com.adobe` in the library (7,767 DNGs; the others have
   none). **Open, and of no consequence for the library.**
9. **Two samples a sensel** (SamplesPerPixel 2: a dual-pixel sensor's DNG, the Canon's, with eight black levels and
   two white levels). Which does the server's mosaic hold?
   *The second run:* **answered.** LibRaw's mosaic is the first sample of each sensel, every one of 31 million equal
   (`raw-unpack planes`; the second sample differs nearly everywhere, the sum everywhere), with a black level of 512
   and limits of 14008: the first of each pair. The phone reads the same (2026-12-20). What the second sample is,
   and whether the first alone is the whole exposure, the specification does not say: the server's to confirm.
10. **LibRaw's crop of a DNG whose ActiveArea is inside the image.** The Canon's DefaultCropOrigin is 0, 0 and its
   size 6720 × 4480, from the ActiveArea's corner (chapter 4): the phone's crop is 0, 0, 6720 × 4480 of the visible
   image. LibRaw prints "Raw inset, width x height: 6720 x 4480 left: 296 top: 108": twice the margins (148 and 54).
   The server's shim reads the DefaultCrop itself; if it takes LibRaw's inset anywhere, its picture of this file is
   148 sensels to the right and 54 down of the phone's. **Open: the one difference of the second run** (docs/PEER.md,
   P-27).
   *The third run:* **answered: it is libraw-bin 0.21's printing.** For the Canon EOS M3's DNG (ActiveArea at 34, 72,
   DefaultCropOrigin 12, 12) `raw-identify` of 0.21 prints the inset at left 168, top 92, and the server's LibRaw
   (0.22) holds it at left 84, top 46: the ActiveArea's corner plus the origin, which is the file's crop and the
   phone's. The 0.21 line is twice that, as it was twice the 5D Mark IV's margins. The tool no longer compares that
   line for an image with margins; the server's reading is the check.
11. **"XYZ->CamRGB matrix" for a DNG.** For the Fujifilm's DNG that line's third row starts 0.0580 where the file's
   ColorMatrix2 (and LibRaw's own "DNG color matrix 2" line) has −0.0580; for the other DNGs the line is ColorMatrix2.
   The server builds a DNG's colour from the DNG's tags, so nothing of a DNG turns on it. It bears on the cameras'
   entries: that LibRaw's matrix for a camera's own file is the DNG's ColorMatrix2 is verified for the D5's NEF
   alone, and needs LibRaw's output for a RAF, an ARW and a CR2 before an entry is used for one.
   *The third run:* LibRaw's "XYZ->CamRGB" for a camera's own file is the DNG's ColorMatrix2 of the same camera, to
   the four decimals printed, for four more pairs of the sample: the X100F (RAF and DNG), the EOS M3 (CR2 and DNG),
   the D7000 and the D3200 (NEF and DNG). For the D3 it is not quite: four of the nine numbers of Camera Raw 12's
   DNG are 0.0001 from LibRaw's for the NEF (−0.0664, −0.8748, 0.2296 and −0.1924 against −0.0663, −0.8747, 0.2295
   and −0.1925), so a D3 entry made from that DNG would be that far from the server's matrix. No ARW has a mosaic
   DNG beside it in the sample.
12. **A crop whose corner is off the filter array's repeat.** A Nikon D3's DNG from Camera Raw states
   DefaultCropOrigin 13, 6 and DefaultCropSize 4256 × 2832; the server's LibRaw holds the inset 4255 × 2832 at 14, 6.
   The X100F's DNGs state 16, 21 and 6000 × 4000 on a 6 × 6 array; the server's has 5998 × 3997 at 18, 24. In both
   the corner has moved up to the next multiple of the repeat and the size is less by as much. With an even corner
   (seven other files) the inset is the file's. **The phone now does the same** (2026-12-21, `DNG.swift`), since the
   server's picture is the one to match; the specification's crop is the file's own, one column wider for the D3.
   The rule is read from four files: for the server to confirm that its picture takes LibRaw's inset as it is
   (docs/PEER.md, P-40). Counted from the ActiveArea's corner here; with an odd ActiveArea corner (question 3) that
   and the image's corner would differ.

**What agreed, beyond the questions**, in all three files: the image's size, the black level (400 for each sensel of
the 2 × 2 repeat), the crop (LibRaw's "Raw inset": 5568 × 3712 at 8, 8, the DNG's DefaultCrop), ColorMatrix1 and 2
with their illuminants (A and D65) to the four decimals printed, and, since the second run, the samples of all nine
files. The converter's DNG of `_D5N8587` is Lightroom's in every sample and level.
