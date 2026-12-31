# Tonalité for iPhone — working rules

Read `docs/DESIGN.md` before changing behaviour: it records the architecture and why. The app is a translation of
Tonalité's web editor (LeoSavard/tonality-editor) to iOS, not a different project (the owner's choice, 2026-12-07):
the same screens, words, defaults and rules as the web editor on a phone, file by file, in SwiftUI. Read
`docs/PORT.md` before adding a screen or control: it maps each web file to its Swift file and says what is missing.
Name the web file a Swift file translates in its header; a fix found here goes back to the web file too. The
platform only where the web has a stand-in for it (Photos for folders, PhotoKit's edit for the sidecar, the share
sheet for a download). The look follows Tonalité's style guide (its docs/STYLE.md), built in `App/Tonalite/Style.swift`.

## Platform

- iOS 26 minimum, Swift 6 with strict concurrency, SwiftUI. No UIKit unless SwiftUI can't do it, and then wrapped.
- Apple frameworks first: Metal (rendering), Core Image's `CIRAWFilter` (RAW decode), Vision and Core ML (neural),
  PhotoKit (library and edits), ImageIO (export and metadata). They ship with the OS and need no licence work.
- The app is complete on its own: all image and neural processing happens on the device by default. The user's own
  Tonalité server is an optional helper for heavy work (docs/DESIGN.md, "Your own server"): never a third-party
  server, and nothing leaves the phone until the user has paired a server and turned the feature on.
- Engine code lives in `Packages/TonaliteKit` and must build and test with `swift test` without the app or a
  simulator where possible. Keep the app target thin.
- The regression run (`dev/regress`) and the tests of the screens (`dev/crawl`: the walk, `Regress`, `ScreensCrawl`,
  `Stress`, `Memory`) run for a release tag only, on the Mac before the tag is pushed (the owner, 2026-12-19: they
  take hours, too long for everyday changes). An everyday change runs the tests of what it touched and no more:
  `dev/test --changed` (the test targets its diff reaches through the package graph; `--list` shows the plan) and
  `dev/crawl --changed` for the screens (by `dev/crawl-map`, where a new file of the app gets a line; docs/TESTING.md, "An
  everyday change").
- Give new controls a name VoiceOver reads and, when repeated, an identifier (`group.light`, `slider.Exposure`).

## The server's side

- Tonalité's server (LeoSavard/tonality-editor) is developed alongside, by other sessions. What it needs to know is
  written in `docs/PEER.md`, not sent as a message; what it changed is read with `dev/peer` at the start of a session
  and before work on anything the two share (docs/PEER.md, "The rule"). A message across machines only for what
  blocks the work now or a decision of the owner's that must be acted on today.
- What the phone sends the server has an example in `contract/phone/`, made by `ContractTests`: a change to that
  JSON is written there again and noted in `docs/PEER.md`.
- The two pipelines are one (docs/PEER.md, "The rule", 5): the server's constants are `contract/server/pipeline.json`,
  held to the phone's by `PipelineContractTests`, which writes `contract/phone/pipeline.json` for the server's test;
  a process version bump or a new constant changes both sides' files in the same PR.

## Licensing — non-negotiable

- The app is Apache-2.0. Every source file starts with `// SPDX-License-Identifier: Apache-2.0`.
- Third-party code only under MIT, Apache-2.0, BSD (2/3-clause), ISC, Zlib or CC0. Nothing copyleft (GPL, LGPL,
  AGPL, MPL, CDDL, EPL), nothing "non-commercial", nothing with a custom or unclear licence. When in doubt, write it
  ourselves. Every addition goes in NOTICE.
- Fonts are the one exception: a font file may be under the SIL Open Font License 1.1 (the owner, 2026-12-17), which
  covers only the font, never the app's code; unchanged, its licence text beside it and a line in NOTICE.
- Model weights count as dependencies: only weights whose own licence is explicitly permissive (check the weights,
  not just the code), or models we train ourselves on data we may use.
- Never copy, translate or closely paraphrase code from LibRaw, darktable, RawTherapee, or any copyleft project.
  Published papers and specifications (DNG, ICC, CIE) are always fine; cite them in NOTICE.
- **Clean room for RAW unpackers** (docs/CLEAN-ROOM.md, the owner's ask of 2026-12-20): the server unpacks with LibRaw
  (copyleft). The phone's unpackers are written from `docs/specs/` and public standards by a session that has never read
  LibRaw, dcraw, RawSpeed or the like; `third_party/` in any server checkout is off limits to it. Check the register first.
- From Tonalité (the owner's own Apache-2.0 work), the math may be reused. A Tonalité file ported from someone else
  (vkdt, ACES, …) keeps its origin's credit, and only if that origin is permissive.

## Releases

- Release and TestFlight builds are built and signed by Xcode Cloud on a release tag (`vX.Y.Z`) alone (the owner,
  2026-12-18; docs/TESTFLIGHT.md), never on a developer's Mac. Each tag spends the owner's 25 hours a month: push
  one only at the owner's word. GitHub Actions runs the tests on the same tag and nothing else: everyday CI is on
  the owner's Linux machine (docs/CI.md).
- Engine reference code stays plain Swift (no Apple-only frameworks) so it tests on Linux; see docs/CI.md.
- The develop also exists as a kernel generated from Tonalité's WGSL (`MetalKernels/Kernels/develop.metal`,
  `dev/sync-kernels`; docs/SHADER-COMPARISON.md): its uniforms are filled by `Develop/DevelopPack.swift` and held to
  the server's `pack_with` byte for byte by dev/reference's `pack` vectors (`PackReferenceTests`). It renders nothing
  the editor shows until the owner's A/B: `Render/Shaders/Develop.metal` stays the renderer.
- Colour and tone are the owner's call by eye: build an A/B, propose photos, wait for the choice.
