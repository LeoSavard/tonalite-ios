# Clean-room rules for RAW decoders

*Tonalité for iPhone. Set up 2026-12-20 at the owner's ask ("Does that require a clean room environment for the helper
and if so, can you set it up?"), when the server's RAW decode path came to the phone. Adapted from Tonalité NLE's
`docs/CLEAN-ROOM.md`, which the owner set for its ProRes RAW decoder.*

The app is Apache-2.0. The server unpacks RAW files with LibRaw (LGPL-2.1 / CDDL), whose structure and expression
follow dcraw's. The phone's unpackers must be ours: written the clean-room way. One side studies the formats and
writes down **what the bytes mean**. The other side writes the code from that description, and from public
specifications, never having read the copyleft code. What comes after the unpack (black and white levels, the
demosaic, highlight reconstruction, the camera's colour) is the server's own Apache-2.0 code and is translated as
the rest of the app is (CLAUDE.md, "Licensing").

Clean-room work protects against copyright claims on the code. It does nothing about patents: that is the owner's to
assess, format by format.

## The two sides

| | Specification side | Implementation side ("clean") |
|---|---|---|
| Who | A session that has read a forbidden source (below), or any session asked to write specifications | A session that has never read one |
| Writes | `docs/specs/<FORMAT>.md`: what the bytes mean, in words, tables and formulas, each fact with where it came from | The unpackers and the decode, from the specifications and the permitted sources |
| Never | Writes or reviews the unpackers' code | Reads a forbidden source |
| Questions | Answered by amending the specification | Asked in the specification's "Open questions", never looked up |

**A session is one person.** It carries everything in its context: files it read, tool output, and a summary carried
over from an earlier session. A session that has read a forbidden source stays on the specification side for good,
with any session continued from it.

## What the implementation side may read

- These specifications, and this page.
- Public standards: TIFF 6.0, TIFF/EP (ISO 12234-2), Adobe's DNG specification, ITU-T T.81 (JPEG, lossless mode),
  EXIF (CIPA DC-008), the makers' own published documents.
- Textbooks and papers (demosaicing, entropy coding, colour science); Apple's developer documentation, with no code
  that decodes a RAW format.
- **The server's own code outside `third_party/`**: `crates/raw` (its LibRaw wrapper shows which LibRaw calls are made,
  not how LibRaw works), `crates/libraw-sys`'s Rust and shim, `crates/color`, the engine and its shaders.
- Sample files, and whatever our own tests learn from them.
- **Black-box oracles**: LibRaw (through the server's build), Core Image's `CIRAWFilter`, or any decoder run as a
  program and compared on outputs, without its source being read.

## What the implementation side must never read

- **LibRaw's source**, in any form: `third_party/libraw` in any checkout of the server (on this Mac: the owner's
  `~/Claude/tonality-editor` and the reference harness's `~/.cache/tonality-ref`, whose copy is made unreadable),
  LibRaw's repository, history, mailing lists or documentation pages that show its code.
- **dcraw, RawSpeed, rawloader, darktable, RawTherapee, ExifTool** (its source; its published tag tables are a
  specification-side source), and any port or translation of them.
- Disassembly of Apple's frameworks.
- The transcripts and scratch notes of sessions in the register below.

Searches stay out of the forbidden folders: `grep -r --exclude-dir=third_party`, never a search of a whole server
checkout without it. Read by accident: say so at once, add the session to the register, and hand its decoder work to a
clean session for review or rewrite.

## What the code must not contain

- Copied or translated code, borrowed structure, borrowed names, or comment text from a forbidden source.
- Constants from anywhere but a specification: every table and magic number in an unpacker cites the section of
  `docs/specs/` or of a public standard it comes from.

## The register

| Session | Side | Why |
|---|---|---|
| The session that set this up (2026-12-20) | Neither: it read no forbidden source and writes no unpacker | Coordinates; prepares the black-box oracle |
| The RAW decode helper started 2026-12-20 | Implementation, unless it reports having read a forbidden source | Asked in writing on 2026-12-20 |
| The session in the room, 2026-12-20 (the brief `/room/specs/BRIEF.md`; branch `raw-room`) | Implementation, in the room | It read this page, `docs/specs/`, the standards in `/room/specs` (TIFF 6.0, DNG 1.7.1, ITU-T T.81, Exif 3.1, CIPA DC-010), `specs/nikon-makernote.md`, the owner's five files and the oracle's `identify.txt` of each; no forbidden source, and no network to reach one. It wrote the NEF unpacker, the per-camera table and the oracle comparison. On 2026-12-21 it also read the census of the owner's library (`/room/specs/library`), thirty more of the owner's files and the server's readings of them (`server.libraw.json`: LibRaw's data fields as numbers, no code), and wrote no unpacker for the formats no public document describes. The same day, at the owner's order for the uncompressed formats, it read two more of the owner's files (a D3's NEF, an ILCE-7RM4's ARW), Adobe DNG Converter's DNG of each and the server's readings, and wrote the ARW unpacker from TIFF 6.0, DNG 1.7.1 and Exif 3.1 alone: Sony's private tags are listed by number in `docs/specs/ARW.md` and none is read |
| The RAW app helper on the Mac, 2026-12-20 (branch `raw-app`) | Implementation, on the Mac | Wires the room's unpackers into the app; writes no unpacker. It read this page, `docs/specs/`, the room's code and tests in this repository; no forbidden source |
| The server-mosaic helper on the Mac, 2026-12-21 (branch `server-mosaic`) | Implementation, on the Mac | The client of the server's mosaic route; writes no unpacker. It read this page, the server's docs/PEER.md (S-23), docs/DEVICES.md and its contract examples (LibRaw's outputs as numbers), and this repository's code; no forbidden source |

Note: a language model has seen public code in its training. The rule covers what a session reads while it works;
the code is held to "Specifications and standards only" by the citations above, and by review.

## The oracle

LibRaw's outputs on sample files (the unpacked mosaic, its black and white levels, the camera matrix and white
balance) are produced by the server's own build, run as a program inside a container on the owner's Beelink, its
source never opened by either side. The dumps go to `~/.cache/tonalite-ios-reference/libraw/`, which the
implementation side reads.
