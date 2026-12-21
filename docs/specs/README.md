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

### The room's second report, 2026-12-20: the new samples, and the cameras' entries

**The new samples** (docs/TESTING.md, "The second run"). With the `mosaic.pgm` readable, the phone's samples equal
LibRaw's in every one of the nine files it opens: the five of the first run, the converter's D5 DNG (which is also
Lightroom's DNG of the shot, sample for sample), the Sony, the Fujifilm (a 6 × 6 array, a 6 × 6 black repeat) and
the Canon. The Canon's DNG has two samples a sensel: LibRaw's mosaic is the first, and the phone reads the first
(it refused the file before). One difference stays: the Canon's crop, where LibRaw prints an inset at twice the
ActiveArea's margins and the phone follows the specification (DNG.md, question 10; docs/PEER.md, P-27). The ProRAW
is linear: not unpacked, and not a source of an entry. No file is mirrored and every calibration signature is
`com.adobe`: those questions stay open.

**The cameras' entries**, as the brief's proposal has them: one file a camera under `Resources/Cameras/<Make>/`
(schema 1), the makes' other names in `makes.json`, optional fields, values that differ between sources kept with
the ISO and image size they were seen at and used only for a file that matches, three layers at lookup (the file,
what the device learned from an Adobe DNG, what the app ships) with the origin of each value said, and the formats
as plug-ins (`RawUnpacker`). Four entries: the Nikon D5 (four sources, the same numbers as the table had, nothing
varies), the Canon EOS 5D Mark IV, the Sony ILCE-7M3, the Fujifilm X-T3. `swift test --filter RawDecodeTests`: 35
tests pass; each entry made again from its sources is the file, byte for byte.

**Where the proposal was not followed, and why.** No list of the entries: the folder is read. Sources of one
camera must agree on the calibrations, the filter array and the samples a sensel (the tool refuses otherwise:
a matrix that differs is a different camera or a different converter, not a value to choose by ISO); the levels,
the geometry and the baseline exposure may differ. An entry's black level is used only when it is one number over
the whole repeat. The tool refuses to rewrite an entry when one of its sources is not given.

**Needed.**
1. On a Mac: the app to call `CameraLibrary.learn` when an Adobe DNG is opened and to load the learned folder
   (Application Support); `MosaicDecode` to ask `RawFile`. Here the learned layer is reached by the tests alone.
2. From the server: its answer to P-27 (the Canon's crop, the second sample, the Fujifilm's matrix).
3. Before an unpacker uses the Canon's, the Sony's or the Fujifilm's entry: the oracle's `raw-identify` of the
   camera's own raw file beside the DNG, to check that LibRaw's matrix is the DNG's ColorMatrix2 for it too.

### 2026-12-20, the implementation side on the Mac (branch `raw-app`): the room's "Needed" for a Mac

- `MosaicDecode` asks `RawFile` (its unpack and its size, with the cameras' library) instead of `DNGFile`: a D5 NEF
  opens in the editor through the phone's decode, "RAW" in the status line (`RawDecodeCrawl`, `MosaicDecodeTests`).
- The editor offers each DNG it opens to `CameraLibrary.learn`, once a run, the learned folder being
  `Application Support/Cameras` (`Decode`'s `RawCameras`); the decode resolves against the shipped entries under it.
- One change to the room's tests: `NEFTests`' two `#expect`s of the multipliers' literals did not type-check in
  reasonable time under xcodebuild (debug); their arrays are typed apart, the same values.

### The room's third report, 2026-12-21: the owner's library

**Read.** The census (`/room/specs/library/census.md`) and the thirty new samples with the server's readings
(`server.libraw.json`, LibRaw 0.22.2). `dev/raw-oracle` now compares against that reading too; `raw-unpack readings`
prints it beside what a file's directories state. Run on all forty: **exit 0**, nothing differs in what is checked
(docs/TESTING.md, "The server's readings").

**The NEF white level.** Verified on the seven NEFs: the server's `maximum` is 16383 for the four 14-bit bodies and
4095 for the three 12-bit ones. The D5 path takes 16383 from the file's bit depth now; the entry keeps 15520 as the
DNG's. A D5's NEF is 0.08 EV darker than its DNG for it, as on the server (mean ΔE2000 0.85). NEF.md's question 1
is corrected, with the table.

**DNG.md's questions.** Answered: 1 (the white level), 2 (the LinearizationTable), 5 (the multipliers' last bit), 6
(all eight orientations), 7 (a mosaic's OpcodeList2 is applied by no one), 10 (the doubled inset was libraw-bin
0.21's printing), and more of 11. Open, and absent from the library: 3 (an odd ActiveArea corner), 8 (signatures
that differ). New, 12: the server's LibRaw moves a crop's corner onto the filter array's repeat; the phone now does
too, and the server is asked to confirm (docs/PEER.md, P-40).

**No new unpacker.** For the compressed NEF and for ARW, CR2, RAF, RW2 and ORF no public document is at hand, so
none was written and nothing was inferred from LibRaw's outputs: `NEF.md` (question 5), `ARW.md`, `CR2.md`,
`RAF.md`, `RW2.md` and `ORF.md` say what the files' standard tags show and what is asked.

**What the phone unpacks of the library, by the census:** the D5's NEFs (10,351) and the mosaic DNGs (about 8,100:
the X100F's, the EOS M3's, the D7000's, the D3200's, the D3's, the Huawei phones'; the X100F's 6,042 are unpacked
but their picture is not made, for want of the X-Trans kernel on the phone). Not: the compressed NEFs (38,398), the
D3's uncompressed NEFs (16,070: no entry), RAF (13,194), ARW (6,858), CR2 (4,644), the linear DNGs (3,772, ProRAW
mostly), ORF (47), RW2 (13).

**Needed, by what it would open.**
1. *The D3's 16,070 uncompressed NEFs*: a DNG of one D3 NEF by Adobe DNG Converter or Lightroom, and that NEF, in
   `/room/oracle` (NEF.md, question 10). With them the D3 reads as the D5 does.
2. *The compressed NEFs, 38,398*: a public description of Nikon's compression (NEF.md, question 5).
3. *RAF, ARW, CR2*: public descriptions, as each page asks; for the ILCE-7RM4's uncompressed ARW (454 files) a
   public tag list naming two private tags may be all (ARW.md, questions 1 to 3).
4. From the server: its word on the crop rule (P-40).
