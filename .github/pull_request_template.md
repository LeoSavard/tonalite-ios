<!-- Tonalité for iPhone. One line under the title: what this change does for someone using the app, and why. -->

## What's in it
<!-- One bullet per change a person would notice, in plain words, with the commit or file where it helps.
     Name the web file a screen translates (docs/PORT.md) and the server entry it answers (S-…), if any. -->
-

## Tests run
<!-- Commands and results, on which commit. Everyday change: only the tests of what it touched
     (dev/test -only-testing:…, one crawl test by TONALITE_CRAWL_ONLY). Release (Release X.Y.Z): dev/regress
     and the whole dev/crawl on the final commit, with each failure fixed, or rerun 3× alone with the reason.
     Say what was NOT run (the phone, the Beelink, a GPU path) rather than leave it out. -->
- Mac (Xcode):
- Linux (Beelink, `swift:6.3-noble`):
- On the phone:

## The server
<!-- A docs/PEER.md entry (P-…) for anything the server must know; contract/phone/ rewritten by ContractTests
     if the JSON the phone sends changed; "Nothing" if neither. -->
-

## Not yet seen, and left for later
<!-- What this hasn't been tried on, and what's knowingly left for another PR. Omit if none. -->
-

## Checklist
- [ ] `git diff --cached | grep DEVELOPMENT_TEAM` finds nothing (the team ID never goes in the repo)
- [ ] Every new source file starts with `// SPDX-License-Identifier: Apache-2.0`; anything third-party is permissive and in NOTICE (and in the app's credits list: `CreditsTests` passes; after a change to NOTICE, the bundled copy too)
- [ ] Plain-Swift engine code still builds on Linux (no Apple-only framework outside `#if canImport`; `FoundationNetworking` imported where URL types are used)
- [ ] docs/ updated where behaviour changed (DESIGN.md, PORT.md, TESTING.md)
- [ ] No `v*` tag pushed (a tag spends Xcode Cloud hours: the owner's word only)
