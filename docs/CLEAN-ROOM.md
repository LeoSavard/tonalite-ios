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
| The session that set this up (2026-12-20) | Neither, then specification side for Nikon's MakerNote: it read no forbidden source and writes no unpacker | Coordinates; prepares the black-box oracle. On 2026-12-20 it read Exiv2's public tag table for Nikon (exiv2.org/tags-nikon.html, sent by the owner; a documentation page, not Exiv2's code) , and the same day ExifTool's tag documentation page for Nikon (exiftool.org/TagNames/Nikon.html; not its source), and wrote their facts for the room as `nikon-makernote.md` |
| The RAW decode helper started 2026-12-20 | Implementation, unless it reports having read a forbidden source | Asked in writing on 2026-12-20; ran on the Mac, before the room |
| The session in the room, 2026-12-20 (the brief `/room/specs/BRIEF.md`; branch `raw-room`) | Implementation, in the room | It read this page, `docs/specs/`, the standards in `/room/specs` (TIFF 6.0, DNG 1.7.1, ITU-T T.81, Exif 3.1, CIPA DC-010), `specs/nikon-makernote.md`, the owner's five files and the oracle's `identify.txt` of each; no forbidden source, and no network to reach one. It wrote the NEF unpacker, the per-camera table and the oracle comparison. On 2026-12-21 it also read the census of the owner's library (`/room/specs/library`), thirty more of the owner's files and the server's readings of them (`server.libraw.json`: LibRaw's data fields as numbers, no code), and wrote no unpacker for the formats no public document describes. The same day, at the owner's order for the uncompressed formats, it read two more of the owner's files (a D3's NEF, an ILCE-7RM4's ARW), Adobe DNG Converter's DNG of each and the server's readings, and wrote the ARW unpacker from TIFF 6.0, DNG 1.7.1 and Exif 3.1 alone: Sony's private tags are listed by number in `docs/specs/ARW.md` and none is read |
| The RAW app helper on the Mac, 2026-12-20 (branch `raw-app`) | Implementation, on the Mac | Wires the room's unpackers into the app; writes no unpacker. It read this page, `docs/specs/`, the room's code and tests in this repository; no forbidden source |
| The server-mosaic helper on the Mac, 2026-12-21 (branch `server-mosaic`) | Implementation, on the Mac | The client of the server's mosaic route; writes no unpacker. It read this page, the server's docs/PEER.md (S-23), docs/DEVICES.md and its contract examples (LibRaw's outputs as numbers), and this repository's code; no forbidden source |
| Sessions in the room (from 2026-12-20) | Implementation | The room's walls ("The room" below); each one added here by name and date |

Note: a language model has seen public code in its training. The rule covers what a session reads while it works;
the code is held to "Specifications and standards only" by the citations above, and by review.

## Camera tables (the owner, 2026-12-20)

For files that aren't DNG, the black level, white level and colour matrices come from a per-camera table the phone
carries, made from the owner's own Lightroom DNGs, or DNGs made by Adobe DNG Converter (the owner, later the same day) (DNG 1.7.1 tags), never from LibRaw's or another program's tables. One file per camera, entries learned on the device from Adobe DNGs as a layer above the shipped ones.
A value the raw file itself holds (a NEF's black level and as-shot white balance) wins over the table. A camera
without an entry stays on Apple's decode. Only the calibration numbers are taken (matrices, illuminants,
levels): the "Adobe Standard" profile tables in those DNGs (hue/saturation map, look table, tone curve; Adobe's
copyright) stay out of the app (the owner, 2026-12-20).

## The oracle

LibRaw's outputs on sample files are produced by LibRaw's own sample programs (Ubuntu's `libraw-bin`, a binary
package: 0.21.2 as of 2026-12-20; the server pins its own LibRaw, so a difference between the two is noted where it
matters), run in a container on the owner's Beelink with no network (`dev/cleanroom/Containerfile.oracle`). Its
source is never opened by either side. Drop raw files in `~/cleanroom/oracle/samples` on the Beelink and run
`cleanroom oracle`: each file gets `~/cleanroom/oracle/dumps/<name>/` with `identify.txt` (`raw-identify -v`: sizes,
black and white levels, camera matrix, white balance), `mosaic.pgm` (`unprocessed_raw`: the raw values, unscaled)
and `version.txt`. The room sees the dumps read-only at `/room/oracle`; a copy for the Mac goes to
`~/.cache/tonalite-ios-reference/libraw/`.

## The room

The strict version, asked by the owner on 2026-12-20 ("make it work in a virtual environment with strict rules"):
implementation sessions run in a container on the Beelink, built and started by `dev/cleanroom/cleanroom`, where
the rules are walls rather than promises.

- **Nothing of LibRaw on disk.** The room holds Swift 6.3 on Linux, Claude Code, its own checkout of tonalite-ios
  (`~/cleanroom/tonalite-ios`), the public specifications the owner drops in `~/cleanroom/specs` (read-only) and the
  oracle's dumps (read-only). No server checkout, no `third_party/`, nothing else of the host.
- **No web.** The room is on an internal network whose only way out is a proxy that lets through Anthropic's hosts
  (`proxy-filter`) and refuses everything else, GitHub included; going around the proxy has no route.
  `cleanroom log` shows each refusal.
- **Claude Code locked down** by managed settings the session can't change (`managed-settings.json`): web fetch and
  web search denied, no connectors or MCP servers, no hooks but the managed ones, reads of `third_party/` denied.
- **Work leaves as commits.** The session commits in its checkout; a session outside fetches the branch from
  `ssh://beelink/home/leosavard/cleanroom/tonalite-ios` and pushes it. `cleanroom sync` brings GitHub's branches in.
- `cleanroom check` proves the walls: no GitHub, with or without the proxy; no web; no file named for LibRaw anywhere
  in the room; Anthropic's API reachable. It passed on 2026-12-20.

Not a wall: Claude's own website is reachable (logging in and Remote Control need it). Fetching pages from it is
denied to the session, not made impossible.
